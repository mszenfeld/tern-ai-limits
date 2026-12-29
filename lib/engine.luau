--!strict
-- Plans sources, refreshes the due ones concurrently within one total budget
-- and keeps the last good cache (port of ai_limits/engine.py for one
-- long-lived host VM: callbacks and a deadline timer instead of threads).

local cache_mod = require("./cache")
local config = require("./config")
local due = require("./due")
local freshness = require("./freshness")
local payload_mod = require("./payload")
local result = require("./result")
local secrets = require("./secrets")
local types = require("./types")
local util = require("./util")
local antigravity = require("./sources/antigravity")
local claude = require("./sources/claude")
local claude_usage = require("./sources/claude_usage")
local codex = require("./sources/codex")
local costs = require("./sources/costs")
local kimi = require("./sources/kimi")
local openrouter = require("./sources/openrouter")

type Deps = types.Deps
type Store = types.Store
type Settings = types.Settings
type Cache = types.Cache
type Payload = types.Payload
type SourceResult = types.SourceResult
type RefreshMode = types.RefreshMode
type AccountSpec = types.AccountSpec
type Issue = types.Issue

export type JobKind = "windows" | "costs" | "balance"
export type Job = { key: string, kind: JobKind, vendor: string, spec: AccountSpec? }

export type Engine = {
	deps: Deps,
	store: Store,
	settings: Settings,
	cache: Cache,
	bindings: { [string]: string },
	unchecked_claude: { [string]: boolean },
	payload: Payload,
	refreshing: boolean,
	refreshing_limits: { [string]: boolean }?,
	refresh_jobs: { Job }?,
	openrouter_available: boolean,
	last_probe: number?,
	store_error: string?,
	unsaved: boolean,
	generation: number,
	listeners: { () -> () },
	queued_usage: { account_id: string? }?,
	queued_panel: boolean?,
	on_change: (self: Engine, fn: () -> ()) -> (),
	publish: (self: Engine) -> (),
	refresh: (self: Engine, mode: RefreshMode, account_id: string?) -> (),
}

local REFRESH_BUDGET_MS = 25000
local SOURCE_TIMEOUT_MS = 10000
local USAGE_TIMEOUT_MS = 15000
local STORAGE_ERROR = "storage-error"

-- Every valid account gets a limits job, and a credits job when its vendor
-- reports spend; OpenRouter is planned unless disabled (auto mode is probed
-- by the due rules).
local function plan(settings: Settings): { Job }
	local jobs: { Job } = {}
	for _, entry in settings.entries do
		if entry.kind == "account" then
			local spec = entry :: AccountSpec
			table.insert(jobs, { key = spec.id .. ":limits", kind = "windows", vendor = spec.vendor, spec = spec })
			if costs.PROVIDERS[spec.vendor] ~= nil then
				table.insert(jobs, { key = spec.id .. ":credits", kind = "costs", vendor = spec.vendor, spec = spec })
			end
		end
	end
	if settings.openrouter ~= false then
		table.insert(jobs, { key = "openrouter", kind = "balance", vendor = "openrouter", spec = nil })
	end
	return jobs
end

-- Bind display data to its credential configuration, not to its label or poll
-- interval. Hash the inputs in memory; never persist a credential path or value.
local function binding(deps: Deps, job: Job, settings: Settings): string
	local parts = { job.vendor, job.kind, deps.platform }
	if job.kind == "balance" then
		local ref = (settings.keys or {})[openrouter.KEY_NAME]
		for _, part in secrets.argv(openrouter.KEY_NAME, ref) do
			table.insert(parts, part)
		end
	else
		local spec = job.spec :: AccountSpec
		if job.kind == "costs" then
			local configured = spec.credits
			if configured ~= nil then
				table.insert(parts, tostring(configured.cycle_day))
				table.insert(parts, configured.key_name)
				for _, part in secrets.argv(configured.key_name, configured.keychain) do
					table.insert(parts, part)
				end
			end
		elseif spec.vendor == "claude" then
			table.insert(parts, "statusline-v1")
			local directory = claude.directory(deps, spec.config_dir)
			table.insert(parts, directory)
			if spec.config_dir ~= nil and directory == claude.directory(deps, nil) then
				table.insert(parts, "explicit-config-dir")
			end
		elseif spec.vendor == "antigravity" then
			table.insert(parts, "agy-usage-v1")
		elseif spec.vendor == "kimi" then
			table.insert(parts, "kimi-web-v1")
			table.insert(parts, deps.getenv("KIMI_CODE_HOME") or "")
		else
			table.insert(parts, "app-server-v1")
			table.insert(parts, codex.directory(deps, spec.codex_home) or "")
			if spec.codex_bin ~= nil then
				table.insert(parts, spec.codex_bin)
			end
		end
	end
	return deps.sha256_hex(deps.encode_json(parts, false))
