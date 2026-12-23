-- curl transport, API costs, and the OpenRouter balance.

local serde = require("@lune/serde")
local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local http = require("../lib/http")
local util = require("../lib/util")
local costs = require("../lib/sources/costs")
local openrouter = require("../lib/sources/openrouter")

local NOW = fixture.NOW
local ANTHROPIC_BASE = fixture.ANTHROPIC_COST_URL .. "?starting_at=2026-10-03T00:00:00Z&ending_at=2026-11-03T00:00:00Z&time_bucket_width=1d&limit=1000"
local OPENAI_BASE = "https://api.openai.com/v1/organization/costs?start_time=1790985600&bucket_width=1d&limit=31"

-- The 31 UTC days up to NOW's, Oct 3 – Nov 2.
local FROM = util.parse_iso("2026-10-03T00:00:00Z") :: number
local CYCLE_START = util.parse_iso("2026-10-10T00:00:00Z") :: number

-- Expected 31-day USD series: `amounts` by day index, 0 for the others.
local function days(amounts: { [number]: number }): { number }
	local out = table.create(31, 0)
	for index, amount in amounts do
		out[index] = amount
	end
	return out
end

local function credits_spec(vendor: string, cycle_day: number?): any
	return {
		kind = "account",
		id = vendor,
		vendor = vendor,
		label = "Main",
		credits = {
			cycle_day = cycle_day or 10,
			key_name = if vendor == "claude" then "AI_LIMITS_ANTHROPIC_ADMIN_KEY" else "AI_LIMITS_OPENAI_ADMIN_KEY",
		},
	}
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
		'user-agent = "tern-ai-limits/' .. require("../lib/version") .. '"',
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

	local deps = keyed_deps({ AI_LIMITS_ANTHROPIC_ADMIN_KEY = "a\nb" })
	local result = fetch_credits(deps, credits_spec("claude"))
	t.eq(result.reason, "invalid-header")
	t.eq(fake.count_runs(deps, "/usr/bin/curl"), 0)
	t.eq(#deps.calls.warn, 0, "nothing logged")
end)

-- Costs (port of tests/test_costs.py)

t.test("costs: Anthropic reports the cycle's spend, its days and the provider data time", function()
	local page = fixture.json("anthropic_cost.json")
	-- Oct 5 is before the cycle: it has its day, but no part in the total.
	local daily = days({ [3] = 12, [18] = 30, [30] = 18, [31] = 10 })
	t.eq({ costs.parse_anthropic({ page }, FROM, CYCLE_START) }, { 58.0, daily, "2026-11-02T10:00:00Z" })
	local deps = keyed_deps()
	json_route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", page)
	local result = fetch_credits(deps, credits_spec("claude"))
	t.eq(result, {
		state = "ok",
		data = {
			provider = "anthropic",
			key_name = "AI_LIMITS_ANTHROPIC_ADMIN_KEY",
			spent_usd = 58.0,
			cycle_start = "2026-10-10T00:00:00Z",
			cycle_end = "2026-11-10T00:00:00Z",
			data_as_of = "2026-11-02T10:00:00Z",
			daily_from = "2026-10-03T00:00:00Z",
			daily_usd = daily,
		},
	})
	t.eq(deps.calls.http[1].url, ANTHROPIC_BASE)
	t.eq(deps.calls.http[1].headers, {
		["x-api-key"] = "admin-ant-test",
		["anthropic-version"] = "2023-06-01",
		["anthropic-beta"] = "analytics-usage-cost-2026-08-24",
	})
end)

