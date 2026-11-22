-- curl transport and the four sources (plan step 4, R1 argv, R2).

local serde = require("@lune/serde")
local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local http = require("../lib/http")
local util = require("../lib/util")
local claude = require("../lib/sources/claude")
local codex = require("../lib/sources/codex")
local costs = require("../lib/sources/costs")
local openrouter = require("../lib/sources/openrouter")

local HOME = "/home/test"
local NOW = fixture.NOW
local CLAUDE_FILE = HOME .. "/.claude/.credentials.json"
local CODEX_FILE = HOME .. "/.codex/auth.json"
local ANTHROPIC_BASE = fixture.ANTHROPIC_COST_URL .. "?starting_at=2026-10-10T00:00:00Z&limit=1000"
local OPENAI_BASE = "https://api.openai.com/v1/organization/costs?start_time=1791590400&bucket_width=1d&limit=31"

local CLAUDE_SPEC = { kind = "account", id = "claude", vendor = "claude", label = "Main" }
local CODEX_SPEC = { kind = "account", id = "codex", vendor = "codex", label = "Main" }

local function credits_spec(vendor: string, cycle_day: number?): any
	return {
		kind = "account",
		id = vendor,
		vendor = vendor,
		label = "Main",
		credits = {
			grant_usd = 200,
			cycle_day = cycle_day or 10,
			key_name = if vendor == "claude" then "AI_LIMITS_ANTHROPIC_ADMIN_KEY" else "AI_LIMITS_OPENAI_ADMIN_KEY",
		},
	}
end

local function claude_deps(token: string?): any
	return fake.deps({
		now = NOW,
		files = {
			[CLAUDE_FILE] = serde.encode("json", {
				claudeAiOauth = {
					accessToken = token or "tok-claude-main",
					expiresAt = (NOW + 3600) * 1000,
					subscriptionType = "max",
					rateLimitTier = "default_claude_max_20x",
				},
			}),
		},
	})
end

local CODEX_TOKEN = "jwt-codex-main"

local function codex_deps(account_id: string?): any
	return fake.deps({
		now = NOW,
		files = {
			[CODEX_FILE] = serde.encode("json", { tokens = { access_token = CODEX_TOKEN, account_id = account_id or "acct-test" } }),
		},
		claims = {
			[CODEX_TOKEN] = {
				exp = NOW + 3600,
				["https://api.openai.com/auth"] = { chatgpt_plan_type = "plus", chatgpt_data_residency = "eu" },
			},
		},
	})
end

local function keyed_deps(keys: { [string]: string }?, now: number?): any
	local deps = fake.deps({ now = now or NOW, platform = "macos" })
	local values = keys
		or { AI_LIMITS_ANTHROPIC_ADMIN_KEY = "admin-ant-test", AI_LIMITS_OPENAI_ADMIN_KEY = "admin-oai-test" }
	for _, name in { "AI_LIMITS_ANTHROPIC_ADMIN_KEY", "AI_LIMITS_OPENAI_ADMIN_KEY", "AI_LIMITS_OPENROUTER_KEY" } do
		local value = values[name]
		fake.on_run(deps, fake.secret_argv(name), if value then { status = 0, stdout = value .. "\n" } else { status = 44 })
	end
	return deps
end

local function capture(start: ((any) -> ()) -> ()): any
	local out = nil
	start(function(r)
		out = r
	end)
	return out
end

local function fetch_claude(deps: any): any
	return capture(function(done)
		claude.fetch(deps, CLAUDE_SPEC :: any, 3500, done)
	end)
end

local function fetch_codex(deps: any): any
	return capture(function(done)
		codex.fetch(deps, CODEX_SPEC :: any, 4000, done)
	end)
end

local function fetch_credits(deps: any, spec: any, now: number?): any
	return capture(function(done)
		costs.fetch(deps, spec, 2000, now or NOW, done)
	end)
end