end

-- Discard unbound legacy data, removed sources and changes of credential
-- configuration before publishing or deciding which sources are due.
local function bind_cache(self: Engine, jobs: { Job }): boolean
	local bindings: { [string]: string } = {}
	for _, job in jobs do
		bindings[job.key] = binding(self.deps, job, self.settings)
	end
	if bindings.openrouter ~= self.bindings.openrouter then
		self.last_probe = nil
		self.openrouter_available = false
	end
	self.bindings = bindings
	local pruned = false
	for key, record in self.cache.sources do
		if bindings[key] == nil or record.binding ~= bindings[key] then
			self.cache.sources[key] = nil
			pruned = true
		end
	end
	return pruned
end

local CARRY_REASONS = {
	http = true,
	["rate-limited"] = true,
	network = true,
	["claude-auth-unavailable"] = true,
	["antigravity-usage-error"] = true,
}
local FETCHED_STATES = { ok = true, ["no-session"] = true }

local function is_claude_limits(job: Job): boolean
	return job.kind == "windows" and job.vendor == "claude"
end

type UsageAttempt = "interactive" | "background"

-- Failed /usage reads preserve the last reading as history. A later poll must
-- not replace newer /usage data with an older (or missing) local snapshot.
local function merge(
	job: Job, previous: { [string]: any }?, outcome: SourceResult, attempted_at: string, usage_attempt: UsageAttempt?
): { [string]: any }
	local fetched = FETCHED_STATES[outcome.state] == true
	local info: { [string]: any } = if type(outcome.data) == "table" then outcome.data else {}
	local claude_limits = is_claude_limits(job)
	local invalidated = claude_limits and info.claude_login_changed == true
	local manual_attempt = if previous == nil then nil else previous.manual_attempted_at
	local background_attempt = if previous == nil then nil else previous.background_usage_attempted_at
	if usage_attempt == nil and claude_limits and not invalidated and previous ~= nil
		and (manual_attempt ~= nil or background_attempt ~= nil)
		and outcome.reason ~= "claude-auth-unavailable" and outcome.state ~= "timeout"
		and (previous.reading_source == "claude-usage"
			or (not FETCHED_STATES[previous.state] and previous.reason ~= "claude-auth-unavailable")) then
		local last_read = util.parse_iso(previous.fetched_at)
		local now = util.parse_iso(attempted_at)
		if last_read ~= nil and now ~= nil and last_read <= now
			and (outcome.observed_at == nil or outcome.observed_at <= last_read) then
			local kept = table.clone(previous)
			kept.attempted_at = attempted_at
			kept.claude_login = info.claude_login or previous.claude_login
			return kept
		end
	end
	local fields = if job.kind == "windows"
		then cache_mod.LIMIT_FIELDS
		elseif job.kind == "costs" then cache_mod.CREDIT_FIELDS
		else cache_mod.BALANCE_FIELDS
	local carry = not invalidated and ((usage_attempt ~= nil and not fetched) or outcome.state == "timeout"
		or (outcome.state == "error" and outcome.reason ~= nil and CARRY_REASONS[outcome.reason] == true))
	local data = info
	if carry and previous ~= nil and previous.fetched_at ~= nil then
		data = previous
	end
	local record: { [string]: any } = {}
	for key, value in data do
		if type(key) == "string" and fields[key] then
			record[key] = value
		end
	end
	local fetched_at = if carry and previous ~= nil then previous.fetched_at else nil
	if fetched then
		fetched_at = if outcome.observed_at ~= nil then util.iso_utc(outcome.observed_at) else attempted_at
	end
	if claude_limits then
		record.manual_attempted_at = if usage_attempt == "interactive" then attempted_at elseif invalidated then nil else manual_attempt
		record.background_usage_attempted_at = if usage_attempt == "background" then attempted_at else background_attempt
		record.claude_login = info.claude_login
		record.claude_snapshot_after = info.claude_snapshot_after
		if not invalidated and previous ~= nil then
			record.claude_login = record.claude_login or previous.claude_login
			record.claude_snapshot_after = record.claude_snapshot_after or previous.claude_snapshot_after
			if usage_attempt ~= nil and record.plan == nil then
				record.plan = previous.plan
			end
		end
	end
	record.vendor = job.vendor
	record.state = outcome.state
	record.reason = outcome.reason
	record.http_status = outcome.http_status
	record.attempted_at = attempted_at
	record.fetched_at = fetched_at
	return record
