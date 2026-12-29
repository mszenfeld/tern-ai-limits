-- Google AI subscription limits from `agy usage --json`, from the CLI's answer
-- to the panel and widget.

local t = require("./support/t")
local fake = require("./support/fake")
local json = require("./support/json")
local antigravity = require("../lib/sources/antigravity")
local engine_mod = require("../lib/engine")
local format = require("../lib/format")
local history = require("../lib/history")
local settings = require("../lib/settings")
local util = require("../lib/util")
local view_module = require("../lib/view")
local widgets = require("../lib/widgets")

local NOW = util.parse_iso("2026-12-24T09:00:00Z") :: number
local TIMEOUT = 10000

local function envelope(groups: any): any
	return {
		conversation_id = "",
		status = "SUCCESS",
		response = "Gemini Models\tWeekly Limit Remaining\t45%",
		num_turns = 0,
		command = { name = "usage", data = { description = "Within each group, models share limits.", groups = groups } },
	}
end

-- The shape agy 1.5.22 and later prints: the week first, no reset time for
-- a window that is not in use.
local function groups(): any
	return {
		{
			name = "Gemini Models",
			description = "Models within this group: Gemini 4 Neon",
			buckets = {
				{ id = "gemini-weekly", window = "weekly", remaining_fraction = 0.4512, reset_time = "2026-12-28T05:51:51Z" },
				{ id = "gemini-5h", window = "5h", remaining_fraction = 0.61, reset_time = "2026-12-24T11:19:33Z" },
			},
		},
		{
			name = "Claude and GPT models",
			buckets = {
				{ id = "3p-weekly", window = "weekly", remaining_fraction = 0.67, reset_time = "2026-12-29T08:33:36Z" },
				{ id = "3p-5h", window = "5h", remaining_fraction = 1 },
			},
		},
	}
end

local WINDOWS = {
	{ kind = "session", model = "Gemini", used_pct = 39, reset_at = "2026-12-24T11:19:33Z" },
	{ kind = "week", model = "Gemini", used_pct = 54.9, reset_at = "2026-12-28T05:51:51Z" },
	{ kind = "session", model = "Claude and GPT", used_pct = 0 },
	{ kind = "week", model = "Claude and GPT", used_pct = 33, reset_at = "2026-12-29T08:33:36Z" },
}

local function ok(value: any): any
	return { status = 0, stdout = json.encode(value, false) }
end