t.test("costs: OpenAI reports the full organization spend across two pages", function()
	local first, second = fixture.json("openai_costs_page1.json"), fixture.json("openai_costs_page2.json")
	local cycle_start = util.parse_iso("2026-10-28T00:00:00Z") :: number
	local daily = days({ [25] = 12.5, [26] = 150, [27] = 50, [28] = 37 })
	t.eq({ costs.parse_openai({ first, second }, FROM, cycle_start) }, { 237.0, daily })
	local deps = keyed_deps()
	json_route(deps, OPENAI_BASE, "Bearer admin-oai-test", first)
	json_route(deps, OPENAI_BASE .. "&page=page_2", "Bearer admin-oai-test", second)
	local result = fetch_credits(deps, credits_spec("codex", 28))
	t.eq({ result.state, result.data.spent_usd }, { "ok", 237.0 })
	t.eq({ result.data.daily_from, result.data.daily_usd }, { "2026-10-03T00:00:00Z", daily })
	t.eq(result.data.provider, "openai")
	t.eq(result.data.data_as_of, nil)
	t.eq(#deps.calls.http, 2)
	t.eq(deps.calls.http[2].url, OPENAI_BASE .. "&page=page_2")
	t.eq(deps.calls.http[1].headers, { Authorization = "Bearer admin-oai-test" })
end)

t.test("costs: half-cent sums round half-even once", function()
	local page = serde.decode(
		"json",
		[[{"data": [{"start_time": 1793491200, "results": [{"amount": {"value": "1.005", "currency": "usd"}}, {"amount": {"value": 1.0, "currency": "USD"}}]}]}]]
	)
	t.eq({ costs.parse_openai({ page }, FROM, CYCLE_START) }, { 2.0, days({ [30] = 2.0 }) })
	-- Two days of 0.4 cents each: 0 cents a day, 1 cent together.
	local function bucket(start_time: number, results: { any }): any
		return { start_time = start_time, results = results }
	end
	t.eq({
		costs.parse_openai({ { data = {
			bucket(1793491200, { { amount = { value = 0.004, currency = "USD" } }, { amount = { value = 20, currency = "eur" } } }),
			bucket(1793577600, { { amount = { value = 0.004, currency = "usd" } } }),
		} } }, FROM, CYCLE_START),
	}, { 0.01, days({}) })
	-- With hourly rows, the UTC midnight opens a new day and reporting cycle.
	local function row(starting_at: string, amount: string, currency: string): any
		return { starting_at = starting_at, cost = { amount = amount, currency = currency } }
	end
	local anthropic = {
		{ data_refreshed_at = "2026-11-02T12:00:00Z", data = {
			row("2026-11-01T23:00:00Z", "100", "USD"),
			row("2026-11-02T00:00:00Z", "0.4", "USD"),
			row("2026-11-02T00:00:00Z", "200", "EUR"),
		} },
		{ data = { row("2026-11-02T01:00:00Z", "0.4", "USD") } },
	}
	local midnight = util.parse_iso("2026-11-02T00:00:00Z") :: number
	t.eq({ costs.parse_anthropic(anthropic, FROM, midnight) }, { 0.01, days({ [30] = 1, [31] = 0.01 }), "2026-11-02T12:00:00Z" })
	t.eq({ costs.parse_anthropic({}, FROM, CYCLE_START) }, { 0.0, days({}), nil })
	t.eq({ costs.parse_openai({}, FROM, CYCLE_START) }, { 0.0, days({}) })
end)

t.test("costs: missing keys, unconfigured spend and Keychain failures", function()
	local deps = keyed_deps({})
	local missing = fetch_credits(deps, credits_spec("claude"))
	t.eq({ missing.state, missing.reason }, { "no-credentials", "admin-key-missing" })
	t.eq(missing.data, {
		provider = "anthropic",
		key_name = "AI_LIMITS_ANTHROPIC_ADMIN_KEY",
		cycle_start = "2026-10-10T00:00:00Z",
		cycle_end = "2026-11-10T00:00:00Z",
	})
	t.eq(#deps.calls.http, 0)

	local unconfigured = fake.deps({ platform = "macos" })
	local account = { kind = "account", id = "claude", vendor = "claude", label = "Main" }
	t.eq(fetch_credits(unconfigured, account), { state = "not-configured", data = { provider = "anthropic" } })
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
	local function row(day: string): any
		return { starting_at = day .. "T00:00:00Z", cost = { amount = "100", currency = "USD" } }
	end
	json_route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", { data = { row("2027-01-30"), row("2027-01-31"), row("2027-02-15") } })
	local result = fetch_credits(deps, credits_spec("claude", 31), now)
	t.eq(result.data.cycle_start, "2027-01-31T00:00:00Z")
	t.eq(result.data.spent_usd, 2.0, "Jan 30 belongs to the previous cycle")
	t.eq(result.data.daily_usd, days({ [15] = 1, [16] = 1, [31] = 1 }))
end)

t.test("costs: one read covers a whole 31-day cycle and nothing outside its days", function()
	local now = util.parse_iso("2026-10-31T23:59:59Z") :: number
	local deps = keyed_deps(nil, now)
	local function row(day: string): any
		return { starting_at = day .. "T00:00:00Z", cost = { amount = "100", currency = "USD" } }
	end
	json_route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", {
		data = { row("2026-09-30"), row("2026-10-01"), row("2026-10-31"), row("2026-11-01") },
	})
	local result = fetch_credits(deps, credits_spec("claude", 1), now)
	t.truthy(has(deps.calls.http[1].url, "?starting_at=2026-10-01T00:00:00Z&ending_at=2026-11-01T00:00:00Z&"))
	t.eq({ result.data.cycle_start, result.data.daily_from }, { "2026-10-01T00:00:00Z", "2026-10-01T00:00:00Z" })
	t.eq({ result.data.spent_usd, result.data.daily_usd }, { 2.0, days({ [1] = 1, [31] = 1 }) })
end)