end

local function sanitize(outcome: any): SourceResult
	if type(outcome) ~= "table" or type(outcome.state) ~= "string" then
		return result.make("error", "bad-response")
	end
	return outcome
end

local function start_job(
	deps: Deps,
	job: Job,
	timeout_ms: number,
	now: number,
	auto_openrouter: boolean,
	openrouter_key: types.KeyRef?,
	done: (SourceResult) -> (),
	alive: () -> boolean,
	claude_options: claude.Options?,
	asked: boolean -- by the user, not a poll
)
	local spec = job.spec
	if job.kind == "balance" then
		openrouter.fetch(deps, timeout_ms, auto_openrouter, openrouter_key, done, alive)
	elseif spec == nil then
		done(result.make("error", "bad-response"))
	elseif job.kind == "costs" then
		costs.fetch(deps, spec, timeout_ms, now, done, alive)
	elseif spec.vendor == "claude" then
		claude.fetch(deps, spec, timeout_ms, done, alive, claude_options)
	elseif spec.vendor == "antigravity" then
		antigravity.fetch(deps, timeout_ms, done, alive, asked)
	elseif spec.vendor == "kimi" then
		kimi.fetch(deps, timeout_ms, done, alive)
	else
		codex.fetch(deps, spec, timeout_ms, done, alive)
	end
end

local function on_change(self: Engine, fn: () -> ())
	table.insert(self.listeners, fn)
end

-- The payload for the current state; a build failure keeps the old one.
local function build_payload(self: Engine): Payload?
	local extra: { Issue } = if self.store_error ~= nil then { { field = "kv.json", reason = "storage-error" } } else {}
	-- A cached Claude reading is not current until the CLI login is checked
	-- in this host instance. Keep the underlying record for that comparison.
	local display_cache = self.cache
	if next(self.unchecked_claude) ~= nil then
		local sources = table.clone(self.cache.sources)
		for key in self.unchecked_claude do
			sources[key] = nil
		end
		display_cache = { schema = self.cache.schema, sources = sources }
	end
	local ok, built = pcall(
		payload_mod.build,
		self.settings,
		display_cache,
		self.deps.now(),
		self.refreshing,
		self.openrouter_available,
		extra
	)
	if ok then
		return built
	end
	self.deps.warn("ai-limits: status not built")
	return nil
end

local function publish(self: Engine)
	local built = build_payload(self)
	if built ~= nil then
		self.payload = built
	end
	for _, listener in self.listeners do
		if not pcall(listener) then
			self.deps.warn("ai-limits: a status listener failed")
		end
	end
end

-- The current settings; a raising store counts as an unreadable config.json.
local function load_settings(self: Engine): Settings
	local ok, loaded = pcall(self.store.load_settings)
	if ok and type(loaded) == "table" then
		return loaded
	end
	return config.failed("config-unreadable")
end

-- The stored cache, or nil when the store failed (its error text is dropped).
local function load_cache(self: Engine): Cache?
	local ok, loaded, err = pcall(self.store.load_cache)
	if not ok or err ~= nil or loaded == nil then
		return nil
	end
	return cache_mod.safe(loaded)
