-- Kimi Code subscription limits from the CLI's local server, from its first
-- line of output to the panel and widget.

local t = require("./support/t")
local fake = require("./support/fake")
local json = require("./support/json")
local engine_mod = require("../lib/engine")
local format = require("../lib/format")
local history = require("../lib/history")
local http = require("../lib/http")
local kimi = require("../lib/sources/kimi")
local settings = require("../lib/settings")
local util = require("../lib/util")
local widgets = require("../lib/widgets")

local NOW = util.parse_iso("2026-12-25T06:00:00Z") :: number
local TIMEOUT = 10000
local ORIGIN = "http://127.0.0.1:64332"
local TOKEN = "ephemeral_Token-1"
local BOOT = json.encode({
	origin = ORIGIN, ws_url = "ws://127.0.0.1:64332/api/v1/ws", token = TOKEN, kimi_agent_protocol_version = "1.0.0",
}, false) .. "\n"

local function envelope(data: any): any
	return { code = 0, msg = "success", data = data, request_id = "r" }
end

local function quota(usages: any): any
	return envelope({ kind = "ok", quota = { usages = usages, extraUsage = { balanceCents = 500, currency = "CNY" } } })
end

local USAGES = {
	limit5h = { usedRatio = 0.0047, resetAt = "2026-12-25T08:15:10Z" },
	monthTotal = { usedRatio = 0.0753, resetAt = "2027-01-22T07:15:12.241Z" },
	monthCode = { usedRatio = 0.0553, resetAt = "2027-01-22T07:15:12Z" },
}
local WINDOWS = {
	{ kind = "session", used_pct = 0.5, reset_at = "2026-12-25T08:15:10Z" },
	{ kind = "window", seconds = 31 * 86400, used_pct = 7.5, reset_at = "2027-01-22T07:15:12Z" },
}