-- One read with scripted answers for the usage and login commands.
local function read(usage: any, login: any?, alive: (() -> boolean)?): (any, any)
	local deps = fake.deps({ now = NOW })
	fake.on_run(deps, antigravity.USAGE, usage)
	if login ~= nil then
		fake.on_run(deps, antigravity.LOGIN_STATUS, login)
	end
	local results = {}
	antigravity.fetch(deps, TIMEOUT, function(outcome)
		table.insert(results, outcome)
	end, alive)
	fake.check(deps)
	t.eq(#results, 1, "one result")
	t.eq(deps.calls.read, {}, "no file is read")
	return results[1], deps
end

t.test("antigravity: each model group keeps its own session and week", function()
	local outcome, deps = read(ok(envelope(groups())))
	t.eq(outcome, { state = "ok", data = { windows = WINDOWS } })
	t.eq(#deps.calls.run, 1, "a reading needs no login check")
	t.eq(deps.calls.run[1].argv, { "agy", "--log-file", "/dev/null", "usage", "--json" })
	t.eq(deps.calls.run[1].timeout_ms, TIMEOUT)
end)

t.test("antigravity: weekly-only plans, epoch resets and buckets without a share", function()
	local weekly = read(ok(envelope({
		{ name = "Gemini Models", buckets = { { window = "weekly", remaining_fraction = 0, reset_time = "2026-12-28T05:51:51Z" } } },
	})))
	t.eq(weekly.data.windows, { { kind = "week", model = "Gemini", used_pct = 100, reset_at = "2026-12-28T05:51:51Z" } })
	local mixed = read(ok(envelope({
		{
			name = "Gemini Models",
			buckets = {
				{ window = "weekly", remaining_fraction = 1, reset_time = "1970-01-01T00:00:00Z" },
				{ window = "5h", remaining_amount = 12 },
				{ window = "5h", remaining_fraction = 0.5, disabled = true },
				{ window = "monthly", remaining_fraction = 0.5 },
			},
		},
		{ name = "Pay as you go", description = "Informational" },
		{ name = "/private/path", buckets = { { window = "5h", remaining_fraction = 0.5 } } },
	})))
	t.eq(mixed, { state = "ok", data = { windows = { { kind = "week", model = "Gemini", used_pct = 0 } } } })
	t.eq(read(ok(envelope({}))), { state = "ok", data = { windows = {} } }, "no metered group")
end)

t.test("antigravity: unsupported answers are not readings", function()
	local failed = envelope(groups())
	failed.status = "ERROR"
	local function bucket(fields: any): any
		return envelope({ { name = "Gemini Models", buckets = { fields } } })
	end
	for index, answer in {
		{ status = 0, stdout = "" },
		{ status = 0, stdout = "Gemini Models\tWeekly Limit Remaining\t81%" },
		ok({ status = "SUCCESS" }),
		ok(failed),
		ok(envelope("groups")),
		ok(envelope({ "group" })),
		ok(envelope({ { name = "Gemini Models", buckets = "none" } })),
		ok(bucket({ window = "5h", remaining_fraction = "0.5" })),
		ok(bucket({ window = "5h", remaining_fraction = 0.5, reset_time = "soon" })),
		{ status = 0, stdout = string.rep(" ", 256 * 1024 + 1) },
	} do
		t.eq(read(answer), { state = "error", reason = "bad-response", data = {} }, "case " .. index)
	end
end)

t.test("antigravity: a failure names a missing CLI, a missing login or neither", function()
	for _, status in { 126, 127, -2 } do
		local missing, deps = read({ status = status })
		t.eq(missing, { state = "no-credentials", reason = "antigravity-cli-missing", data = {} })
		t.eq(#deps.calls.run, 1)
	end
	local signed_out, deps = read({ status = 1 }, { status = 1 })
	t.eq(signed_out, { state = "not-logged-in", reason = "antigravity-login", data = {} })
	t.eq(deps.calls.run[2].argv, { "agy", "--log-file", "/dev/null", "login", "--status" })
	local failed = { state = "error", reason = "antigravity-usage-error", data = {} }
	t.eq(read({ status = 1 }, { status = 0 }), failed, "signed in: another failure")
	t.eq(read({ status = 2 }, { status = 2 }), failed, "a version without these commands")
	t.eq(read({ timed_out = true, status = -1 }), { state = "timeout", data = {} })
	t.eq(read({ status = 1 }, { timed_out = true, status = -1 }), { state = "timeout", data = {} })
end)

t.test("antigravity: a cancelled read starts nothing more", function()
	local deps = fake.deps({ now = NOW })
	local results = {}
	local function done(outcome: any)
		table.insert(results, outcome)
	end
	antigravity.fetch(deps, 0, done)
	antigravity.fetch(deps, TIMEOUT, done, function()
		return false
	end)
	t.eq(results, { { state = "timeout", data = {} }, { state = "timeout", data = {} } })
	t.eq(deps.calls.run, {})

	fake.on_run(deps, antigravity.USAGE, fake.HANG)
	antigravity.fetch(deps, TIMEOUT, done)
	fake.advance(deps, TIMEOUT)
	fake.release(deps, 1, { status = 1 })
	t.eq(results[3], { state = "timeout", data = {} })
	t.eq(#deps.calls.run, 1, "no login check after the deadline")
end)

t.test("antigravity: settings take a label, a plan and fold_models, and find the CLI's folder", function()
	local function parse(raw: any, dirs: { string }?): any
		return settings.parse(raw, "/home/test", function()
			return nil
		end, function(path)
			return dirs ~= nil and table.find(dirs, path) ~= nil
		end)
	end
	local function one(fields: any): any
		local raw = { id = "google", vendor = "antigravity" }
		for key, value in fields do
			raw[key] = value
		end
		return parse({ accounts = { raw } }).entries[1]
	end
	t.eq(one({ label = "Main", plan = "pro" }), {
		kind = "account", id = "google", vendor = "antigravity", label = "Main", plan = "AI Pro",
	})
	for _, fold in { true, false } do
		t.eq(one({ fold_models = fold }), {
			kind = "account", id = "google", vendor = "antigravity", label = "google", fold_models = fold,
		})
	end
	t.eq(parse({ accounts = { { id = "codex", vendor = "codex", fold_models = true } } }).entries[1].field, "fold_models")
	for field, value in {
		config_dir = "/x", codex_home = "/x", codex_bin = "/x", credits = { cycle_day = 1 }, plan = "max-5x",
		fold_models = "no",
	} do
		local entry = one({ [field] = value })
		t.eq({ entry.kind, entry.field }, { "invalid", field })
	end
	t.eq(parse({}, { "/home/test/.gemini/antigravity-cli" }).entries, {
		{ kind = "account", id = "antigravity", vendor = "antigravity", label = "Default" },
	})
	t.eq(parse({}, { "/home/test/.gemini" }).entries, {}, "Gemini CLI alone has no subscription limits")
end)

-- An engine with one Antigravity account.
local function setup(fold_models: boolean?): (any, any)
	local deps = fake.deps({ now = NOW, platform = "macos" })
	fake.write_config(deps, {
		accounts = { { id = "google", vendor = "antigravity", label = "Main", fold_models = fold_models } },
		openrouter = false,
	})
	fake.on_run(deps, antigravity.USAGE, ok(envelope(groups())))
	return deps, engine_mod.Engine.new(deps, fake.store(deps))
end

t.test("antigravity: an account shows its limits and no API spend", function()
	local deps, engine = setup()
	engine:refresh("due")
	fake.check(deps)
	t.eq(fake.pending_timers(deps), 0)
	local payload = engine.payload
	t.falsy(payload.due, "a vendor without spend leaves nothing due")
	t.eq(engine.cache.sources["google:credits"], nil)
	t.eq(payload.accounts[1].credits, { state = "not-configured" })
	t.eq(payload.accounts[1].fold_models, nil)
	t.eq(select(2, setup(false)).payload.accounts[1].fold_models, false, "the card gets the setting")
	t.eq(payload.summary.tightest.remaining_pct, 45.1)
	t.eq(payload.summary.providers, 1)
	t.eq((view_module.source_ids(payload, false, nil)), { "google:limits" })

	local f = format.new(NOW, deps.localtime)
	t.eq(f.account_name(payload.accounts[1]), "Google Antigravity · Main")
	t.eq(f.source_description(payload.accounts[1], "limits"), "Antigravity CLI · agy usage")
	local widget = widgets.view(payload, "google", f) :: any
	t.eq(widget.text, "Main 45%")
	t.eq(widget.title, "Google Antigravity · Main: Week · Gemini, 45% left, resets Mon 05:51")
	t.eq(#widget.card, 5, "four windows and Updated: no spend or balance rows")
	t.eq(widget.card[1], { label = "5-hour session · Gemini", text = "61% left · resets 11:19" })
	t.eq(widget.card[3], { label = "5-hour session · Claude and GPT", text = "100% left" })

	local readings = history.empty()
	history.reconcile(readings, engine_mod.history_bindings(engine))
	t.truthy(history.record(readings, payload, NOW))
	t.eq(readings.tracks.google.model, "Gemini", "the chart follows the Gemini week")
end)

t.test("antigravity: an unused subscription has a chart from its first reading", function()
	local deps, engine = setup()
	fake.on_run(deps, antigravity.USAGE, ok(envelope({
		{
			name = "Gemini Models",
			-- agy answers two seconds after the read began, a full window ahead.
			buckets = { { window = "weekly", remaining_fraction = 1, reset_time = util.iso_utc(NOW + 2 + 604800) } },
		},
	})))
	engine:refresh("due")
	local readings = history.empty()
	history.reconcile(readings, engine_mod.history_bindings(engine))
	t.truthy(history.record(readings, engine.payload, NOW))
	local window = engine.payload.accounts[1].limits.windows[1]
	local series = history.series(readings, "google", window, NOW) :: history.Series
	t.eq(series.values, { 100 })
end)

t.test("antigravity: only a failure while signed in keeps the last reading", function()
	local deps, engine = setup()
	engine:refresh("due")
	fake.on_run(deps, antigravity.USAGE, { status = 1 })
	fake.on_run(deps, antigravity.LOGIN_STATUS, { status = 0 })
	fake.set_now(deps, NOW + 300)
	engine:refresh("due")
	local limits = engine.payload.accounts[1].limits
	t.eq({ limits.state, limits.reason, #limits.windows }, { "error", "antigravity-usage-error", 4 })
	t.eq(limits.fetched_at, util.iso_utc(NOW))
	t.eq(engine.payload.summary.tightest, nil, "a kept reading is not current")

	fake.on_run(deps, antigravity.LOGIN_STATUS, { status = 1 })
	fake.set_now(deps, NOW + 600)
	engine:refresh("due")
	limits = engine.payload.accounts[1].limits
	t.eq({ limits.state, limits.reason, #limits.windows }, { "not-logged-in", "antigravity-login", 0 })
	local f = format.new(NOW + 600, deps.localtime)
	t.truthy(string.find(f.state_text(limits, "limits", "antigravity").hint or "", "agy login", 1, true))
end)