end

-- Keeps `c` in memory whatever happens; a failed write marks it unsaved.
local function save(self: Engine, c: Cache)
	self.cache = c
	local ok, err = pcall(self.store.save_cache, c)
	if ok and err == nil then
		self.unsaved = false
	else
		self.unsaved = true
		self.store_error = STORAGE_ERROR
	end
end

local function usage_due(record: { [string]: any }?, now: number, interval: number): boolean
	if record == nil then
		return true
	end
	local manual = util.parse_iso(record.manual_attempted_at)
	local background = util.parse_iso(record.background_usage_attempted_at)
	return (manual == nil or due.attempt_is_due(manual, now, interval))
		and (background == nil or due.attempt_is_due(background, now, interval))
end

local function background_usage_due(self: Engine, record: { [string]: any }?, now: number): boolean
	return usage_due(record, now, self.settings.intervals.windows) and claude_usage.available(self.deps)
end

local function is_due(self: Engine, job: Job, record: { [string]: any }?, now: number, mode: RefreshMode): boolean
	if mode == "panel" then
		return is_claude_limits(job)
	end
	if is_claude_limits(job) then
		if mode == "usage" then
			return usage_due(record, now, due.REFRESH_FLOOR_S)
		end
		if self.unchecked_claude[job.key] then
			return true
		end
	end
	-- A previously usable Claude reading can expire before its next regular
	-- poll. Failed reads still wait for the usual interval or a newer snapshot.
	if mode == "due" and is_claude_limits(job) and record ~= nil and FETCHED_STATES[record.state]
		and freshness.needs_claude_reading(record.state, util.parse_iso(record.fetched_at), record.windows, now)
		and background_usage_due(self, record, now) then
		return true
	end
	local poll_mode: RefreshMode = if mode == "usage" then "force" else mode
	local settings = self.settings
	if job.kind == "balance" and settings.openrouter == nil and record == nil then
		-- Auto mode without a cached balance: probe the Keychain for a key.
		local last_probe = self.last_probe
		if last_probe == nil then
			return true
		end
		local floor = if poll_mode == "force" then due.REFRESH_FLOOR_S else settings.intervals.balance
		return due.attempt_is_due(last_probe, now, floor)
	end
	return due.record_is_due(job.kind, job.vendor, record, settings.intervals, now, poll_mode)
end

