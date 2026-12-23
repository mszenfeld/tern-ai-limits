-- The refresh engine (port of tests/test_engine.py plus plan step 6, R4, R5, R7, R8).

local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local json = require("./support/json")
local util = require("../lib/util")
local due = require("../lib/due")
local history = require("../lib/history")
local settings_mod = require("../lib/settings")
local engine_mod = require("../lib/engine")

local Engine = engine_mod.Engine
local NOW = fixture.NOW
local HOME = fixture.HOME
local CLAUDE_FILE = HOME .. "/.claude" .. fixture.CLAUDE_SNAPSHOT

local function iso(t_: number): string
	return util.iso_utc(t_)
end

local function encoded(value: any): string
	return json.encode(value, false)
end

local function json_roundtrip(value: any): any
	return require("@lune/serde").decode("json", encoded(value))
end

-- A macOS deps with one config, an in-memory store and an engine.
local function setup(raw: any, opts: any?): (any, any)
	local o = opts or {}
	local deps = fake.deps({ now = NOW, platform = o.platform or "macos", files = o.files, codex = o.codex })
	fake.write_config(deps, raw)
	return deps, fake.store(deps)
end

local function scenario_engine(): (any, any, any)
	local sc = fixture.scenario()
	local engine = Engine.new(sc.deps, sc.store)
	return sc, engine, sc.deps
end

local function security_runs(deps: any): number
	return fake.count_runs(deps, "/usr/bin/security")
end

