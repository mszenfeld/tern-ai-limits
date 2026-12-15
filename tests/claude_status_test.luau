local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local claude = require("../lib/sources/claude")
local types = require("../lib/types")

local HOME = "/home/test"
local DEFAULT_DIR = HOME .. "/.claude"
local WORK_DIR = HOME .. "/claude-work"
local FILE = DEFAULT_DIR .. "/ai-limits-status.json"
local WORK_FILE = WORK_DIR .. "/ai-limits-status.json"
local NOW = 1767225600 -- 2026-01-01T00:00:00Z
local OBSERVED = NOW - 60
local SESSION = { used_percentage = 0, resets_at = NOW + 3600 }
local WEEK = { used_percentage = 12.5, resets_at = NOW + 7 * 86400 }

local function read(deps: any, config_dir: string?, alive: (() -> boolean)?, plan: string?): types.SourceResult
	local spec: types.AccountSpec = {
		kind = "account",
		id = "claude",
		vendor = "claude",
		label = "Main",
		config_dir = config_dir,
		plan = plan,
	}
	local results: { types.SourceResult } = {}
	claude.fetch(deps, spec, 3500, function(outcome)
		table.insert(results, outcome)
	end, alive)
	t.eq(#results, 1)
	fake.check(deps)
	t.eq(deps.calls.warn, {})
	return results[1]
end

local function snapshot(deps: any, path: string, value: any)
	deps.files[path] = deps.encode_json(value, false)
end

local NOT_CONFIGURED = { state = "not-configured", reason = "claude-statusline-missing", data = {} }
local BAD_RESPONSE = { state = "error", reason = "bad-response", data = {} }

t.test("Claude status line: missing snapshot ignores legacy login files", function()
	local deps = fake.deps({
		home = HOME,
		platform = "macos",
		files = { [DEFAULT_DIR .. "/.credentials.json"] = "legacy login" },
	})
	t.eq(read(deps), NOT_CONFIGURED)
	t.eq(deps.calls.read, { FILE })
	t.eq(deps.calls.run, {}, "a missing snapshot does not start the CLI")
end)

t.test("Claude status line: explicit profile does not fall back to another profile", function()
	local deps = fake.deps({ home = HOME, now = NOW })
	snapshot(deps, FILE, { schema = 1, observed_at = OBSERVED, five_hour = SESSION })
	deps.files[WORK_DIR .. "/.credentials.json"] = "legacy login"
	local configured = HOME .. "//claude-work/./"
	t.eq(claude.directory(deps, nil), DEFAULT_DIR)
	t.eq(claude.directory(deps, configured), WORK_DIR)
	t.eq(read(deps, configured), NOT_CONFIGURED)

	snapshot(deps, WORK_FILE, { schema = 1, observed_at = OBSERVED, seven_day = WEEK })
	deps.claude_auth[WORK_DIR] = { stdout = '{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"team","email":"a@example.invalid"}' }
	t.eq(read(deps, configured), {
		state = "no-session",
		observed_at = OBSERVED,
		data = {
			plan = "Team",
			claude_login = deps.sha256_hex(deps.encode_json({ "claude-login", "a@example.invalid", "" }, false)),
			windows = { { kind = "week", used_pct = 12.5, reset_at = "2026-01-08T00:00:00Z" } },
		},
	})
	t.eq(deps.calls.read, { WORK_FILE, WORK_FILE })
	t.eq(deps.calls.run, {
		{ argv = { "claude", "auth", "status" }, timeout_ms = 2000, env = { CLAUDE_CONFIG_DIR = WORK_DIR } },
	})
end)

t.test("Claude status line: zero is a reading and polling preserves observation time", function()
	local deps = fake.deps({ home = HOME, now = NOW })
	deps.files[FILE] = fixture.text("claude-statusline-snapshot.json")
	local expected = {
		state = "ok",
		observed_at = OBSERVED,
		data = {
			windows = {
				{ kind = "session", used_pct = 0, reset_at = "2026-01-01T01:00:00Z" },
				{ kind = "week", used_pct = 12.5, reset_at = "2026-01-08T00:00:00Z" },
			},
		},
	}
	t.eq(read(deps), expected)
	local ok, raw = deps.decode_json(deps.files[FILE])
	t.truthy(ok)
	raw.plan, raw.extra_usage, raw.seven_day_opus = "legacy plan", { used = 3 }, WEEK
	snapshot(deps, FILE, raw)
	fake.set_now(deps, NOW + 120)
	t.eq(read(deps), expected)
end)

t.test("Claude status line: a valid snapshot with no windows is a successful reading", function()
	local deps = fake.deps({ home = HOME, now = NOW })
	snapshot(deps, FILE, { schema = 1, observed_at = OBSERVED })
	t.eq(read(deps), { state = "ok", observed_at = OBSERVED, data = { windows = {} } })
end)

t.test("Claude auth status: show the reported plan without guessing a Max multiplier", function()
	local deps = fake.deps({ home = HOME, now = NOW })
	snapshot(deps, FILE, { schema = 1, observed_at = OBSERVED, five_hour = SESSION })
	for _, case in {
		{ "pro", "Pro" },
		{ "max", "Max" },
		{ "ultra", "Ultra (20×)" },
		{ "enterprise", "Enterprise" },
	} do
		deps.claude_auth[DEFAULT_DIR] = { stdout = deps.encode_json({
			loggedIn = true, authMethod = "claude.ai", subscriptionType = case[1],
		}, false) }
		local outcome = read(deps)
		t.eq(outcome.data.plan, case[2], case[1])
		t.eq(outcome.observed_at, OBSERVED)
	end
end)

t.test("Claude auth status: unavailable login is not a reading or a confirmed logout", function()
	local deps = fake.deps({ home = HOME, now = NOW })
	snapshot(deps, FILE, { schema = 1, observed_at = OBSERVED, five_hour = SESSION })
	for _, reply in {
		{ status = 127 },
		{ stdout = "{" },
		{ stdout = string.rep(" ", 16385) },
	} do
		deps.claude_auth[DEFAULT_DIR] = reply
		local outcome = read(deps)
		t.eq({ outcome.state, outcome.reason, outcome.data }, { "error", "claude-auth-unavailable", {} })
		t.eq(outcome.observed_at, nil)
	end
	deps.claude_auth[DEFAULT_DIR] = { status = -1, timed_out = true }
	t.eq(read(deps).state, "timeout")

	deps.claude_auth[DEFAULT_DIR] = { stdout = '{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"unknown"}' }
	local outcome = read(deps)
	t.eq(outcome.state, "ok", "a missing plan label does not invalidate a verified login")
	t.eq(outcome.data.plan, nil)
end)

t.test("Claude auth status: logout and API-key login invalidate a snapshot even with a configured plan", function()
	local deps = fake.deps({ home = HOME, now = NOW })
	snapshot(deps, FILE, { schema = 1, observed_at = OBSERVED, five_hour = SESSION })
	for _, case in {
		{ { status = 1, stdout = '{"loggedIn":false,"authMethod":"none"}' }, "not-logged-in" },
		{ { stdout = '{"loggedIn":true,"authMethod":"api_key","subscriptionType":"max"}' }, "no-credentials" },
		{ { stdout = '{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"thirdParty"}' }, "no-credentials" },
	} do
		deps.claude_auth[DEFAULT_DIR] = case[1]
		local outcome = read(deps, nil, nil, "Max (5×)")
		t.eq({ outcome.state, outcome.reason }, { case[2], "claude-usage-login" })
		t.eq(outcome.data.windows, nil)
		t.eq(outcome.data.claude_login_changed, true)
	end
end)

t.test("Claude status line: unreadable, oversized and invalid JSON are bad responses", function()
	local deps = fake.deps({ home = HOME, now = NOW, unreadable = { FILE } })
	t.eq(read(deps), BAD_RESPONSE)
	deps.unreadable[FILE] = nil
	local payload = deps.encode_json({ schema = 1, observed_at = OBSERVED }, false)
	deps.files[FILE] = payload .. string.rep(" ", 8192)
	t.eq(read(deps), BAD_RESPONSE)
	deps.files[FILE] = "{invalid json"
	t.eq(read(deps), BAD_RESPONSE)
end)

t.test("Claude status line: invalid schema, timestamps or windows reject the whole snapshot", function()
	local deps = fake.deps({ home = HOME, now = NOW })
	for _, case in {
		{ "unknown schema", { schema = 2, observed_at = OBSERVED, five_hour = SESSION } },
		{ "missing timestamp", { schema = 1, five_hour = SESSION } },
		{ "string timestamp", { schema = 1, observed_at = tostring(OBSERVED), five_hour = SESSION } },
		{ "future timestamp", { schema = 1, observed_at = NOW + 1, five_hour = SESSION } },
		{ "fractional timestamp", { schema = 1, observed_at = OBSERVED + 0.5, five_hour = SESSION } },
		{ "wrong window shape", { schema = 1, observed_at = OBSERVED, five_hour = false, seven_day = WEEK } },
		{ "out of range usage", { schema = 1, observed_at = OBSERVED, five_hour = { used_percentage = 101, resets_at = NOW } } },
		{ "missing reset", { schema = 1, observed_at = OBSERVED, five_hour = { used_percentage = 0 } } },
		{ "unrepresentable reset", { schema = 1, observed_at = OBSERVED, five_hour = { used_percentage = 0, resets_at = 253402300800 } } },
	} do
		snapshot(deps, FILE, case[2])
		t.eq(read(deps), BAD_RESPONSE, case[1] :: string)
	end
end)

t.test("Claude status line: an inactive fetch does not read the file", function()
	local deps = fake.deps({ home = HOME })
	t.eq(read(deps, nil, function()
		return false
	end), { state = "timeout", data = {} })
	t.eq(deps.calls.read, {})
end)