local function refresh(self: Engine, mode: RefreshMode, account_id: string?)
	if self.refreshing then
		if mode == "usage" then
			local queued = self.queued_usage
			if queued == nil then
				self.queued_usage = { account_id = account_id }
			elseif queued.account_id ~= account_id then
				queued.account_id = nil
			end
		elseif mode == "panel" and not self.queued_panel then
			self.queued_panel = true
			for key, record in self.cache.sources do
				if record.vendor == "claude" and cache_mod.fields_for(key) == cache_mod.LIMIT_FIELDS then
					self.unchecked_claude[key] = true
				end
			end
			-- Include Claude jobs without a cached reading and restore the
			-- reading indicator for jobs that already finished.
			local jobs, limits = self.refresh_jobs, self.refreshing_limits
			if jobs ~= nil and limits ~= nil then
				for _, job in jobs do
					if is_claude_limits(job) and job.spec ~= nil then
						self.unchecked_claude[job.key] = true
						limits[job.spec.id] = true
					end
				end
			end
			self:publish()
		end
		return
	end
	local deps = self.deps
	self.settings = load_settings(self)
	if self.settings.failed then
		-- An unusable config.json: fetch, prune and save nothing.
		self:publish()
		return
	end

	local loaded = load_cache(self)
	if loaded == nil then
		self.store_error = STORAGE_ERROR
	else
		self.store_error = nil
		if not self.unsaved then
			self.cache = loaded
		end
	end

	local now = deps.now()
	local jobs = plan(self.settings)
	local pruned = bind_cache(self, jobs)
	local current = self.cache
	local sources = current.sources

	local due_jobs: { Job } = {}
	local new_snapshots: { [string]: SourceResult }? = nil
	local refreshing_limits: { [string]: boolean }? = nil
	for _, job in jobs do
		local spec = job.spec
		if account_id ~= nil and (spec == nil or spec.id ~= account_id) then
			continue
		end
		local previous = sources[job.key]
		local due_for_poll = is_due(self, job, previous, now, mode)
		local snapshot: SourceResult? = nil
		if not due_for_poll and mode == "due" and is_claude_limits(job) and spec ~= nil and previous ~= nil then
			snapshot = claude.new_snapshot(deps, spec, now, previous)
			if snapshot ~= nil then
				local collected = new_snapshots or {}
				collected[job.key] = snapshot
				new_snapshots = collected
			end
		end
		if due_for_poll or snapshot ~= nil then
			table.insert(due_jobs, job)
			if job.kind == "windows" and job.spec ~= nil then
				local included = refreshing_limits or {}
				included[job.spec.id] = true
				refreshing_limits = included
			end
			if mode == "panel" then
				self.unchecked_claude[job.key] = true
			end
		end
	end

	if #due_jobs == 0 then
		if pruned or self.unsaved then
			save(self, current)
		end
		self:publish()
		return
	end

	self.refreshing = true
	self.refreshing_limits = refreshing_limits
	self.refresh_jobs = due_jobs
	self:publish()
	self.generation += 1
	local gen = self.generation
	local attempted_at = util.iso_utc(now)
	local deadline = deps.monotonic_ms() + REFRESH_BUDGET_MS
	local pending = #due_jobs
	local results: { [string]: SourceResult } = {}
	local usage_attempts: { [string]: UsageAttempt } = {}
	local merged: { [string]: boolean } = {}
	local starting = true
	local finished = false
	local auto_openrouter = self.settings.openrouter == nil
	local openrouter_key = (self.settings.keys or {})[openrouter.KEY_NAME]
	local timer: types.TimerHandle? = nil

	local function alive(): boolean
		return gen == self.generation and not finished and deps.monotonic_ms() <= deadline
	end

	-- Merge each source once: a second merge would take the new record for the
	-- previous reading.
	local function merge_job(job: Job)
		if merged[job.key] then
			return
		end
		local outcome = results[job.key] or result.make("timeout")
		if job.kind == "balance" then
			self.last_probe = now
			self.openrouter_available = outcome.state ~= "skip" and outcome.reason ~= "openrouter-key-missing"
		end
		if job.kind == "balance" and outcome.state == "skip" then
			sources[job.key] = nil
		else
			local record = merge(job, sources[job.key], outcome, attempted_at, usage_attempts[job.key])
			record.binding = self.bindings[job.key]
			sources[job.key] = record
			if not self.queued_panel or not is_claude_limits(job) then
				self.unchecked_claude[job.key] = nil
			end
		end
		merged[job.key] = true
	end

	-- Show a finished source while others are still being read. finish() saves
	-- the cache once, and retries and reports a failed merge.
	local function show(job: Job)
		if not pcall(merge_job, job) then
			return
		end
		if refreshing_limits ~= nil and job.kind == "windows" and job.spec ~= nil and not self.unchecked_claude[job.key] then
			refreshing_limits[job.spec.id] = nil
		end
		if not starting then
			self:publish()
		end
	end

	local function finish()
		if finished then
			return
		end
		finished = true
		if timer ~= nil then
			pcall(timer.cancel, timer)
		end
		local ok = pcall(function()
			for _, job in due_jobs do
				merge_job(job)
			end
			save(self, current)
		end)
		if not ok then
			deps.warn("ai-limits: refresh results not merged")
		end
		self.refreshing = false
		self.refreshing_limits = nil
		self.refresh_jobs = nil
		self:publish()
		local queued, panel = self.queued_usage, self.queued_panel
		self.queued_usage, self.queued_panel = nil, nil
		if queued ~= nil then
			self:refresh("usage", queued.account_id)
		end
		if panel then
			self:refresh("panel")
		end
	end

	timer = deps.after(REFRESH_BUDGET_MS, finish)

	for _, job in due_jobs do
		local accepted = false
		local function done(outcome: any)
			if accepted then
				return
			end
			accepted = true
			if finished or gen ~= self.generation then
				return
			end
			if deps.monotonic_ms() <= deadline then
				results[job.key] = sanitize(outcome)
			end
			pending -= 1
			if pending == 0 then
				finish()
			elseif results[job.key] ~= nil then
				show(job)
			end
		end

		-- Source callbacks run under pcall too: a raise ends the job as bad-response.
		local job_deps = table.clone(deps)
		job_deps.run = function(argv, opts, callback)
			deps.run(argv, opts, function(r)
				if not pcall(callback, r) then
					done(result.make("error", "bad-response"))
				end
			end)
		end

		local claude_limits = is_claude_limits(job)
		local previous = sources[job.key]
		local manual_usage = claude_limits and mode == "usage"
		local panel_usage = mode == "panel" and usage_due(previous, now, due.REFRESH_FLOOR_S)
		local background_usage = claude_limits and mode == "due" and background_usage_due(self, previous, now)
		local budget = if manual_usage or panel_usage or background_usage then USAGE_TIMEOUT_MS else SOURCE_TIMEOUT_MS
		local timeout_ms = math.floor(math.min(budget, deadline - deps.monotonic_ms()))
		if timeout_ms <= 0 then
			done(result.make("timeout"))
		else
			local on_usage = if panel_usage or background_usage then function()
				usage_attempts[job.key] = if background_usage then "background" else "interactive"
			end else nil
			if manual_usage then
				usage_attempts[job.key] = "interactive"
			end
			local claude_options: claude.Options? = if claude_limits then {
				mode = mode,
				previous = previous,
				on_usage = on_usage,
				snapshot = if new_snapshots ~= nil then new_snapshots[job.key] else nil,
			} else nil
			if not pcall(
				start_job, job_deps, job, timeout_ms, now, auto_openrouter, openrouter_key, done, alive, claude_options, mode ~= "due"
			) then
				done(result.make("error", "bad-response"))
			end
		end
	end

	-- Sources that finished while the others were being started.
	starting = false
	if not finished and next(merged) ~= nil then
		self:publish()
	end
