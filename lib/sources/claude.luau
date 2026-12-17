--!strict
-- Claude quota from the status line or /usage, checked against the CLI login.

local usage = require("./claude_usage")
local freshness = require("../freshness")
local plans = require("../plans")
local result = require("../result")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type AccountSpec = types.AccountSpec
type SourceResult = types.SourceResult
type Window = { kind: string, used_pct: number, reset_at: string }
export type Options = {
	previous: { [string]: any }?,
	mode: types.RefreshMode,
	on_usage: (() -> ())?,
	snapshot: SourceResult?,
}

local claude = {}

local MAX_SNAPSHOT_BYTES = 8192
local MAX_AUTH_BYTES = 16384
local AUTH_TIMEOUT_MS = 2000

function claude.directory(deps: Deps, config_dir: string?): string
	return if config_dir ~= nil then util.normalize_path(config_dir) else deps.home .. "/.claude"
end

local function auth_status(deps: Deps, config_dir: string?, timeout_ms: number, done: (types.RunResult) -> ())
	-- An explicit override, even to ~/.claude, changes Claude Code's global
	-- configuration file. Without one, launch exactly as the default CLI.
	local timeout = math.min(timeout_ms, AUTH_TIMEOUT_MS)
	if config_dir == nil then
		deps.run({ "env", "-u", "CLAUDE_CONFIG_DIR", "claude", "auth", "status" }, { timeout_ms = timeout }, done)
	else
		deps.run({ "claude", "auth", "status" }, {
			timeout_ms = timeout,
			env = { CLAUDE_CONFIG_DIR = claude.directory(deps, config_dir) },
		}, done)
	end
end

local function epoch_seconds(raw: any): number?
	local value = util.finite(raw)
	if value == nil or value < 0 or value ~= math.floor(value) or not util.in_time_range(value) then
		return nil
	end
	return value
end

local function add_window(windows: { Window }, raw: any, kind: string): boolean
	if raw == nil then
		return true
	end
	if not util.is_object(raw) then
		return false
	end
	local used = util.finite(raw.used_percentage)
	local reset = epoch_seconds(raw.resets_at)
	if used == nil or used < 0 or used > 100 or reset == nil then
		return false
	end
	table.insert(windows, { kind = kind, used_pct = util.round(used, 1), reset_at = util.iso_utc(reset) })
	return true
end

local function read_snapshot(deps: Deps, spec: AccountSpec, now: number): SourceResult
	local directory = claude.directory(deps, spec.config_dir)
	local path = (if directory == "/" then "" else directory) .. "/ai-limits-status.json"
	local text, failure = deps.read_file(path, MAX_SNAPSHOT_BYTES)
	if text == nil then
		return if failure == "missing" then result.make("not-configured", "claude-statusline-missing") else result.make("error", "bad-response")
	end

	local ok, payload = deps.decode_json(text)
	if not ok or not util.is_object(payload) or payload.schema ~= 1 then
		return result.make("error", "bad-response")
	end
	local observed_at = epoch_seconds(payload.observed_at)
	if observed_at == nil or observed_at > now then
		return result.make("error", "bad-response")
	end

	local windows: { Window } = {}
	if not add_window(windows, payload.five_hour, "session") or not add_window(windows, payload.seven_day, "week") then
		return result.make("error", "bad-response")
	end
	return {
		state = if payload.five_hour == nil and payload.seven_day ~= nil then "no-session" else "ok",
		observed_at = observed_at,
		data = { windows = windows },
	}
end

-- A snapshot written after the last poll can be read before the next login
-- check is due. Don't retry a failed login check on the same old input.
function claude.new_snapshot(deps: Deps, spec: AccountSpec, now: number, previous: { [string]: any }): SourceResult?
	local snapshot = read_snapshot(deps, spec, now)
	local observed = snapshot.observed_at
	if observed == nil then
		return nil
	end
	local attempted = util.parse_iso(previous.attempted_at)
	local fetched = util.parse_iso(previous.fetched_at)
	if (attempted ~= nil and observed < attempted) or (fetched ~= nil and observed <= fetched) then
		return nil
	end
	return snapshot
end

local function login_digest(deps: Deps, status: { [string]: any }): string?
	-- Older CLIs and some sessions omit these fields. Never keep either
	-- field itself, or mistake a known organization alone for a user.
	local email, org = status.email, status.orgId
	if type(email) ~= "string" or email == "" then
		return nil
	end
	return deps.sha256_hex(deps.encode_json({ "claude-login", email, if type(org) == "string" then org else "" }, false))