t.test("engine: plan lists both jobs of each valid account, then OpenRouter unless disabled", function()
	local settings = settings_mod.parse(fixture.scenario().raw, HOME, function()
		return nil
	end, function()
		return false
	end)
	local jobs = engine_mod.plan(settings)
	t.eq(#jobs, 11)
	t.eq({ jobs[1].key, jobs[2].key }, { "claude:limits", "claude:credits" })
	t.eq({ jobs[1].kind, jobs[2].kind }, { "windows", "costs" })
	t.eq({ jobs[11].key, jobs[11].kind, jobs[11].vendor }, { "openrouter", "balance", "openrouter" })
	for _, job in jobs do
		t.falsy(string.find(job.key, "broken", 1, true), job.key)
	end
	settings.openrouter = false
	t.eq(#engine_mod.plan(settings), 10)
	settings.openrouter = nil
	t.eq(#engine_mod.plan(settings), 11, "auto mode is planned and probed by the due rules")
end)

t.test("engine: merge keeps successful data only through transient failures", function()
	local job = { key = "a:limits", kind = "windows", vendor = "claude" }
	local previous = {
		vendor = "claude",
		state = "ok",
		attempted_at = "2026-11-02T13:00:00Z",
		fetched_at = "2026-11-02T13:00:00Z",
		plan = "Max",
		windows = { { kind = "week", used_pct = 1 } },
	}
	local at = "2026-11-02T13:49:00Z"
	for _, outcome in {
		{ state = "timeout", data = {} },
		{ state = "error", reason = "http", http_status = 502, data = {} },
		{ state = "error", reason = "rate-limited", http_status = 429, data = {} },
		{ state = "error", reason = "network", data = {} },
	} do
		local record = engine_mod.merge(job :: any, previous, outcome :: any, at)
		t.eq(record, {
			vendor = "claude",
			state = outcome.state,
			reason = outcome.reason,
			http_status = outcome.http_status,
			attempted_at = at,
			fetched_at = previous.fetched_at,
			plan = "Max",
			windows = previous.windows,
		})
	end
	local cleared = engine_mod.merge(job :: any, previous, { state = "error", reason = "bad-response", data = {} }, at)
	t.eq(cleared, { vendor = "claude", state = "error", reason = "bad-response", attempted_at = at })
	local fresh = engine_mod.merge(job :: any, previous, { state = "ok", data = { plan = "Pro", token = "x" } }, at)
	t.eq(fresh, { vendor = "claude", state = "ok", attempted_at = at, fetched_at = at, plan = "Pro" })
	local credits_job = { key = "a:credits", kind = "costs", vendor = "claude" }
	local configured = engine_mod.merge(credits_job :: any, nil, { state = "not-configured", data = { provider = "anthropic" } }, at)
	t.eq(configured, { vendor = "claude", state = "not-configured", provider = "anthropic", attempted_at = at })
	local unfetched = { vendor = "claude", state = "error", reason = "rate-limited", cycle_start = iso(NOW - 86400) }
	local metadata = engine_mod.merge(credits_job :: any, unfetched, { state = "error", reason = "http", data = { cycle_start = at } }, at)
	t.eq(metadata.cycle_start, at, "no successful snapshot: the latest metadata wins")
	t.eq(metadata.fetched_at, nil)
end)

t.test("engine: due matrix including denial and vendor change", function()
	local intervals = settings_mod.default_intervals()
	for kind, interval in { windows = 300, costs = 1800, balance = 300 } do
		for _, case in { { "due", interval - 1, false }, { "due", interval, true }, { "force", 29, false }, { "force", 30, true } } do
			local record = { vendor = "claude", attempted_at = iso(NOW - case[2]) }
			t.eq(due.record_is_due(kind, "claude", record, intervals, NOW, case[1]), case[3], kind .. " " .. case[1] .. " " .. case[2])
		end
		local future = { vendor = "claude", attempted_at = iso(NOW + 3600) }
		t.truthy(due.record_is_due(kind, "claude", future, intervals, NOW, "due"), "clock rollback")
		t.truthy(due.record_is_due(kind, "claude", future, intervals, NOW, "force"), "manual refresh after rollback")
		for _, record in { false, {}, { attempted_at = "broken" }, { vendor = "codex", attempted_at = iso(NOW) } } do
			t.truthy(due.record_is_due(kind, "claude", record or nil, intervals, NOW, "due"), kind)
		end
		for _, reason in { "keychain-denied", "keychain-timeout" } do
			local record = { vendor = "claude", reason = reason, attempted_at = iso(NOW - 86400) }
			t.falsy(due.record_is_due(kind, "claude", record, intervals, NOW, "due"), reason)
			t.truthy(due.record_is_due(kind, "claude", record, intervals, NOW, "force"), reason)
			record.attempted_at = iso(NOW + 3600)
			t.falsy(due.record_is_due(kind, "claude", record, intervals, NOW, "due"), "rollback does not retry Keychain denials")
			t.truthy(due.record_is_due(kind, "claude", record, intervals, NOW, "force"), "rollback allows manual retry")
		end
	end
end)

t.test("engine: Keychain failures for Admin keys pause automatic requests until a manual refresh", function()
	for _, case in { { { status = 36 }, "no-credentials", "keychain-denied" }, { { timed_out = true }, "timeout", "keychain-timeout" } } do
		local deps, store = setup({
			accounts = { { id = "sample", vendor = "claude", credits = { cycle_day = 1 } } },
			openrouter = false,
		})
		fake.on_run(deps, fake.secret_argv("AI_LIMITS_ANTHROPIC_ADMIN_KEY"), case[1])
		local engine = Engine.new(deps, store)
		for _, step in { { 0, "force", 1 }, { 29, "force", 1 }, { 30, "force", 2 }, { 1900, "due", 2 }, { 1931, "force", 3 } } do
			fake.set_now(deps, NOW + step[1])
			engine:refresh(step[2])
			t.eq(security_runs(deps), step[3], case[3] .. " at " .. step[1])
			local record = engine.cache.sources["sample:credits"]
			t.eq({ record.state, record.reason }, { case[2], case[3] })
			t.eq(store.saved().sources["sample:credits"], record)
		end
		t.eq(#deps.calls.http, 0)
		fake.check(deps)
	end
end)

t.test("engine: due and force respect the attempt floor and intervals", function()
	local sc, engine, deps = scenario_engine()
	engine:refresh("force")
	local requests, runs = #deps.calls.http, #deps.calls.run
	t.eq(requests, 4)
	t.eq(#deps.calls.spawn, 1)
	local snapshot = encoded(engine.cache)
	for _, step in { { 20, "force" }, { 60, "due" } } do
		fake.set_now(deps, NOW + step[1])
		engine:refresh(step[2])
		t.eq(encoded(engine.cache), snapshot, step[2])
		t.eq({ #deps.calls.http, #deps.calls.run, #deps.calls.spawn }, { requests, runs, 1 }, step[2])
	end
	fake.set_now(deps, NOW + 31)
	engine:refresh("force")
	t.eq(#deps.calls.http, requests * 2)
	t.eq(#deps.calls.spawn, 2)
	for key, record in engine.cache.sources do
		t.eq(record.attempted_at, iso(NOW + 31), key)
	end
	t.eq(sc.store.saved(), json_roundtrip(engine.cache))
end)

t.test("engine: a manual refresh after clock rollback restarts the Codex and OpenRouter floors", function()
	local path = fixture.CODEX_HOME
	local deps, store = setup({
		accounts = { { id = "codex", vendor = "codex", codex_home = path } },
	}, { codex = { [path] = fixture.codex_limits() } })
	fake.on_run(deps, fake.secret_argv("AI_LIMITS_OPENROUTER_KEY"), { status = 44 })
	local engine = Engine.new(deps, store)
	engine:refresh("force")
	fake.set_now(deps, NOW - 3600)
	engine:refresh("force")
	t.eq(engine.payload.accounts[1].limits.attempted_at, iso(NOW - 3600))
	t.eq({ #deps.calls.spawn, security_runs(deps) }, { 2, 2 })

	fake.set_now(deps, NOW - 3600 + 29)
	engine:refresh("force")
	t.eq({ #deps.calls.spawn, security_runs(deps) }, { 2, 2 })
	fake.set_now(deps, NOW - 3600 + 30)
	engine:refresh("force")
	t.eq({ #deps.calls.spawn, security_runs(deps) }, { 3, 3 })
end)

t.test("engine: Codex timeouts stop the process, carry usage and retry at the windows interval", function()
	local path = fixture.CODEX_HOME
	local deps, store = setup({
		accounts = { { id = "main", vendor = "codex", codex_home = path } },
		openrouter = false,
	}, { codex = { [path] = fixture.codex_limits() } })
	local engine = Engine.new(deps, store)
	engine:refresh("force")
	local previous = engine.cache.sources["main:limits"]
	t.eq(previous.state, "ok")

	deps.codex[path] = fake.HANG
	fake.set_now(deps, NOW + 300)
	engine:refresh("due")
	t.truthy(engine.refreshing)
	fake.fire_timers(deps)
	local timeout = engine.cache.sources["main:limits"]
	t.eq(timeout.state, "timeout")
	t.eq(timeout.fetched_at, previous.fetched_at)
	t.eq(timeout.windows, previous.windows)
	t.truthy(deps.calls.spawn[2].stopped)
	t.falsy(engine.refreshing)

	deps.codex[path] = fixture.codex_limits()
	fake.set_now(deps, NOW + 599)
	engine:refresh("due")
	t.eq(#deps.calls.spawn, 2)
	fake.set_now(deps, NOW + 600)
	engine:refresh("due")
	t.eq(#deps.calls.spawn, 3)
	t.eq(engine.cache.sources["main:limits"].state, "ok")
	t.eq(engine.cache.sources["main:limits"].fetched_at, iso(NOW + 600))
end)

t.test("engine: transient cost failures carry the previous data and fetch time", function()
	local sc, engine, deps = scenario_engine()
	engine:refresh("force")
	local previous = table.clone(engine.cache.sources["claude:credits"])
	for index, case in {
		{ { status = 429, body = "" }, "error" },
		{ { status = 502, body = "" }, "error" },
		{ { curl_exit = 7 }, "error" },
		{ { curl_exit = 28 }, "timeout" },
	} do
		fake.route(deps, fixture.ANTHROPIC_COST_URL, sc.keys.AI_LIMITS_ANTHROPIC_ADMIN_KEY, case[1])
		fake.set_now(deps, NOW + 31 * index)
		engine:refresh("force")
		local record = engine.cache.sources["claude:credits"]
		t.eq(record.state, case[2], "case " .. index)
		t.eq(record.fetched_at, previous.fetched_at, "case " .. index)
		t.eq(record.spent_usd, previous.spent_usd, "case " .. index)
		t.eq({ record.daily_from, record.daily_usd }, { previous.daily_from, previous.daily_usd }, "case " .. index)
		t.eq(record.attempted_at, iso(NOW + 31 * index), "case " .. index)
	end
end)

t.test("engine: a removed or malformed Claude snapshot clears data without exposing its contents", function()
	local _, engine, deps = scenario_engine()
	for index, case in {
		{ text = "malformed private contents", state = "error", reason = "bad-response" },
		{ state = "not-configured", reason = "claude-statusline-missing" },
	} do
		deps.files[CLAUDE_FILE] = fixture.claude_snapshot(NOW, 89)
		fake.set_now(deps, NOW + 62 * (index - 1))
		engine:refresh("force")
		t.eq(engine.cache.sources["claude:limits"].fetched_at, iso(NOW))
		deps.files[CLAUDE_FILE] = case.text
		fake.set_now(deps, NOW + 62 * (index - 1) + 31)
		engine:refresh("force")
		local record = engine.cache.sources["claude:limits"]
		t.eq({ record.state, record.reason }, { case.state, case.reason })
		t.eq(record.fetched_at, nil)
		t.eq(record.windows, nil)
		t.falsy(string.find(encoded(engine.cache), "private contents", 1, true))
		t.falsy(string.find(encoded(engine.payload), "private contents", 1, true))
		t.falsy(string.find(table.concat(deps.calls.warn, "\n"), "private contents", 1, true))
		t.falsy(engine.refreshing)
	end
end)

t.test("engine: old subscription bindings are discarded without polling unchanged cost sources", function()
	local sc, engine, deps = scenario_engine()
	engine:refresh("force")
	local previous = sc.store.saved()
	for key, parts in {
		["claude:limits"] = { "claude", "windows", "macos", "default", HOME .. "/.claude" },
		["codex:limits"] = { "codex", "windows", "macos", fixture.CODEX_HOME },
	} do
		previous.sources[key].binding = deps.sha256_hex(encoded(parts))
		previous.sources[key].windows[1].used_pct = 99
	end
	sc.store.save_cache(previous)
	deps.files[CLAUDE_FILE] = nil
	deps.codex[fixture.CODEX_HOME] = nil

	local restarted = Engine.new(deps, sc.store)
	t.eq(restarted.payload.accounts[1].limits.windows, {})
	t.eq(restarted.payload.accounts[5].limits.windows, {})
	t.eq(restarted.payload.accounts[1].credits.spent_usd, 58)
	local requests = #deps.calls.http
	restarted:refresh("due")
	t.eq(#deps.calls.http, requests, "unchanged API costs and balance are not due")
	t.eq(restarted.payload.accounts[1].limits.reason, "claude-statusline-missing")
	t.eq(restarted.payload.accounts[5].limits.state, "not-logged-in")
	t.eq(restarted.payload.accounts[1].credits.spent_usd, 58)
end)

t.test("engine: legacy readings without a binding never appear before or after a failed poll", function()
	local sc = fixture.scenario()
	sc.store.save_cache({
		schema = 1,
		sources = {
			["gone:limits"] = { vendor = "claude", state = "ok" },
			["claude:limits"] = {
				vendor = "codex",
				state = "ok",
				attempted_at = iso(NOW),
				fetched_at = iso(NOW),
				plan = "Wrong",
				windows = { { kind = "week", used_pct = 99 } },
			},
		},
	})
	sc.deps.files[CLAUDE_FILE] = nil
	local engine = Engine.new(sc.deps, sc.store)
	t.eq(engine.payload.accounts[1].limits.windows, {}, "legacy readings are not shown on load")
	engine:refresh("due")
	t.eq(engine.cache.sources["gone:limits"], nil)
	local record = engine.cache.sources["claude:limits"]
	t.eq(record.vendor, "claude")
	t.eq(record.plan, nil)
	t.eq(record.fetched_at, nil)
	t.eq(sc.store.saved().sources["gone:limits"], nil)
end)

t.test("engine: removing all sources clears both the displayed readings and the update time", function()
	local sc, engine, deps = scenario_engine()
	engine:refresh("force")
	t.eq(engine.payload.updated_at, iso(NOW))
	fake.write_config(deps, { accounts = json.array({}), openrouter = false })
	fake.set_now(deps, NOW + 60)
	engine:refresh("due")
	t.eq(engine.payload.updated_at, nil)
	t.eq(sc.store.saved(), { schema = 1, sources = {} })
end)

t.test("engine: a different profile under the same id never sees or carries the previous reading", function()
	for _, vendor in { "claude", "codex" } do
		local old, new = HOME .. "/old", HOME .. "/new"
		local field = if vendor == "claude" then "config_dir" else "codex_home"
		local account = { id = "main", vendor = vendor, [field] = old }
		local config = { accounts = { account }, openrouter = false }
		local deps, store = setup(config, {
			files = { [old .. fixture.CLAUDE_SNAPSHOT] = fixture.claude_snapshot(NOW, 89) },
			codex = { [old] = fixture.codex_limits(), [new] = fake.HANG },
		})
		local engine = Engine.new(deps, store)
		engine:refresh("force")
		t.truthy(#engine.payload.accounts[1].limits.windows > 0, vendor)

		account.label = "Renamed"
		fake.write_config(deps, config)
		local restarted = Engine.new(deps, store)
		t.eq(restarted.payload.accounts[1].label, "Renamed")
		local previous = engine.payload.accounts[1].limits.windows
		t.eq(restarted.payload.accounts[1].limits.windows, if vendor == "claude" then {} else previous)
		local reads, spawns = #deps.calls.read, #deps.calls.spawn
		restarted:refresh("due")
		t.eq(#deps.calls.read, reads + (if vendor == "claude" then 2 else 1))
		t.eq(restarted.payload.accounts[1].limits.windows, previous, "only a verified Claude login restores the reading")
		t.eq(#deps.calls.spawn, spawns, "a rename starts no interactive CLI")

		account[field] = new
		fake.write_config(deps, config)
		local cold = Engine.new(deps, store)
		t.eq(cold.payload.accounts[1].limits.windows, {}, "no prior reading on restart")
		t.eq(cold.payload.updated_at, nil)
		local readings = {}
		engine:on_change(function()
			table.insert(readings, engine.payload.accounts[1].limits)
		end)
		engine:refresh("due")
		fake.fire_timers(deps)
		t.eq(readings[1].windows, {}, "no prior reading during refresh")
		t.eq(engine.payload.accounts[1].limits.windows, {}, "no carry-over on failure")
		t.eq(engine.payload.accounts[1].limits.state, if vendor == "claude" then "not-configured" else "timeout")
		t.eq(engine.payload.updated_at, nil)
		fake.check(deps)
	end
end)

t.test("engine: a changed Claude login in the same directory invalidates readings and history across restart", function()
	local raw = { accounts = { { id = "main", vendor = "claude" } }, openrouter = false }
	local deps, store = setup(raw, { files = { [CLAUDE_FILE] = fixture.claude_snapshot(NOW, 89) } })
	local function sign_in(email: string, org: string)
		deps.claude_auth[HOME .. "/.claude"] = { stdout = encoded({
			loggedIn = true, authMethod = "claude.ai", email = email, orgId = org,
		}) }
	end
	sign_in("same@example.invalid", "old-private-org")
	local engine = Engine.new(deps, store)
	local h = history.empty()
	engine:on_change(function()
		history.reconcile(h, engine_mod.history_bindings(engine))
		history.record(h, engine.payload, deps.now())
	end)
	engine:refresh("due")
	t.truthy(h.tracks.main, "the first login has history")
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 11)
	t.falsy(string.find(store.text, "same@example.invalid", 1, true))
	t.falsy(string.find(store.text, "old-private-org", 1, true))
	t.falsy(string.find(encoded(engine.payload), "claude_login", 1, true))

	fake.set_now(deps, NOW + 5)
	sign_in("same@example.invalid", "new-private-org")
	local restarted = Engine.new(deps, store)
	restarted:on_change(function()
		history.reconcile(h, engine_mod.history_bindings(restarted))
		history.record(h, restarted.payload, deps.now())
	end)
	t.eq(restarted.payload.accounts[1].limits.windows, {}, "neither login has been verified since restart")
	restarted:refresh("due")
	t.eq(restarted.payload.accounts[1].limits.reason, "claude-login-changed")
	t.eq(restarted.payload.accounts[1].limits.windows, {})
	t.eq(h.tracks.main, nil, "the old organization's history is not reused")
	fake.set_now(deps, NOW + 40)
	restarted:refresh("force")
	t.eq(restarted.payload.accounts[1].limits.windows, {}, "polling the same file cannot revive the old snapshot")
	fake.set_now(deps, NOW + 72)
	deps.files[CLAUDE_FILE] = fixture.claude_snapshot(NOW + 72, 30)
	restarted:refresh("force")
	t.eq(restarted.payload.accounts[1].limits.windows[1].remaining_pct, 70)
	t.truthy(h.tracks.main, "the new organization can start its own history")
	fake.check(deps)
end)

t.test("engine: opening with a fresh Claude snapshot rechecks logout without probing /usage", function()
	local deps, store = setup({ accounts = { { id = "main", vendor = "claude" } }, openrouter = false },
		{ files = { [CLAUDE_FILE] = fixture.claude_snapshot(NOW, 89) } })
	local engine = Engine.new(deps, store)
	engine:refresh("due")
	fake.set_now(deps, NOW + 1)
	local profile = HOME .. "/.claude"
	deps.claude_auth[profile] = fake.HANG
	engine:refresh("panel")
	t.eq(engine.payload.accounts[1].limits.windows, {}, "hide the reading while checking the login")
	fake.release(deps, 1, { status = 1, stdout = '{"loggedIn":false,"authMethod":"none"}' })
	t.eq(engine.payload.accounts[1].limits.state, "not-logged-in")
	t.eq(engine.payload.accounts[1].limits.windows, {})
	t.eq(#deps.calls.spawn, 0)
	fake.check(deps)
end)

t.test("engine: invalid API spend settings leave working subscription limits and history intact", function()
	local sc, engine, deps = scenario_engine()
	local h = history.empty()
	engine:on_change(function()
		history.reconcile(h, engine_mod.history_bindings(engine))
		history.record(h, engine.payload, deps.now())
	end)
	engine:refresh("force")
	fake.set_now(deps, NOW + 10800)
	deps.files[CLAUDE_FILE] = fixture.claude_snapshot(NOW + 10800, 93)
	engine:refresh("due")
	local limits = engine.payload.accounts[1].limits
	local track = h.tracks.claude
	t.eq(#track.points, 2)
	t.eq(engine.payload.accounts[1].credits.spent_usd, 58)

	sc.raw.accounts[1].credits.cycle_day = 32
	fake.write_config(deps, sc.raw)
	fake.set_now(deps, NOW + 10801)
	local calls = #deps.calls.run
	engine:refresh("due")
	local account = engine.payload.accounts[1]
	t.eq(account.limits, limits)
	t.eq(h.tracks.claude, track)
	t.eq(account.credits.spent_usd, nil)
	t.eq(account.credits.state, "error")
	t.eq(#deps.calls.run, calls, "invalid spend does not read a key")
	fake.check(deps)
end)

t.test("engine: a Keychain remap invalidates costs and the balance without rereading usage", function()
	local sc, engine, deps = scenario_engine()
	engine:refresh("force")
	t.eq(engine.payload.balances[1].balance_usd, 9.6)
	local limits = engine.payload.accounts[1].limits
	t.eq(engine.payload.accounts[1].credits.spent_usd, 58)

	sc.raw.keys = {
		AI_LIMITS_ANTHROPIC_ADMIN_KEY = { service = "new-admin", account = "other" },
		AI_LIMITS_OPENROUTER_KEY = { service = "new-or" },
	}
	fake.write_config(deps, sc.raw)
	fake.on_run(deps, { "/usr/bin/security", "find-generic-password", "-s", "new-admin", "-a", "other", "-w" }, { status = 0, stdout = "new-admin-key\n" })
	fake.on_run(deps, { "/usr/bin/security", "find-generic-password", "-s", "new-or", "-w" }, { status = 0, stdout = "new-or-key\n" })
	fake.route(deps, fixture.ANTHROPIC_COST_URL, "new-admin-key", { status = 502, body = "" })
	fake.route(deps, fixture.OPENROUTER_URL, "Bearer new-or-key", { status = 429, body = "" })
	local count = #deps.calls.http
	engine:refresh("due")
	t.eq(#deps.calls.http, count + 2)
	t.eq(engine.payload.accounts[1].limits, limits)
	t.eq(engine.payload.accounts[1].credits.spent_usd, nil)
	t.eq(engine.payload.accounts[1].credits.http_status, 502)
	t.eq(engine.payload.balances[1].balance_usd, nil)
	t.eq(engine.payload.balances[1].http_status, 429)
	fake.check(deps)
end)

t.test("engine: rereading a Claude snapshot does not move its observation time", function()
	local deps, store = setup({ accounts = { { id = "main", vendor = "claude" } }, openrouter = false })
	local engine = Engine.new(deps, store)
	engine:refresh("force")
	t.eq(engine.payload.updated_at, nil, "missing snapshot is not a reading")
	t.eq(engine.payload.attempted_at, iso(NOW))
	deps.files[CLAUDE_FILE] = fixture.claude_snapshot(NOW + 25, 30)
	fake.set_now(deps, NOW + 30)
	engine:refresh("force")
	t.eq(engine.payload.updated_at, iso(NOW + 25))
	fake.set_now(deps, NOW + 60)
	engine:refresh("force")
	t.eq(engine.payload.updated_at, iso(NOW + 25))
	t.eq(engine.payload.accounts[1].limits.attempted_at, iso(NOW + 60))
	t.eq(engine.payload.accounts[1].limits.fetched_at, iso(NOW + 25))
	local restarted = Engine.new(deps, store)
	t.eq(restarted.payload.updated_at, nil, "the cached login has not been checked in this host")
	restarted:refresh("due")
	t.eq(restarted.payload.updated_at, iso(NOW + 25), "verification restores the original observation time")
end)

t.test("engine: synchronous sources finish inside refresh() with no timer left", function()
	local _, engine, deps = scenario_engine()
	local states = {}
	engine:on_change(function()
		table.insert(states, engine.payload.refreshing)
	end)
	engine:refresh("force")
	t.falsy(engine.refreshing)
	t.eq(states, { true, false })
	t.eq(engine.payload.updated_at, iso(NOW))
	t.eq(fake.pending_timers(deps), 0)
	t.truthy(deps.calls.spawn[1].stopped)
end)

t.test("engine: a refresh during a refresh is ignored", function()
	local _, engine, deps = scenario_engine()
	deps.codex[fixture.CODEX_HOME] = fake.HANG
	engine:refresh("force")
	t.truthy(engine.refreshing)
	t.truthy(engine.payload.refreshing)
	engine:refresh("force")
	t.eq(#deps.calls.spawn, 1)
	fake.fire_timers(deps)
	t.falsy(engine.refreshing)
	t.truthy(deps.calls.spawn[1].stopped)
end)

t.test("engine: the active limits list is scoped to the account being read and clears on completion", function()
	local _, engine, deps = scenario_engine()
	deps.codex[fixture.CODEX_HOME] = fake.HANG
	engine:refresh("usage", "codex")
	t.truthy(engine.refreshing)
	t.eq(engine.refreshing_limits, { codex = true })
	fake.release(deps, 1, fixture.codex_limits())
	t.falsy(engine.refreshing)
	t.eq(engine.refreshing_limits, nil)
	t.eq(engine.payload.accounts[5].limits.state, "ok")
end)

t.test("engine: a refresh of API costs alone does not mark any limits as being read", function()
	local sc, engine, deps = scenario_engine()
	sc.raw.intervals = { windows = 300, costs = 60, balance = 300 }
	fake.write_config(deps, sc.raw)
	engine:refresh("force")
	fake.set_now(deps, NOW + 60)
	fake.route(deps, fixture.ANTHROPIC_COST_URL, sc.keys.AI_LIMITS_ANTHROPIC_ADMIN_KEY, fake.HANG)
	engine:refresh("due")
	t.truthy(engine.refreshing)
	t.eq(engine.refreshing_limits, nil)
	fake.fire_timers(deps)
	t.falsy(engine.refreshing)
end)

t.test("engine: a result after the deadline is discarded and late callbacks change nothing", function()
	local _, engine, deps = scenario_engine()
	deps.codex[fixture.CODEX_HOME] = fake.HANG
	engine:refresh("force")
	t.truthy(engine.refreshing)
	t.eq(#deps.hung, 1)
	fake.advance(deps, engine_mod.REFRESH_BUDGET_MS + 1)
	fake.release(deps, 1, fixture.codex_limits())
	fake.fire_timers(deps)
	t.falsy(engine.refreshing)
	t.eq(engine.refreshing_limits, nil, "timed-out work must not keep the animation running")
	t.eq(engine.cache.sources["claude:limits"].state, "no-session")
	t.eq(engine.cache.sources["codex:limits"].state, "timeout")
	t.eq(engine.cache.sources["claude:credits"].state, "ok")
	t.truthy(deps.calls.spawn[1].stopped)
	local snapshot = encoded(engine.cache)
	fake.release(deps, 1, fixture.codex_limits())
	t.eq(encoded(engine.cache), snapshot)
	t.eq(fake.pending_timers(deps), 0)
end)

t.test("engine: jobs reached after the deadline are not started", function()
	local sc, engine, deps = scenario_engine()
	fake.route(deps, fixture.ANTHROPIC_COST_URL, sc.keys.AI_LIMITS_ANTHROPIC_ADMIN_KEY, function()
		fake.advance(deps, engine_mod.REFRESH_BUDGET_MS + 1)
		return { status = 200, body = fixture.text("anthropic_cost.json") }
	end)
	engine:refresh("force")
	t.falsy(engine.refreshing)
	for key, record in engine.cache.sources do
		t.eq(record.state, if key == "claude:limits" then "no-session" else "timeout", key)
	end
	t.eq(#deps.calls.spawn, 0)
	t.eq(#deps.calls.http, 1, "only the first HTTP request ran")
	t.eq(fake.count_runs(deps, "/usr/bin/security"), 1, "no later API key lookup started")
	t.eq(fake.pending_timers(deps), 0)
end)

t.test("engine: the deadline timer ends a refresh and a late callback starts no request (R8a)", function()
	local sc, engine, deps = scenario_engine()
	fake.on_run(deps, fake.secret_argv("AI_LIMITS_ANTHROPIC_ADMIN_KEY"), fake.HANG)
	engine:refresh("force")
	t.truthy(engine.refreshing)
	fake.advance(deps, engine_mod.REFRESH_BUDGET_MS)
	t.eq(fake.fire_timers(deps), 1)
	t.falsy(engine.refreshing)
	t.eq(engine.cache.sources["claude:credits"].state, "timeout")
	t.eq(engine.cache.sources["codex:credits"].state, "ok")
	local snapshot, stored, requests = encoded(engine.cache), sc.store.text, #deps.calls.http
	fake.release(deps, 1, { status = 0, stdout = "admin-ant-test\n" })
	t.eq(#deps.calls.http, requests, "no request after the refresh ended")
	t.eq(encoded(engine.cache), snapshot)
	t.eq(sc.store.text, stored)
end)

t.test("engine: a held callback delivered before the deadline completes the refresh (R8b)", function()
	local _, engine, deps = scenario_engine()
	deps.codex[fixture.CODEX_HOME] = fake.HANG
	engine:refresh("force")
	t.truthy(engine.refreshing)
	t.eq(fake.pending_timers(deps), 2)
	fake.advance(deps, 1000)
	fake.release(deps, 1, fixture.codex_limits())
	t.falsy(engine.refreshing)
	t.eq(engine.cache.sources["codex:limits"].state, "ok")
	t.eq(fake.pending_timers(deps), 0, "the deadline timer was cancelled")
	t.eq(engine.payload, fixture.json("payload_full.json"))
end)

t.test("engine: OpenRouter auto mode probes the Keychain at most once per floor", function()
	local deps, store = setup({ accounts = json.array({}) })
	fake.on_run(deps, fake.secret_argv("AI_LIMITS_OPENROUTER_KEY"), { status = 44 })
	local engine = Engine.new(deps, store)
	engine:refresh("force")
	t.eq(security_runs(deps), 1)
	t.eq(engine.payload.balances, {})
	t.eq(engine.payload.updated_at, nil, "an all-SKIP refresh has no successful reading")
	t.eq(engine.cache.sources, {})
	fake.set_now(deps, NOW + 10)
	engine:refresh("force")
	t.eq(security_runs(deps), 1, "within the 30 s floor")
	fake.set_now(deps, NOW + 299)
	engine:refresh("due")
	t.eq(security_runs(deps), 1, "within the balance interval")
	fake.set_now(deps, NOW + 300)
	engine:refresh("due")
	t.eq(security_runs(deps), 2)

	fake.on_run(deps, fake.secret_argv("AI_LIMITS_OPENROUTER_KEY"), { status = 0, stdout = "or-test-key\n" })
	fake.route(deps, fixture.OPENROUTER_URL, "Bearer or-test-key", { status = 200, body = fixture.text("openrouter_credits.json") })
	fake.set_now(deps, NOW + 330)
	engine:refresh("force")
	t.eq(engine.payload.balances[1].balance_usd, 9.6)
	t.eq(engine.payload.updated_at, iso(NOW + 330))
	t.truthy(engine.openrouter_available)

	fake.on_run(deps, fake.secret_argv("AI_LIMITS_OPENROUTER_KEY"), { status = 44 })
	fake.set_now(deps, NOW + 360)
	engine:refresh("force")
	t.eq(engine.payload.balances, {}, "a removed key hides the balance again")
	t.eq(engine.cache.sources.openrouter, nil)
	fake.check(deps)
end)

t.test("engine: a failing store keeps the cache in memory and reports storage-error", function()
	local secret_path = "/home/test/secret/kv.json: denied"
	local deps, store = setup({
		accounts = { { id = "main", vendor = "claude", credits = { cycle_day = 1 } } },
		openrouter = false,
	})
	store.load_cache = function()
		return nil, secret_path
	end
	store.save_cache = function()
		return secret_path
	end
	fake.on_run(deps, fake.secret_argv("AI_LIMITS_ANTHROPIC_ADMIN_KEY"), { status = 36 })
	local engine = Engine.new(deps, store)
	t.eq(engine.payload.config_issues, { { field = "kv.json", reason = "storage-error" } })
	engine:refresh("force")
	t.eq(engine.cache.sources["main:credits"].reason, "keychain-denied")
	fake.set_now(deps, NOW + 3600)
	engine:refresh("due")
	t.eq(security_runs(deps), 1, "no second Keychain prompt")
	t.eq(engine.payload.config_issues, { { field = "kv.json", reason = "storage-error" } })
	t.eq(engine.payload.accounts[1].credits.reason, "keychain-denied")
	t.falsy(string.find(encoded(engine.payload), "secret", 1, true))
	t.falsy(string.find(table.concat(deps.calls.warn, "\n"), "secret", 1, true))
end)

t.test("engine: a raising store is treated as a storage error", function()
	local deps, store = setup({ accounts = json.array({}), openrouter = false })
	store.load_cache = function()
		error("/home/test/kv.json exploded")
	end
	store.save_cache = function()
		error("/home/test/kv.json exploded")
	end
	local engine = Engine.new(deps, store)
	engine:refresh("force")
	t.eq(engine.payload.config_issues, { { field = "kv.json", reason = "storage-error" } })
	t.falsy(engine.refreshing)
end)

t.test("engine: unsaved state wins over an old stored snapshot until a save succeeds (R7)", function()
	local deps, store = setup({
		accounts = { { id = "main", vendor = "claude", credits = { cycle_day = 1 } } },
		openrouter = false,
	})
	local old = json.encode({
		schema = 1,
		updated_at = iso(NOW - 86400),
		sources = {
			["main:limits"] = { vendor = "claude", state = "ok", attempted_at = iso(NOW - 86400), fetched_at = iso(NOW - 86400) },
		},
	})
	store.text = old
	local failures = 2
	store.save_cache = function(c: any)
		if failures > 0 then
			failures -= 1
			return "write failed"
		end
		store.text = json.encode(c)
		return nil
	end
	fake.on_run(deps, fake.secret_argv("AI_LIMITS_ANTHROPIC_ADMIN_KEY"), { status = 36 })
	local engine = Engine.new(deps, store)
	engine:refresh("force")
	t.eq(engine.cache.sources["main:credits"].reason, "keychain-denied")
	t.eq(engine.payload.config_issues, { { field = "kv.json", reason = "storage-error" } })
	t.eq(store.text, old)

	fake.set_now(deps, NOW + 60)
	engine:refresh("due")
	t.eq(security_runs(deps), 1, "the in-memory denial is kept, so no new prompt")
	t.eq(engine.cache.sources["main:credits"].reason, "keychain-denied")
	t.eq(store.text, old, "second write failed")

	fake.set_now(deps, NOW + 120)
	engine:refresh("due")
	t.eq(security_runs(deps), 1)
	t.eq(store.saved().sources["main:credits"].reason, "keychain-denied")
	t.eq(engine.payload.config_issues, {})
end)

t.test("engine: a credits block added or removed makes the credits job due", function()
	local deps, store = setup({ accounts = { { id = "main", vendor = "claude" } }, openrouter = false }, {
		platform = "linux",
		files = { [CLAUDE_FILE] = fixture.claude_snapshot(NOW, 50) },
	})
	local engine = Engine.new(deps, store)
	engine:refresh("force")
	t.eq(engine.cache.sources["main:credits"].state, "not-configured")
	fake.write_config(deps, {
		accounts = { { id = "main", vendor = "claude", credits = { cycle_day = 1 } } },
		openrouter = false,
	})
	fake.set_now(deps, NOW + 60)
	engine:refresh("due")
	local record = engine.cache.sources["main:credits"]
	t.eq({ record.state, record.reason }, { "no-credentials", "admin-key-missing" })
	t.eq(engine.cache.sources["main:limits"].attempted_at, iso(NOW), "limits were not due")
	fake.write_config(deps, { accounts = { { id = "main", vendor = "claude" } }, openrouter = false })
	fake.set_now(deps, NOW + 120)
	engine:refresh("due")
	t.eq(engine.cache.sources["main:credits"].state, "not-configured")
	t.eq(#deps.calls.http, 0)
end)

t.test("engine: an unusable config.json fetches, prunes and saves nothing (R4)", function()
	local sc, engine, deps = scenario_engine()
	engine:refresh("force")
	local stored, requests, runs = sc.store.text, #deps.calls.http, #deps.calls.run
	local good = deps.files["/data/config.json"]
	for _, reason in { "invalid-json", "config-unreadable" } do
		deps.files["/data/config.json"] = "{broken"
		deps.unreadable["/data/config.json"] = reason == "config-unreadable"
		engine:refresh("due")
		engine:refresh("force")
		t.eq(sc.store.text, stored, "stored cache byte-identical")
		t.eq({ #deps.calls.http, #deps.calls.run }, { requests, runs })
		t.eq(engine.payload.accounts, {})
		t.eq(engine.payload.balances, {})
		t.eq(engine.payload.config_issues, { { field = "config.json", reason = reason } })
	end
	deps.unreadable["/data/config.json"] = nil
	deps.files["/data/config.json"] = good
	engine:refresh("due")
	t.eq(engine.payload, fixture.json("payload_full.json"))
end)

t.test("engine: a timed out or raising local source finishes with a fixed result and no reading", function()
	local deps, store = setup({
		accounts = { { id = "main", vendor = "codex", codex_home = fixture.CODEX_HOME } },
		openrouter = false,
	}, { codex = { [fixture.CODEX_HOME] = fake.HANG } })
	local engine = Engine.new(deps, store)
	engine:refresh("force")
	fake.fire_timers(deps)
	t.falsy(engine.refreshing)
	t.eq(engine.payload.accounts[1].limits.state, "timeout")
	t.eq(engine.payload.accounts[1].limits.attempted_at, iso(NOW))
	t.eq(engine.payload.accounts[1].limits.fetched_at, nil)

	deps.spawn = function()
		error("private failure")
	end
	fake.set_now(deps, NOW + 30)
	engine:refresh("force")
	t.falsy(engine.refreshing)
	local limits = engine.payload.accounts[1].limits
	t.eq(limits.state, "error")
	t.eq(limits.attempted_at, iso(NOW + 30))
	t.eq(limits.fetched_at, nil)
	t.falsy(string.find(encoded(engine.payload), "private failure", 1, true))
end)

t.test("engine: listener failures are isolated and logged without details", function()
	local _, engine, deps = scenario_engine()
	local calls = 0
	engine:on_change(function()
		error("listener exploded with tok-claude-main")
	end)
	engine:on_change(function()
		calls += 1
	end)
	engine:refresh("force")
	t.eq(calls, 2)
	t.eq(deps.calls.warn[1], "ai-limits: a status listener failed")
	t.falsy(string.find(table.concat(deps.calls.warn, "\n"), "tok", 1, true))
end)