t.test("costs: encode cursors and never report incomplete pagination as spend", function()
	local deps = keyed_deps()
	json_route(deps, ANTHROPIC_BASE, "admin-ant-test", {
		data = { { starting_at = "2026-11-01T00:00:00Z", cost = { amount = "100", currency = "USD" } } },
		has_more = true,
		next_page = "p +&",
	})
	json_route(deps, ANTHROPIC_BASE .. "&page=p%20%2B%26", "admin-ant-test", {
		data = { { starting_at = "2026-11-02T00:00:00Z", cost = { amount = "200", currency = "USD" } } },
		has_more = false,
	})
	local result = fetch_credits(deps, credits_spec("claude"))
	t.eq({ result.state, result.data.spent_usd }, { "ok", 3.0 })
	t.eq(result.data.daily_usd, days({ [30] = 1, [31] = 2 }), "the days of both pages")
	t.eq(#deps.calls.http, 2)

	local rows = { { starting_at = "2026-11-01T00:00:00Z", cost = { amount = "100", currency = "USD" } } }
	for _, case in { { { data = rows, has_more = true, next_page = "again" }, 20 }, { { data = rows, has_more = true }, 1 } } do
		local paged = keyed_deps()
		json_route(paged, fixture.ANTHROPIC_COST_URL, "admin-ant-test", case[1])
		local incomplete = fetch_credits(paged, credits_spec("claude"))
		t.eq({ incomplete.state, incomplete.reason }, { "error", "bad-response" })
		t.eq({ incomplete.data.spent_usd, incomplete.data.daily_usd }, {}, "partial totals aren't reported")
		t.eq(#paged.calls.http, case[2])
	end

	local empty = keyed_deps()
	json_route(empty, ANTHROPIC_BASE, "admin-ant-test", { data = {}, has_more = false })
	local zero = fetch_credits(empty, credits_spec("claude"))
	t.eq({ zero.state, zero.data.spent_usd }, { "ok", 0.0 })
end)

t.test("costs: invalid responses are bad-response", function()
	for _, body in {
		"[1]",
		"{}",
		'{"data": "bad"}',
		'{"data": [{"starting_at": "2026-11-01T00:00:00Z", "cost": {"currency": "USD", "amount": "bad"}}]}',
		'{"data": [{"cost": {"currency": "USD", "amount": "100"}}]}',
		'{"data": [1]}',
		"null",
	} do
		local deps = keyed_deps()
		fake.route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", { status = 200, body = body })
		local result = fetch_credits(deps, credits_spec("claude"))
		t.eq({ result.state, result.reason }, { "error", "bad-response" }, body)
		t.eq(result.data.key_name, "AI_LIMITS_ANTHROPIC_ADMIN_KEY", body)
	end
	local undated = keyed_deps()
	json_route(undated, OPENAI_BASE, "Bearer admin-oai-test", { data = { { results = {} } } })
	local result = fetch_credits(undated, credits_spec("codex"))
	t.eq({ result.state, result.reason }, { "error", "bad-response" }, "a bucket without its day")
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