-- Deps whose `kimi` is a local server that answers with `answer`. `session`
-- records its launches and how often it was asked to end.
local function server(answer: any?, opts: any?): any
	local deps = fake.deps(opts or { now = NOW })
	if answer ~= nil then
		fake.route(deps, ORIGIN .. kimi.PATH, "Bearer " .. TOKEN, answer)
	end
	local session = { deps = deps, launches = {}, quits = 0, results = {} }
	deps.spawn = function(argv: { string }, spawn_opts: any): any
		table.insert(session.launches, { argv = argv, opts = spawn_opts })
		if session.missing then
			return nil
		end
		return {
			write = function()
				error("nothing is written to the server")
			end,
			stop = function()
				error("the server is asked to end, not killed")
			end,
			quit = function()
				session.quits += 1
				spawn_opts.exit(0)
			end,
		}
	end
	session.start = function(alive: (() -> boolean)?)
		kimi.fetch(deps, TIMEOUT, function(outcome)
			table.insert(session.results, outcome)
		end, alive)
		return session.launches[#session.launches]
	end
	return session
end

local function finished(session: any, outcome: any, label: string?)
	t.eq(session.results, { outcome }, label)
	t.eq(session.quits, 1, "the server is asked to end once")
	t.eq(fake.pending_timers(session.deps), 0)
	t.eq(session.deps.calls.read, {}, "no file is read")
	fake.check(session.deps)
end

local function failure(state: string, reason: string?, status: number?): any
	return { state = state, reason = reason, http_status = status, data = {} }
end

t.test("kimi: a reading from the CLI's own server on this machine", function()
	local session = server(fake.json_body(quota(USAGES)))
	local launch = session.start()
	t.eq(launch.argv, { "kimi", "web", "--port", "0", "--json" })
	t.eq(launch.opts.env, { KIMI_DISABLE_CRON = "1", KIMI_CODE_NO_AUTO_UPDATE = "1", KIMI_DISABLE_TELEMETRY = "1" })
	t.eq(launch.opts.cwd, "/home/test")
	launch.opts.stdout(string.sub(BOOT, 1, 20))
	t.eq(session.deps.calls.http, {}, "nothing is asked before the whole line")
	launch.opts.stdout(string.sub(BOOT, 21) .. "more\n")
	finished(session, { state = "ok", data = { windows = WINDOWS } })
	t.eq(#session.deps.calls.http, 1)
	local call = session.deps.calls.run[1]
	t.eq(call.argv, fake.CURL_ARGV)
	t.falsy(string.find(table.concat(call.argv, " "), TOKEN, 1, true), "the token stays out of the arguments")
	launch.opts.stdout(BOOT)
	t.eq(#session.deps.calls.http, 1, "later output starts nothing")
end)

t.test("kimi: plain HTTP is for this machine alone, and past any proxy", function()
	local loopback = http.curl_config(ORIGIN .. kimi.PATH, {}, 1000) :: string
	t.truthy(string.find(loopback, '\nproto = "=http"\nnoproxy = "*"\n', 1, true))
	for _, url in {
		"https://127.0.0.1:1/x", "http://127.0.0.1.example.com:80/x", "http://127.0.0.1:80@example.com/x", "http://example.com/x",
	} do
		local config = http.curl_config(url, {}, 1000) :: string
		t.truthy(string.find(config, '\nproto = "=https"\n', 1, true), url)
		t.falsy(string.find(config, "noproxy", 1, true), url)
	end
end)

t.test("kimi: a weekly limit still counts, and a login without a plan has none", function()
	local legacy = server(fake.json_body(quota({ limit7d = { usedRatio = 1.2, resetAt = "2026-12-28T07:15:12Z" } })))
	legacy.start().opts.stdout(BOOT)
	finished(legacy, { state = "ok", data = { windows = { { kind = "week", used_pct = 100, reset_at = "2026-12-28T07:15:12Z" } } } })
	local none = server(fake.json_body(quota({})))
	none.start().opts.stdout(BOOT)
	finished(none, failure("no-credentials", "kimi-no-limits"))
	local hint = format.state_text(none.results[1], "limits", "kimi").hint
	t.truthy(string.find(hint or "", "Plus or higher", 1, true))
end)

t.test("kimi: what Kimi answered the server becomes a fixed reason", function()
	local function kimi_error(status: number?): any
		return envelope({ kind = "error", status = status, message = "private@example.invalid" })
	end
	for index, case in {
		{ kimi_error(401), failure("not-logged-in", "kimi-login") },
		{ kimi_error(429), failure("error", "rate-limited", 429) },
		{ kimi_error(403), failure("error", "http", 403) },
		{ kimi_error(nil), failure("error", "network") },
		{ { code = 50001, msg = "x" }, failure("error", "bad-response") },
		{ envelope({ kind = "later" }), failure("error", "bad-response") },
		{ envelope({ kind = "ok" }), failure("error", "bad-response") },
		{ quota({ limit5h = { usedRatio = "0.5" } }), failure("error", "bad-response") },
		{ quota({ limit5h = { usedRatio = 0.5, resetAt = "soon" } }), failure("error", "bad-response") },
	} do
		local session = server(fake.json_body(case[1]))
		session.start().opts.stdout(BOOT)
		finished(session, case[2], "case " .. index)
	end
end)

t.test("kimi: a server that doesn't start, or isn't this machine's, is never asked", function()
	for index, line in {
		"Kimi server: " .. ORIGIN .. "\n",
		"\n",
		json.encode({ origin = "http://10.0.0.1:80", token = TOKEN }, false) .. "\n",
		json.encode({ origin = "http://127.0.0.1:80@example.com", token = TOKEN }, false) .. "\n",
		json.encode({ origin = ORIGIN, token = 'a"\nurl = "x' }, false) .. "\n",
		json.encode({ origin = ORIGIN }, false) .. "\n",
		string.rep("x", 16 * 1024 + 1),
	} do
		local session = server()
		session.start().opts.stdout(line)
		finished(session, failure("error", "kimi-server-error"), "case " .. index)
		t.eq(session.deps.calls.http, {})
	end
	local refused = server({ status = 401, body = "{}" })
	refused.start().opts.stdout(BOOT)
	finished(refused, failure("error", "kimi-server-error"), "the local server's own 401 is no missing login")
	for status, outcome in {
		[1] = failure("error", "kimi-server-error"),
		[127] = failure("no-credentials", "kimi-cli-missing"),
	} do
		local session = server()
		session.start().opts.exit(status)
		t.eq(session.results, { outcome })
		t.eq(fake.pending_timers(session.deps), 0)
	end
	local missing = server()
	missing.missing = true
	missing.start()
	t.eq(missing.results, { failure("no-credentials", "kimi-cli-missing") })
end)

t.test("kimi: a deadline or a cancelled read ends the server", function()
	local slow = server()
	slow.start()
	t.eq(fake.fire_timers(slow.deps), 1)
	finished(slow, failure("timeout"), "never ready")

	local hung = server(fake.HANG)
	hung.start().opts.stdout(BOOT)
	fake.fire_timers(hung.deps)
	fake.release(hung.deps, 1, fake.json_body(quota(USAGES)))
	finished(hung, failure("timeout"), "a late answer is ignored")

	local alive = true
	local cancelled = server()
	local launch = cancelled.start(function()
		return alive
	end)
	alive = false
	launch.opts.stdout(BOOT)
	finished(cancelled, failure("timeout"), "cancelled before the request")

	local never = server()
	never.start(function()
		return false
	end)
	t.eq(never.launches, {})
end)

t.test("kimi: settings take a label and plan only, and find the CLI's folder", function()
	local function parse(raw: any, env: any?, dir: string?): any
		return settings.parse(raw, "/home/test", function(name)
			return if env ~= nil then env[name] else nil
		end, function(path)
			return path == dir
		end)
	end
	t.eq(parse({ accounts = { { id = "kimi", vendor = "kimi", plan = "allegretto" } } }).entries[1], {
		kind = "account", id = "kimi", vendor = "kimi", label = "kimi", plan = "Allegretto",
	})
	for _, field in { "config_dir", "codex_home", "codex_bin", "credits" } do
		t.eq(parse({ accounts = { { id = "kimi", vendor = "kimi", [field] = "/x" } } }).entries[1].field, field)
	end
	local found = { { kind = "account", id = "kimi", vendor = "kimi", label = "Default" } }
	t.eq(parse({}, nil, "/home/test/.kimi-code").entries, found)
	t.eq(parse({}, { KIMI_CODE_HOME = "~/kimi-work" }, "/home/test/kimi-work").entries, found)
	t.eq(parse({}, { KIMI_CODE_HOME = "~/kimi-work" }, "/home/test/.kimi-code").entries, {})
end)

t.test("kimi: the month is labeled, dated, charted and never mixed with a week", function()
	local session = server(fake.json_body(quota(USAGES)), { now = NOW, platform = "macos" })
	local deps = session.deps
	fake.write_config(deps, { accounts = { { id = "kimi", vendor = "kimi", label = "Main" } }, openrouter = false })
	local engine = engine_mod.Engine.new(deps, fake.store(deps))
	engine:refresh("due")
	session.launches[1].opts.stdout(BOOT)
	t.falsy(engine.refreshing)
	local payload = engine.payload
	t.falsy(payload.due)
	t.falsy(string.find(json.encode(engine.cache, false), TOKEN, 1, true), "the token is not stored")

	local f = format.new(NOW, deps.localtime)
	t.eq(f.account_name(payload.accounts[1]), "Kimi Code · Main")
	t.eq(f.source_description(payload.accounts[1], "limits"), "Kimi Code CLI · kimi web, /oauth/usage")
	local widget = widgets.view(payload, "kimi", f) :: any
	t.eq(widget.title, "Kimi Code · Main: Month, 93% left, resets Jan 22 07:15")
	t.eq(widget.card[1], { label = "5-hour session", text = "100% left · resets 08:15" })
	t.eq(widget.card[2], { label = "Month", text = "93% left · resets Jan 22 07:15" })
	t.eq(#widget.card, 3)

	local readings = history.empty()
	history.reconcile(readings, engine_mod.history_bindings(engine))
	t.truthy(history.record(readings, payload, NOW))
	t.eq(readings.tracks.kimi.duration, 31 * 86400)
	t.truthy(history.series(history.safe(readings), "kimi", payload.accounts[1].limits.windows[2], NOW))
end)

t.test("kimi: a month is charted from its first minute, however long it is", function()
	for _, case in {
		{ opened = "2026-12-10T12:00:00Z", reset = "2027-01-10T12:00:00Z", days = 31 },
		{ opened = "2026-12-11T12:00:00Z", reset = "2027-01-10T12:00:00Z", days = 31 },
		{ opened = "2027-04-15T00:00:00Z", reset = "2027-05-15T00:00:00Z", days = 30 },
		{ opened = "2027-02-15T00:00:00Z", reset = "2027-03-15T00:00:00Z", days = 30 },
		{ opened = "2027-01-30T00:00:00Z", reset = "2027-03-01T00:00:00Z", days = 30 },
		{ opened = "2027-02-28T23:59:59Z", reset = "2027-03-31T23:59:59Z", days = 31 },
		{ opened = "2028-02-29T12:00:00Z", reset = "2028-03-31T12:00:00Z", days = 31 },
	} do
		local now = util.parse_iso(case.opened) :: number + 55
		local session = server(fake.json_body(quota({ monthTotal = { usedRatio = 0, resetAt = case.reset } })))
		session.start().opts.stdout(BOOT)
		local windows = session.results[1].data.windows
		t.eq(windows[1].seconds, case.days * 86400, case.reset)
		local readings = history.empty()
		history.record(readings, {
			accounts = {
				{ id = "kimi", credits = {}, limits = { state = "ok", fetched_at = util.iso_utc(now), windows = windows } },
			},
		}, now)
		t.truthy(history.series(readings, "kimi", windows[1], now), case.opened .. " to " .. case.reset)
	end
	local undated = server(fake.json_body(quota({ monthTotal = { usedRatio = 0 } })))
	undated.start().opts.stdout(BOOT)
	t.eq(undated.results[1].data.windows, { { kind = "window", seconds = 30 * 86400, used_pct = 0 } })
end)