local function fetch_openrouter(deps: any, auto: boolean?, keychain: any?): any
	return capture(function(done)
		openrouter.fetch(deps, 2000, auto == true, keychain, done)
	end)
end

local function get_json(deps: any, url: string): (any, any)
	local value, failure = nil, nil
	http.get_json(deps, url, { { name = "Authorization", value = "Bearer t" } }, 1000, function(v, f)
		value, failure = v, f
	end)
	return value, failure
end

local function json_route(deps: any, url: string, auth: string?, value: any, status: number?)
	fake.route(deps, url, auth, fake.json_body(value, status))
end

local function has(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

-- transport

t.test("http: curl config for an Anthropic cost request", function()
	local text = http.curl_config(ANTHROPIC_BASE, {
		{ name = "x-api-key", value = "admin-ant-test" },
		{ name = "User-Agent", value = "ignored/1" },
	}, 2500) :: string
	for _, line in {
		'url = "' .. ANTHROPIC_BASE .. '"',
		'proto = "=https"',
		"silent",
		"show-error",
		'max-time = "2.500"',
		'max-filesize = "1048576"',
		'user-agent = "tern-ai-limits/0.1.0"',
		'header = "x-api-key: admin-ant-test"',
		'write-out = "\\n%{http_code}"',
	} do
		t.truthy(has(text, line .. "\n"), line)
	end
	t.falsy(has(text, "location"), "never follows redirects")
	t.falsy(has(text, "ignored/1"), "User-Agent header replaced")
	local escaped = http.curl_config("https://x.test/", { { name = "x-api-key", value = 'k"e\\y' } }, 1000) :: string
	t.truthy(has(escaped, 'header = "x-api-key: k\\"e\\\\y"'), escaped)
end)

t.test("http: requests run exactly /usr/bin/curl -q --config - with the URL on stdin", function()
	local deps = keyed_deps()
	json_route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", { data = {} })
	local result = fetch_credits(deps, credits_spec("claude"))
	t.eq(result.state, "ok")
	local call = deps.calls.run[2]
	t.eq(call.argv, { "/usr/bin/curl", "-q", "--config", "-" })
	t.eq(call.timeout_ms, 4000)
	t.truthy(has(call.stdin, ANTHROPIC_BASE))
	for _, recorded in deps.calls.run do
		for _, arg in recorded.argv do
			t.falsy(has(arg, "admin-ant-test"), "secret in argv")
		end
	end
end)

t.test("http: redirects are never followed (Authorization and x-api-key)", function()
	local deps = claude_deps()
	fake.route(deps, claude.URL, "Bearer tok-claude-main", { status = 302, body = "" })
	t.eq(fetch_claude(deps), { state = "error", reason = "http", http_status = 302, data = {} })
	t.eq(#deps.calls.http, 1)

	local keyed = keyed_deps()
	fake.route(keyed, fixture.ANTHROPIC_COST_URL, "admin-ant-test", { status = 302, body = "" })
	local result = fetch_credits(keyed, credits_spec("claude"))
	t.eq({ result.state, result.reason, result.http_status }, { "error", "http", 302 })
	t.eq(result.data.key_name, "AI_LIMITS_ANTHROPIC_ADMIN_KEY")
	t.eq(#keyed.calls.http, 1)

	local direct = fake.deps()
	fake.route(direct, "https://api.example/usage", "Bearer t", { status = 301, body = "moved" })
	local value, failure = get_json(direct, "https://api.example/usage")
	t.eq(value, nil)
	t.eq(failure, { state = "error", status = 301, reason = "http" })
end)

t.test("http: curl exits, status codes and bodies map to failures", function()
	local cases = {
		{ { curl_exit = 63 }, { state = "error", reason = "bad-response" } },
		{ { curl_exit = 28 }, { state = "timeout" } },
		{ { timed_out = true }, { state = "timeout" } },
		{ { curl_exit = 7 }, { state = "error", reason = "network" } },
		{ { curl_exit = -2 }, { state = "error", reason = "network" } },
		{ { status = 0, body = "" }, { state = "error", reason = "network" } },
		{ { status = 429, body = "slow down" }, { state = "error", status = 429, reason = "rate-limited" } },
		{ { status = 503, body = "secret body" }, { state = "error", status = 503, reason = "http" } },
		{ { status = 200, body = "not json" }, { state = "error", reason = "bad-response" } },
		{ { status = 204, body = "" }, { state = "error", reason = "bad-response" } },
	}
	for index, case in cases do
		local deps = fake.deps()
		fake.route(deps, "https://api.example/", "Bearer t", case[1])
		local value, failure = get_json(deps, "https://api.example/usage")
		t.eq(value, nil, "case " .. index)
		t.eq(failure, case[2], "case " .. index)
	end
	local deps = fake.deps()
	fake.route(deps, "https://api.example/", "Bearer t", { status = 200, body = '{"ok": true}' })
	local value, failure = get_json(deps, "https://api.example/usage")
	t.eq({ value, failure }, { { ok = true } })
end)

t.test("http: control bytes in a URL or header start no process (R2)", function()
	t.eq({ http.curl_config("https://x.test/\n", {}, 1000) }, { nil, "invalid-header" })
	for _, header in {
		{ name = "Bad Name", value = "v" },
		{ name = "a:b", value = "v" },
		{ name = "", value = "v" },
		{ name = "x", value = "a\tb" },
		{ name = "x", value = "a\127b" },
	} do
		t.eq({ http.curl_config("https://x.test/", { header }, 1000) }, { nil, "invalid-header" }, header.name)
	end

	local deps = claude_deps("a\nb")
	t.eq(fetch_claude(deps), { state = "error", reason = "invalid-header", data = {} })
	t.eq(fake.count_runs(deps, "/usr/bin/curl"), 0)

	local codex_bad = codex_deps("acct\r1")
	t.eq(fetch_codex(codex_bad), { state = "error", reason = "invalid-header", data = {} })
	t.eq(fake.count_runs(codex_bad, "/usr/bin/curl"), 0)
	t.eq(#codex_bad.calls.warn, 0, "nothing logged")
end)

-- Claude (port of tests/test_claude.py)

t.test("claude: Max without a session keeps scoped 1% and the extra currency", function()
	local deps = claude_deps()
	fake.route(deps, claude.URL, "Bearer tok-claude-main", { status = 200, body = fixture.text("claude_usage_max.json") })
	local result = fetch_claude(deps)
	t.eq(result.state, "no-session")
	t.eq(result.data, {
		plan = "Max 20x",
		store = "file",
		windows = {
			{ kind = "week", used_pct = 89.0, reset_at = "2026-11-04T17:59:00Z" },
			{ kind = "week", model = "Fable", used_pct = 1.0, reset_at = "2026-11-04T17:59:00Z" },
		},
		extra_usage = { used = 0.0, limit = 10.0, currency = "EUR" },
		ignored_fields = { "seven_day_cobalt" },
	})
	t.eq(#deps.calls.http, 1)
	t.eq(deps.calls.http[1].url, claude.URL)
	t.eq(deps.calls.http[1].headers, {
		Authorization = "Bearer tok-claude-main",
		Accept = "application/json",
		["anthropic-beta"] = "oauth-2025-04-20",
	})
	t.eq(deps.calls.http[1].timeout_ms, 3500 + 2000)
	t.truthy(has(deps.calls.http[1].config, 'max-time = "3.500"'))
end)

t.test("claude: session and enterprise responses", function()
	for _, case in { { "claude_usage_session.json", "ok", 2, {} }, { "claude_usage_enterprise.json", "ok", 0, { "spend_limit" } } } do
		local deps = claude_deps()
		fake.route(deps, claude.URL, "Bearer tok-claude-main", { status = 200, body = fixture.text(case[1]) })
		local result = fetch_claude(deps)
		t.eq({ result.state, #result.data.windows }, { case[2], case[3] }, case[1])
		t.eq(result.data.ignored_fields, case[4], case[1])
	end
end)

t.test("claude: HTTP failures, logins and response shapes", function()
	local cases = {
		{ { status = 401, body = "" }, { "token-expired", nil, 401 } },
		{ { status = 403, body = "" }, { "token-expired", nil, 403 } },
		{ { status = 429, body = "" }, { "error", "rate-limited", 429 } },
		{ { curl_exit = 28 }, { "timeout", nil, nil } },
		{ { curl_exit = 7 }, { "error", "network", nil } },
		{ { status = 200, body = "[1]" }, { "error", "bad-response", nil } },
		{ { status = 200, body = "null" }, { "error", "bad-response", nil } },
	}
	for index, case in cases do
		local deps = claude_deps()
		fake.route(deps, claude.URL, "Bearer tok-claude-main", case[1])
		local result = fetch_claude(deps)
		t.eq({ result.state, result.reason, result.http_status }, case[2], "case " .. index)
		t.eq(result.data, {}, "case " .. index)
	end
	local expired = claude_deps()
	expired.files[CLAUDE_FILE] = serde.encode("json", { claudeAiOauth = { accessToken = "x", expiresAt = (NOW - 1) * 1000 } })
	t.eq(fetch_claude(expired).state, "token-expired")
	expired.files[CLAUDE_FILE] = nil
	t.eq(fetch_claude(expired).state, "not-logged-in")
	t.eq(#expired.calls.http, 0)
end)

t.test("claude: fixed order, case-insensitive dedup and scope fallbacks", function()
	local parsed = claude.parse_usage(serde.decode(
		"json",
		[[{
			"five_hour": {"utilization": 12.34},
			"seven_day": {"utilization": 45},
			"seven_day_opus": {"utilization": 56},
			"seven_day_sonnet": {"utilization": 67},
			"limits": [
				{"kind": "session", "percent": 99},
				{"kind": "weekly_all", "percent": 99},
				{"kind": "weekly_scoped", "percent": 99, "scope": {"model": {"display_name": "opus"}}},
				{"kind": "weekly_scoped", "percent": 2, "scope": {"model": {"id": "model-id"}}},
				{"kind": "weekly_scoped", "percent": 3, "scope": {"surface": "surface"}},
				{"kind": "weekly_scoped", "percent": 4},
				{"kind": "unknown", "percent": 5},
				null
			]
		}]]
	))
	t.truthy(parsed.has_session)
	local summary = {}
	for _, window in parsed.windows do
		table.insert(summary, { window.kind, window.model or "-", window.used_pct })
	end
	t.eq(summary, {
		{ "session", "-", 12.3 },
		{ "week", "-", 45.0 },
		{ "week", "Opus", 56.0 },
		{ "week", "Sonnet", 67.0 },
		{ "week", "model-id", 2.0 },
		{ "week", "surface", 3.0 },
	})
	t.truthy(claude.parse_usage({ limits = { { kind = "session", percent = 0 }, { kind = "weekly_all", percent = 10 } } }).has_session)
end)

t.test("claude: percent validation, clamping and extra usage", function()
	for _, case in { { -5, 0.0 }, { 101, 100.0 }, { 1.0, 1.0 }, { true, nil }, { "22", nil }, { 0 / 0, nil }, { math.huge, nil } } do
		local parsed = claude.parse_usage({ five_hour = { utilization = case[1] } })
		t.eq(parsed.windows[1] and parsed.windows[1].used_pct, case[2], tostring(case[1]))
	end
	local parsed = claude.parse_usage({
		extra_usage = { is_enabled = true, used_credits = 1.236, monthly_limit = 10 },
		z = { 1 },
		a = { anything = 1 },
		empty = {},
		text = "ignored",
	})
	t.eq(parsed.extra_usage, { used = 1.24, limit = 10.0, currency = "USD" })
	t.eq(parsed.ignored_fields, { "a", "z" })
	for _, extra in {
		{ is_enabled = false, used_credits = 1, monthly_limit = 10 },
		{ is_enabled = true, used_credits = true, monthly_limit = 10 },
		{ is_enabled = true, used_credits = 1, monthly_limit = "10" },
	} do
		t.eq(claude.parse_usage({ extra_usage = extra }).extra_usage, nil)
	end
	for _, case in { { 5, "USD" }, { {}, "USD" }, { "", "USD" }, { " \t", "USD" }, { "EUR", "EUR" }, { "credits", "credits" } } do
		local usage = claude.parse_usage({
			extra_usage = { is_enabled = true, used_credits = 1.5, monthly_limit = 10, currency = case[1] },
		})
		t.eq(usage.extra_usage, { used = 1.5, limit = 10.0, currency = case[2] })
	end
end)

-- Codex (port of tests/test_codex.py)

t.test("codex: weekly primary uses duration, the response plan and routing headers", function()
	local deps = codex_deps()
	fake.route(deps, codex.URL, "Bearer " .. CODEX_TOKEN, { status = 200, body = fixture.text("codex_usage_weekly.json") })
	local result = fetch_codex(deps)
	t.eq(result.state, "ok")
	t.eq(result.data, {
		plan = "Pro",
		store = "file",
		banked_resets = 2,
		windows = { { kind = "week", used_pct = 22.0, reset_at = "2026-11-08T11:50:00Z" } },
		ignored_fields = {},
	})
	t.eq(deps.calls.http[1].headers, {
		Authorization = "Bearer " .. CODEX_TOKEN,
		Accept = "application/json",
		["ChatGPT-Account-ID"] = "acct-test",
		["x-openai-internal-codex-residency"] = "eu",
	})
end)

t.test("codex: positional windows, relative resets and arbitrary durations", function()
	local positional = codex.parse_usage({
		rate_limit = {
			primary_window = { used_percent = 1, reset_after_seconds = 60 },
			secondary_window = { used_percent = 20 },
		},
	}, NOW)
	t.eq(positional.windows, {
		{ kind = "session", used_pct = 1.0, reset_at = "2026-11-02T13:50:00Z" },
		{ kind = "week", used_pct = 20.0 },
	})
	local parsed = codex.parse_usage(serde.decode(
		"json",
		[[{
			"additional_rate_limits": [
				{"limit_name": "Fable", "rate_limit": {
					"primary_window": {"used_percent": 12.34, "limit_window_seconds": 18000, "reset_at": 0},
					"secondary_window": {"used_percent": 200, "limit_window_seconds": 7200}
				}},
				null
			],
			"credits": {"has_credits": true, "balance": "12.345", "unlimited": false},
			"rate_limit_reset_credits": {"available_count": "3"}
		}]]
	), NOW)
	t.eq(parsed.windows, {
		{ kind = "session", model = "Fable", used_pct = 12.3, reset_at = "1970-01-01T00:00:00Z" },
		{ kind = "window", model = "Fable", seconds = 7200, used_pct = 100.0 },
	})
	t.eq(parsed.banked_resets, 3)
	t.eq(parsed.codex_credits, { balance = 12.35, unlimited = false })
	t.eq(codex.parse_usage({ rate_limit_reset_credits = { available_count = -2.7 } }, NOW).banked_resets, -2)
	t.eq(codex.parse_usage({ rate_limit = { primary_window = { used_percent = 5, reset_at = 1e20 } } }, NOW).windows[1].reset_at, nil)
end)

t.test("codex: bad optional values do not crash", function()
	for _, value in { true, "12", 0 / 0, math.huge } do
		local parsed = codex.parse_usage({
			rate_limit = { primary_window = { used_percent = value } },
			rate_limit_reset_credits = { available_count = "bad" },
			credits = { has_credits = true, balance = "inf" },
		}, NOW)
		t.eq(parsed.windows, {})
		t.eq(parsed.banked_resets, nil)
		t.eq(parsed.codex_credits, { unlimited = false })
	end
	t.eq(codex.parse_usage({}, NOW).windows, {})
end)

t.test("codex: plan fallback, failures and expired logins", function()
	local deps = codex_deps()
	json_route(deps, codex.URL, "Bearer " .. CODEX_TOKEN, { other = 1 })
	t.eq(fetch_codex(deps).data.plan, "Plus")
	for _, case in {
		{ { status = 401, body = "" }, { "token-expired", nil, 401 } },
		{ { status = 403, body = "" }, { "token-expired", nil, 403 } },
		{ { status = 429, body = "" }, { "error", "rate-limited", 429 } },
		{ { curl_exit = 28 }, { "timeout", nil, nil } },
		{ { status = 200, body = "null" }, { "error", "bad-response", nil } },
	} do
		fake.route(deps, codex.URL, "Bearer " .. CODEX_TOKEN, case[1])
		local result = fetch_codex(deps)
		t.eq({ result.state, result.reason, result.http_status }, case[2])
	end
	local expired = codex_deps()
	expired.claims[CODEX_TOKEN] = { exp = NOW - 1 }
	t.eq(fetch_codex(expired).state, "token-expired")
	t.eq(#expired.calls.http, 0)
end)

-- Costs (port of tests/test_costs.py)

t.test("costs: Anthropic cents and the remaining grant", function()
	local page = fixture.json("anthropic_cost.json")
	t.eq({ costs.parse_anthropic({ page }) }, { 58.0, "2026-11-02T10:00:00Z" })
	local deps = keyed_deps()
	json_route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", page)
	local result = fetch_credits(deps, credits_spec("claude"))
	t.eq(result, {
		state = "ok",
		data = {
			provider = "anthropic",
			key_name = "AI_LIMITS_ANTHROPIC_ADMIN_KEY",
			grant_usd = 200.0,
			spent_usd = 58.0,
			remaining_usd = 142.0,
			over_grant = false,
			cycle_start = "2026-10-10T00:00:00Z",
			cycle_end = "2026-11-10T00:00:00Z",
			data_as_of = "2026-11-02T10:00:00Z",
		},
	})
	t.eq(deps.calls.http[1].url, ANTHROPIC_BASE)
	t.eq(deps.calls.http[1].headers, {
		["x-api-key"] = "admin-ant-test",
		["anthropic-version"] = "2023-06-01",
		["anthropic-beta"] = "analytics-usage-cost-2026-08-24",
	})
end)

t.test("costs: OpenAI sums two pages and marks overspending", function()
	local first, second = fixture.json("openai_costs_page1.json"), fixture.json("openai_costs_page2.json")
	t.eq(costs.parse_openai({ first, second }), 237.0)
	local deps = keyed_deps()
	json_route(deps, OPENAI_BASE, "Bearer admin-oai-test", first)
	json_route(deps, OPENAI_BASE .. "&page=page_2", "Bearer admin-oai-test", second)
	local result = fetch_credits(deps, credits_spec("codex"))
	t.eq({ result.state, result.data.spent_usd, result.data.remaining_usd, result.data.over_grant }, { "ok", 237.0, 0.0, true })
	t.eq(result.data.provider, "openai")
	t.eq(result.data.data_as_of, nil)
	t.eq(#deps.calls.http, 2)
	t.eq(deps.calls.http[2].url, OPENAI_BASE .. "&page=page_2")
	t.eq(deps.calls.http[1].headers, { Authorization = "Bearer admin-oai-test" })
end)

t.test("costs: half-cent sums round half-even once", function()
	local page = serde.decode(
		"json",
		[[{"data": [{"results": [{"amount": {"value": "1.005", "currency": "usd"}}, {"amount": {"value": 1.0, "currency": "USD"}}]}]}]]
	)
	t.eq(costs.parse_openai({ page }), 2.0)
	t.eq(costs.parse_openai({ { data = { { results = { { amount = { value = 0.004, currency = "USD" } }, { amount = { value = 20, currency = "eur" } }, { amount = { value = 0.004, currency = "usd" } } } } } } }), 0.01)
	local anthropic = {
		{ data_refreshed_at = "2026-11-02T12:00:00Z", data = { { cost = { amount = "0.4", currency = "USD" } }, { cost = { amount = "200", currency = "EUR" } } } },
		{ data = { { cost = { amount = "0.4", currency = "USD" } } } },
	}
	t.eq({ costs.parse_anthropic(anthropic) }, { 0.01, "2026-11-02T12:00:00Z" })
	t.eq({ costs.parse_anthropic({}) }, { 0.0, nil })
	t.eq(costs.parse_openai({}), 0.0)
end)

t.test("costs: missing keys, unconfigured credits and Keychain failures", function()
	local deps = keyed_deps({})
	local missing = fetch_credits(deps, credits_spec("claude"))
	t.eq({ missing.state, missing.reason }, { "no-credentials", "admin-key-missing" })
	t.eq(missing.data, {
		provider = "anthropic",
		key_name = "AI_LIMITS_ANTHROPIC_ADMIN_KEY",
		grant_usd = 200.0,
		cycle_start = "2026-10-10T00:00:00Z",
		cycle_end = "2026-11-10T00:00:00Z",
	})
	t.eq(#deps.calls.http, 0)

	local unconfigured = fake.deps({ platform = "macos" })
	t.eq(fetch_credits(unconfigured, CLAUDE_SPEC), { state = "not-configured", data = { provider = "anthropic" } })
	t.eq(#unconfigured.calls.run, 0, "no secret lookup")

	local denied = fake.deps({ platform = "macos" })
	fake.on_run(denied, fake.secret_argv("AI_LIMITS_OPENAI_ADMIN_KEY"), { status = 36 })
	local result = fetch_credits(denied, credits_spec("codex"))
	t.eq({ result.state, result.reason, result.data.provider }, { "no-credentials", "keychain-denied", "openai" })
end)

t.test("costs: HTTP failures map to key-rejected and keep metadata", function()
	for _, case in {
		{ { status = 401, body = "" }, { "error", "key-rejected", 401 } },
		{ { status = 403, body = "" }, { "error", "key-rejected", 403 } },
		{ { status = 429, body = "" }, { "error", "rate-limited", 429 } },
		{ { curl_exit = 28 }, { "timeout", nil, nil } },
	} do
		local deps = keyed_deps()
		fake.route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", case[1])
		local result = fetch_credits(deps, credits_spec("claude"))
		t.eq({ result.state, result.reason, result.http_status }, case[2])
		t.eq(result.data.cycle_start, "2026-10-10T00:00:00Z")
	end
end)

t.test("costs: day 31 uses the clamped cycle start", function()
	local now = util.parse_iso("2027-02-15T12:00:00Z") :: number
	local deps = keyed_deps(nil, now)
	json_route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", fixture.json("anthropic_cost.json"))
	local result = fetch_credits(deps, credits_spec("claude", 31), now)
	t.eq(result.data.cycle_start, "2027-01-31T00:00:00Z")
	t.truthy(has(deps.calls.http[1].url, "starting_at=2027-01-31T00:00:00Z"))
end)

t.test("costs: pagination encodes cursors and stops at 20 pages or without a cursor", function()
	local deps = keyed_deps()
	json_route(deps, ANTHROPIC_BASE, "admin-ant-test", {
		data = { { cost = { amount = "100", currency = "USD" } } },
		has_more = true,
		next_page = "p +&",
	})
	json_route(deps, ANTHROPIC_BASE .. "&page=p%20%2B%26", "admin-ant-test", {
		data = { { cost = { amount = "200", currency = "USD" } } },
		has_more = false,
	})
	local result = fetch_credits(deps, credits_spec("claude"))
	t.eq({ result.state, result.data.spent_usd }, { "ok", 3.0 })
	t.eq(#deps.calls.http, 2)

	for _, case in { { { data = {}, has_more = true, next_page = "again" }, 20 }, { { data = {}, has_more = true }, 1 }, { { data = {}, has_more = false, next_page = "x" }, 1 } } do
		local paged = keyed_deps()
		json_route(paged, fixture.ANTHROPIC_COST_URL, "admin-ant-test", case[1])
		t.eq(fetch_credits(paged, credits_spec("claude")).state, "ok")
		t.eq(#paged.calls.http, case[2])
	end
end)

t.test("costs: invalid responses are bad-response", function()
	for _, body in { "[1]", '{"data": "bad"}', '{"data": [{"cost": {"currency": "USD", "amount": "bad"}}]}', '{"data": [1]}', "null" } do
		local deps = keyed_deps()
		fake.route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", { status = 200, body = body })
		local result = fetch_credits(deps, credits_spec("claude"))
		t.eq({ result.state, result.reason }, { "error", "bad-response" }, body)
		t.eq(result.data.key_name, "AI_LIMITS_ANTHROPIC_ADMIN_KEY", body)
	end
end)

-- OpenRouter (port of tests/test_openrouter.py)

t.test("openrouter: balance, headers and failures", function()
	local deps = keyed_deps({ AI_LIMITS_OPENROUTER_KEY = "router-test" })
	fake.route(deps, openrouter.URL, "Bearer router-test", { status = 200, body = fixture.text("openrouter_credits.json") })
	t.eq(fetch_openrouter(deps), { state = "ok", data = { key_name = "AI_LIMITS_OPENROUTER_KEY", balance_usd = 9.6 } })
	t.eq(deps.calls.http[1].headers, { Authorization = "Bearer router-test" })
	for _, case in {
		{ { status = 401, body = "" }, { "error", "key-rejected", 401 } },
		{ { status = 403, body = "" }, { "error", "key-rejected", 403 } },
		{ { status = 429, body = "" }, { "error", "rate-limited", 429 } },
		{ { curl_exit = 7 }, { "error", "network", nil } },
		{ { curl_exit = 28 }, { "timeout", nil, nil } },
	} do
		fake.route(deps, openrouter.URL, "Bearer router-test", case[1])
		local result = fetch_openrouter(deps)
		t.eq({ result.state, result.reason, result.http_status }, case[2])
		t.eq(result.data, { key_name = "AI_LIMITS_OPENROUTER_KEY" })
	end
	json_route(deps, openrouter.URL, "Bearer router-test", { data = { total_credits = 1, total_usage = 2 } })
	t.eq(fetch_openrouter(deps).data.balance_usd, -1.0)
end)

t.test("openrouter: a missing key fails, or skips in auto mode, without HTTP", function()
	local deps = keyed_deps({})
	t.eq(fetch_openrouter(deps), { state = "no-credentials", reason = "openrouter-key-missing", data = {} })
	t.eq(fetch_openrouter(deps, true).state, "skip")
	t.eq(fetch_openrouter(deps, true), openrouter.SKIP)
	t.eq(#deps.calls.http, 0)
	local denied = fake.deps({ platform = "macos" })
	fake.on_run(denied, fake.secret_argv("AI_LIMITS_OPENROUTER_KEY"), { status = 1 })
	t.eq(fetch_openrouter(denied, true), { state = "no-credentials", reason = "keychain-denied", data = {} })
end)

t.test("openrouter: malformed balances are bad-response", function()
	for _, body in { "[1]", "{}", '{"data": null}', '{"data": {"total_credits": true, "total_usage": 1}}', '{"data": {"total_credits": "bad", "total_usage": 1}}' } do
		local deps = keyed_deps({ AI_LIMITS_OPENROUTER_KEY = "router-test" })
		fake.route(deps, openrouter.URL, "Bearer router-test", { status = 200, body = body })
		local result = fetch_openrouter(deps)
		t.eq({ result.state, result.reason }, { "error", "bad-response" }, body)
	end
end)