end

local function always_alive(): boolean
	return true
end

function claude.fetch(
	deps: Deps,
	spec: AccountSpec,
	timeout_ms: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?,
	options: Options?
)
	local is_alive = alive or always_alive
	if not is_alive() then
		done(result.make("timeout"))
		return
	end
	local mode = if options ~= nil then options.mode else "due"
	local previous = if options ~= nil then options.previous else nil
	local snapshot = if options ~= nil then options.snapshot else nil
	local reading = if mode == "usage" then nil else snapshot or read_snapshot(deps, spec, deps.now())
	local on_usage = if options == nil then nil else options.on_usage
	if mode ~= "panel" and on_usage == nil and reading ~= nil and reading.observed_at == nil
		and (previous == nil or (previous.fetched_at == nil and previous.claude_login == nil
			and previous.claude_snapshot_after == nil)) then
		done(reading)
		return
	end

	local start = deps.monotonic_ms()
	auth_status(deps, spec.config_dir, timeout_ms, function(auth)
		if not is_alive() then
			return
		end
		local remaining = timeout_ms - (deps.monotonic_ms() - start)
		if auth.timed_out or remaining <= 0 then
			done(result.make("timeout", "claude-auth-timeout"))
			return
		end
		local decoded = false
		local status: any = nil
		if (auth.status == 0 or auth.status == 1) and #auth.stdout <= MAX_AUTH_BYTES then
			decoded, status = deps.decode_json(auth.stdout)
		end
		if not decoded or not util.is_object(status) or type(status.loggedIn) ~= "boolean"
			or (status.loggedIn and type(status.authMethod) ~= "string") then
			done(result.make("error", "claude-auth-unavailable"))
			return
		end

		local now = deps.now()
		if not status.loggedIn or status.authMethod ~= "claude.ai"
			or (status.apiProvider ~= nil and status.apiProvider ~= "firstParty") then
			done(result.make(if status.loggedIn then "no-credentials" else "not-logged-in", "claude-usage-login", nil, {
				claude_snapshot_after = util.iso_utc(now),
				claude_login_changed = true,
			}))
			return
		end
		if auth.status ~= 0 then
			done(result.make("error", "claude-auth-unavailable"))
			return
		end

		local login = login_digest(deps, status)
		local prior_login = if previous == nil then nil else previous.claude_login
		local changed = login ~= nil and prior_login ~= nil and login ~= prior_login
		local after = if changed then now elseif previous ~= nil then util.parse_iso(previous.claude_snapshot_after) else nil
		local plan = if spec.plan == nil then plans.label("claude", status.subscriptionType) else nil
		local function complete(outcome: SourceResult)
			outcome.data.claude_login = login or prior_login
			outcome.data.claude_snapshot_after = if after ~= nil then util.iso_utc(after) else nil
			outcome.data.claude_login_changed = if changed then true else nil
			if freshness.current(outcome.state, false) then
				outcome.data.plan = plan
			end
			done(outcome)
		end

		if reading ~= nil and after ~= nil and reading.observed_at ~= nil and reading.observed_at <= after then
			reading = result.make("error", "claude-login-changed")
		end
		local needs_reading = reading ~= nil
			and freshness.needs_claude_reading(reading.state, reading.observed_at, reading.data.windows, now)
		if (mode == "panel" or mode == "due") and reading ~= nil then
			local fetched = if previous == nil then nil else util.parse_iso(previous.fetched_at)
			if previous ~= nil and fetched ~= nil and not changed
				and not freshness.needs_claude_reading(previous.state, fetched, previous.windows, now)
				and (needs_reading or (reading.observed_at ~= nil and reading.observed_at <= fetched)) then
				complete({
					state = previous.state,
					observed_at = fetched,
					data = { windows = previous.windows, reading_source = previous.reading_source },
				})
				return
			end
		end

		if reading == nil or (on_usage ~= nil and needs_reading) then
			if on_usage ~= nil then
				on_usage()
			end
			local dir = if spec.config_dir == nil then "" else claude.directory(deps, spec.config_dir)
			usage.fetch(deps, dir, plan, remaining, complete, is_alive)
		elseif reading ~= nil then
			complete(reading)
		end
	end)
end

return claude