end

local function new(deps: Deps, store: Store): Engine
	local self: Engine = {
		deps = deps,
		store = store,
		settings = nil :: any,
		cache = cache_mod.empty(),
		bindings = {},
		unchecked_claude = {},
		payload = {},
		refreshing = false,
		openrouter_available = false,
		last_probe = nil,
		store_error = nil,
		unsaved = false,
		generation = 0,
		listeners = {},
		on_change = on_change,
		publish = publish,
		refresh = refresh,
	}
	self.settings = load_settings(self)
	local loaded = load_cache(self)
	if loaded == nil then
		self.store_error = STORAGE_ERROR
	else
		self.cache = loaded
	end
	if not self.settings.failed then
		local jobs = plan(self.settings)
		bind_cache(self, jobs)
		for _, job in jobs do
			if is_claude_limits(job) and self.cache.sources[job.key] ~= nil then
				self.unchecked_claude[job.key] = true
			end
		end
	end
	self.payload = build_payload(self) or {}
	return self
end

-- History must also survive a clean restart, but not a different Claude
-- login in the same profile or a login explicitly rejected by the CLI.
local function history_bindings(self: Engine): { [string]: string }
	local bindings = self.bindings
	for key, record in self.cache.sources do
		if record.claude_login ~= nil or record.claude_snapshot_after ~= nil then
			if bindings == self.bindings then
				bindings = table.clone(bindings)
			end
			local binding = self.bindings[key]
			if binding ~= nil then
				bindings[key] = self.deps.sha256_hex(binding .. ":" .. (record.claude_login or "")
					.. ":" .. (record.claude_snapshot_after or ""))
			end
		end
	end
	return bindings
end

return {
	Engine = { new = new },
	history_bindings = history_bindings,
	plan = plan,
	merge = merge,
	REFRESH_BUDGET_MS = REFRESH_BUDGET_MS,
}
