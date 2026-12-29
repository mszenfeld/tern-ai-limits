-- lib/format.luau: English copy, levels and en-US value formatting.

local t = require("./support/t")
local format = require("../lib/format")
local util = require("../lib/util")

-- Local time as UTC, so the expectations hold in any time zone.
local function utc(ts: number): { [string]: any }
	return os.date("!*t", ts) :: any
end

local NOW = util.parse_iso("2026-11-02T13:49:00Z") :: number
local f = format.new(NOW, utc)
local west_of_utc = format.new(NOW, function(ts: number)
	return utc(ts - 7 * 3600)
end)

t.test("format: level boundaries", function()
	for _, case in { { 19.9, "bad" }, { 20, "warn" }, { 44.9, "warn" }, { 45, "good" }, { 100, "good" }, { -1, "bad" } } do
		t.eq(f.level(case[1]), case[2], tostring(case[1]))
	end
	t.eq(f.level(nil), "muted", "nil")
	t.eq(f.level(0 / 0), "muted", "NaN")
	t.eq(f.level("50"), "muted", "string")
end)

t.test("format: projections round to the unit that matters", function()
	t.eq(f.approx(20), "1 min", "never under a minute")
	t.eq(f.approx(3540), "59 min")
	t.eq(f.approx(3599), "1 h", "rounded, so a float's error does not show")
	t.eq(f.approx(82800), "23 h")
	t.eq(f.approx(86399), "1 d")
	t.eq(f.approx(90000), "1 d 1 h")
	t.eq(f.stamp(NOW), "Mon 13:49")
	t.eq(f.weekday(NOW), "Mon")
	t.eq(f.hour(NOW), "13:00")
end)

t.test("format: only upcoming times have a countdown", function()
	t.eq(f.countdown("2026-11-02T13:49:00Z"), nil, "at the reset")
	t.eq(f.countdown("2026-11-02T13:49:59Z"), "within a minute")
	t.eq(f.countdown("2026-11-02T14:34:00Z"), "in 45 min")
	t.eq(f.countdown("2026-11-04T07:49:00Z"), "in 1 d 18 h")
	t.eq(f.countdown("2026-11-04T08:19:00Z"), "in 1 d 18 h", "minutes drop with days")
	t.eq(f.countdown("2026-11-02T16:19:00Z"), "in 2 h 30 min")
	t.eq(f.countdown("2026-11-01T00:00:00Z"), nil, "past")
	t.eq(f.countdown("garbage"), nil)
end)

t.test("format: money and numbers in en-US", function()
	t.eq(f.money(1234.5), "$1,234.50")
	t.eq(f.money(0), "$0.00")
	t.eq(f.money(9.6), "$9.60")
	t.eq(f.money(1234567.891), "$1,234,567.89")
	t.eq(f.money(-1.234), "-$1.23")
	t.eq(f.money(-0.001), "$0.00", "no minus on zero")
	t.eq(f.money(nil), "—")
	t.eq(f.number(1234.5), "1,234.5")
	t.eq(f.number(1234.567), "1,234.57")
	t.eq(f.number(10), "10")
	t.eq(f.number(0.1), "0.1")
	t.eq(f.number(-2500), "-2,500")
end)

t.test("format: resets use local time, cycles use UTC, and ago shows elapsed time", function()
	t.eq(f.reset("2026-11-02T18:59:00Z"), "18:59", "under 24 h")
	t.eq(f.reset("2026-11-03T13:48:59Z"), "13:48", "just under 24 h")
	t.eq(f.reset("2026-11-04T17:59:00Z"), "Wed 17:59", "over 24 h")
	t.eq(f.reset("2026-11-08T11:50:00Z"), "Sun 11:50")
	t.eq(f.reset("2026-11-02T10:00:00Z"), "10:00", "earlier today")
	t.eq(f.reset("2026-10-30T09:05:00Z"), "Fri 09:05", "days ago")
	t.eq(f.reset(nil), nil)
	t.eq(f.reset("garbage"), nil)
	t.eq(west_of_utc.cycle("2026-11-10T00:00:00Z"), "Nov 10")
	t.eq(f.cycle("2026-01-01T00:00:00Z"), "Jan 1")
	t.eq(f.cycle(nil), nil)
	t.eq(f.ago(12.7), "12 s")
	t.eq(f.ago(180), "3 min")
	t.eq(f.ago(7200), "2 h")
	t.eq(f.ago(3 * 86400 + 5), "3 d")
	t.eq(f.ago(-5), "0 s")
	t.eq(f.since("2026-11-02T13:46:00Z"), "3 min")
	t.eq(f.since(nil), nil)
	t.eq(format.text.updated("3 min"), "last successful read 3 min ago")
end)

t.test("format: local time comes from the injected converter", function()
	local plus_two = format.new(NOW, function(ts: number)
		return utc(ts + 7200)
	end)
	t.eq(plus_two.reset("2026-11-02T18:59:00Z"), "20:59")
	local reset = util.parse_iso("2026-11-02T23:30:00Z") :: number
	t.eq(f.reset_date(reset), "Mon, Nov 2 · 23:30")
	t.eq(plus_two.reset_date(reset), "Tue, Nov 3 · 01:30", "weekday, date and time all follow local time")
end)

t.test("format: window labels, whole percents and the resets suffix", function()
	t.eq(f.window_label({ kind = "session" }), "5-hour session")
	t.eq(f.window_label({ kind = "week" }), "Week")
	t.eq(f.window_label({ kind = "week", model = "Fable" }), "Week · Fable")
	t.eq(f.window_label({ kind = "window", seconds = 7200 }), "2 h window")
	t.eq(f.window_label({ kind = "window", seconds = 25200 }), "7 h window")
	t.eq(f.window_label({ kind = "window", seconds = 30 * 86400 }), "Month")
	t.eq(f.window_label({ kind = "window", seconds = 31 * 86400 }), "Month")
	t.eq(f.window_label({ kind = "window" }), "Window")
	t.eq(format.text.pct_left(26.5), "27% left", "R11 math.round")
	t.eq(format.text.pct_left(11), "11% left")
	t.eq(f.resets_suffix(nil), nil)
	t.eq(f.resets_suffix("2026-11-02T18:59:00Z"), "resets 18:59")
	t.eq(format.text.widget.tip("Anthropic · Main", "Week", 11, "Wed 17:59"), "Anthropic · Main: Week, 11% left, resets Wed 17:59")
	t.eq(format.text.widget.tip("Codex · Main", "Week", 78, nil), "Codex · Main: Week, 78% left")
end)

t.test("format: every state has a label and a level", function()
	for _, state in { "ok", "no-session", "not-logged-in", "no-credentials", "not-configured", "timeout", "error", "surprise" } do
		local result = f.state_text({ state = state }, "limits", "claude")
		t.truthy(type(result.label) == "string" and result.label ~= "", state)
		t.truthy(table.find({ "good", "warn", "bad", "muted" }, result.level), state)
	end
	t.eq(f.state_text(nil, "limits", "claude"), { label = "not read yet", level = "muted" })
	t.eq(f.state_text({ state = "surprise" }, "limits", "claude").label, "error")
	t.eq(f.state_text({ state = "no-session" }, "limits", "claude").hint, format.text.hint.no_session)
	t.eq(f.state_text({ state = "not-configured" }, "limits", "claude").hint, nil, "not-configured hint is for credits")
	t.eq(f.state_text({ state = "not-configured" }, "credits", "claude").hint, format.text.hint.not_configured)
end)

t.test("format: every reason has its hint", function()
	local function hint(reason: string, vendor: string?): string?
		local source = { state = "error", reason = reason, http_status = 403, key_name = "TEST_KEY", field = "vendor" }
		return f.state_text(source, "credits", vendor or "codex").hint
	end
	t.eq(
		hint("keychain-denied"),
		"macOS Keychain access was denied. Press Refresh and choose Allow. Always Allow would let any program "
			.. "that runs /usr/bin/security read this key without asking."
	)
	t.eq(hint("admin-key-missing"), 'Store TEST_KEY: run "AI Limits: Store API key…" in the palette.')
	t.eq(
		hint("openrouter-key-missing"),
		'Store AI_LIMITS_OPENROUTER_KEY: run "AI Limits: Store API key…" in the palette. Use an OpenRouter Management key.'
	)
	t.eq(hint("http"), "Request failed (HTTP 403).")
	t.eq(hint("key-rejected"), "Key rejected (HTTP 403). Store an OpenAI Admin API key; a regular API key can't read costs.")
	t.eq(f.state_text({ state = "error", reason = "invalid-config", field = "vendor" }, "limits", nil).hint, "Invalid account entry (vendor).")
	t.eq(hint("too-many-accounts"), "More than 8 accounts; this one is skipped.")
	t.eq(
		hint("invalid-header"),
		"A stored key contains invalid characters. Store it again."
	)
	t.truthy(string.find(hint("rate-limited") or "", "HTTP 429", 1, true), "rate-limited")
	t.truthy(string.find(hint("network") or "", "network", 1, true), "network")
	t.truthy(string.find(hint("bad-response") or "", "response", 1, true), "bad-response")
	t.truthy(string.find(hint("api-key-login") or "", "login", 1, true), "api-key-login")
	t.eq(f.state_text({ state = "error", reason = "rate-limited", http_status = 429 }, "limits", "claude").level, "warn")
	t.eq(f.state_text({ state = "error", reason = "http" }, "limits", "claude").hint, "Request failed.")
	t.eq(
		f.state_text({ state = "error", reason = "invalid-config" }, "limits", nil).hint,
		"Invalid account entry (unknown field)."
	)
	t.eq(f.state_text({ state = "timeout", reason = "keychain-timeout" }, "limits", "codex").hint, format.text.hint.timeout)
end)

t.test("format: Claude timeouts name the operation that did not finish", function()
	for reason, operation in {
		["claude-auth-timeout"] = "login",
		["claude-startup-timeout"] = "prompt",
		["claude-usage-timeout"] = "/usage",
	} do
		local state = f.state_text({ state = "timeout", reason = reason }, "limits", "claude")
		t.truthy(string.find(state.hint, operation, 1, true), reason)
	end
	t.eq(f.state_text({ state = "timeout" }, "limits", "claude").hint, format.text.hint.timeout)
end)

t.test("format: a rejected key names the key its source needs", function()
	local rejected = { state = "error", reason = "key-rejected", http_status = 401 }
	local function hint(kind: string, vendor: string?, source: any?): string?
		return f.state_text(source or rejected, kind, vendor).hint
	end
	t.eq(hint("credits", "claude"), "Key rejected (HTTP 401). Store an Anthropic Admin API key; a regular API key can't read costs.")
	t.eq(hint("credits", "codex"), "Key rejected (HTTP 401). Store an OpenAI Admin API key; a regular API key can't read costs.")
	t.eq(
		hint("credits", "claude", { state = "error", reason = "key-rejected" }),
		"Key rejected. Store an Anthropic Admin API key; a regular API key can't read costs."
	)
	t.eq(hint("balance", "openrouter"), "Key rejected (HTTP 401). Use an OpenRouter Management key.")
	t.eq(hint("limits", "claude"), "Key rejected (HTTP 401).", "no key advice where no key is used")
	for _, vendor in { "claude", "codex" } do
		t.falsy(string.find(hint("credits", vendor) or "", "OpenRouter", 1, true), vendor .. ": no OpenRouter advice")
	end
end)

t.test("format: unusable spend settings say what to fix, and nothing is read", function()
	local invalid = { state = "error", reason = "invalid-config", field = "credits.cycle_day", provider = "anthropic" }
	t.eq(f.state_text(invalid, "credits", "claude"), {
		label = "error",
		level = "bad",
		hint = 'Invalid spend setting (credits.cycle_day). Fix it with "AI Limits: Edit settings".',
	})
	local conflict = { state = "error", reason = "key-conflict", field = "credits.admin_key", provider = "openai" }
	t.eq(
		f.state_text(conflict, "credits", "codex").hint,
		"AI Limits doesn't read this Admin key: another provider's key may be in the same Keychain item. Give each "
			.. "provider its own key name and Keychain item; in keys, providers can share a service only with different accounts."
	)
	t.eq(
		f.issue_hint({ field = "openrouter", reason = "key-conflict" }),
		"AI Limits doesn't read the OpenRouter key: another provider's key may be in the same Keychain item. Give each "
			.. "provider its own key name and Keychain item; in keys, providers can share a service only with different accounts."
	)
	for _, credits in { invalid, conflict } do
		t.eq(f.source_description({ vendor = "claude", limits = {}, credits = credits }, "credits"), "Plugin settings (config.json)")
	end
end)

t.test("format: Claude setup and Codex process failures give different recovery hints", function()
	local claude = f.state_text({ state = "not-configured", reason = "claude-statusline-missing" }, "limits", "claude")
	local missing = f.state_text({ state = "no-credentials", reason = "codex-app-server-missing" }, "limits", "codex")
	local unsupported = f.state_text({ state = "error", reason = "codex-app-server-unsupported" }, "limits", "codex")
	local logged_out = f.state_text({ state = "not-logged-in" }, "limits", "codex")
	t.eq(claude.level, "warn")
	t.truthy(string.find(claude.hint or "", "/usage", 1, true), "manual refresh is available without a status line")
	t.truthy(string.find(claude.hint or "", "status line helper", 1, true), "automatic setup remains discoverable")
	t.truthy(string.find(missing.hint or "", "PATH", 1, true))
	t.truthy(string.find(unsupported.hint or "", "Update Codex", 1, true))
	t.truthy(string.find(logged_out.hint or "", "codex login", 1, true))
end)

t.test("format: config issue hints, storage error included", function()
	t.eq(f.issue_hint({ field = "accounts", reason = "not-a-list" }), "Invalid setting (accounts): expected a list.")
	t.eq(f.issue_hint({ field = "foo", reason = "unknown-key" }), "Unknown setting (foo); it is ignored.")
	t.eq(
		f.issue_hint({ field = "intervals.costs", reason = "invalid-value" }),
		"Invalid setting value (intervals.costs); the default is used."
	)
	t.eq(
		f.issue_hint({ field = "config.json", reason = "invalid-json" }),
		'config.json must contain a valid JSON object. Fix it with "AI Limits: Edit settings"; no accounts are shown until then.'
	)
	t.eq(
		f.issue_hint({ field = "config.json", reason = "config-unreadable" }),
		"AI Limits could not read config.json. Check that it is a readable, regular file no larger than 64 KiB."
	)
	t.eq(
		f.issue_hint({ field = "kv.json", reason = "storage-error" }),
		"Tern could not read or write the plugin's kv.json. AI Limits keeps its data in memory until it works again."
	)
	t.eq(f.issue_hint({ field = "x", reason = "new-reason" }), "Invalid setting (x).")
end)

t.test("format: names and source descriptions carry no paths", function()
	t.eq(f.account_name({ vendor = "claude", label = "Główne" }), "Anthropic · Główne")
	t.eq(f.account_name({ vendor = "codex", label = "Main" }, true), "Codex · Main")
	t.eq(f.vendor_name(nil), "Invalid account")
	t.eq(f.vendor_name("openrouter", true), "OpenRouter")
	local claude = { vendor = "claude", credits = { provider = "anthropic", key_name = "K" } }
	t.eq(f.source_description(claude, "limits"), "Claude Code status line snapshot")
	t.eq(
		f.source_description(claude, "credits"),
		"Anthropic Usage and Cost Analytics API (Admin key K) · organization spend per day, last 31 days"
	)
	local codex = { vendor = "codex", credits = { provider = "openai" } }
	t.eq(f.source_description(codex, "limits"), "Codex App Server · account/rateLimits/read")
	t.eq(f.source_description(codex, "credits"), "OpenAI Costs API · organization spend per day, last 31 days")
	local broken = { vendor = nil, limits = { reason = "invalid-config" } }
	t.eq(f.source_description(broken, "limits"), "Plugin settings (config.json)")
	t.eq(format.text.source.openrouter("AI_LIMITS_OPENROUTER_KEY"), "OpenRouter /api/v1/credits (key AI_LIMITS_OPENROUTER_KEY)")
	t.eq(format.text.counts(1, 1), "1 account · 1 provider")
	t.eq(format.text.counts(5, 2), "5 accounts · 2 providers")
	t.eq(format.text.banked(1), "1 reset banked")
	t.eq(format.text.banked(2), "2 resets banked")
end)

t.test("format: API spend names the cycle it covers; zero is an amount, kept readings are marked", function()
	local function reading(state: string?, spent: number?, cycle_end: string?): any
		return f.spend({
			state = state,
			spent_usd = spent,
			cycle_start = "2026-10-10T00:00:00Z",
			cycle_end = cycle_end or "2026-11-10T00:00:00Z",
		})
	end
	t.eq(reading("ok", 58), { amount = "$58.00", current = true, period = "organization total since Oct 10" })
	t.eq(reading("ok", 0), { amount = "$0.00", current = true, period = "organization total since Oct 10" }, "zero")
	t.eq(reading("ok", nil), nil, "no amount, nothing to show")
	t.eq(
		reading("timeout", 58),
		{ amount = "Last reading: $58.00", current = false, period = "organization total since Oct 10" },
		"kept from a failed refresh"
	)
	t.eq(
		reading("ok", 58, "2026-11-02T13:49:00Z"),
		{ amount = "Last reading: $58.00", current = false, period = "organization total Oct 10 – Nov 2 · cycle ended" },
		"a cycle is over at its end time"
	)
	t.eq(reading("ok", 0, "2026-11-02T13:49:01Z").current, true, "still running a second before")
	t.eq(f.spend({ state = "ok", spent_usd = 58 }), { amount = "$58.00", current = true }, "no start, no period")
	t.eq(
		west_of_utc.spend({ state = "ok", spent_usd = 1, cycle_start = "2026-10-10T00:00:00Z" }).period,
		"organization total since Oct 10"
	)
	t.eq(
		f.state_text({ state = "not-configured" }, "credits", "codex").hint,
		"Add a credits block to this account to show its organization's API spend."
	)
end)

t.test("format: daily spend is dated by UTC day and marks the days before the cycle", function()
	local function record(daily: { number }, cycle_start: string?): any
		return { daily_from = "2026-10-30T00:00:00Z", daily_usd = daily, cycle_start = cycle_start }
	end
	t.eq(format.daily_spend(record({ 2, 0, 1234.5, -1 }, "2026-11-01T00:00:00Z")), {
		period = "by day (UTC), Oct 30 – Nov 2",
		days = {
			{ day = 20756, amount = 2, text = "API spend: $2.00 · before this cycle", earlier = true },
			{ day = 20757, amount = 0, text = "API spend: $0.00 · before this cycle", earlier = true },
			{ day = 20758, amount = 1234.5, text = "API spend: $1,234.50", earlier = false },
			{ day = 20759, amount = -1, text = "API spend: -$1.00", earlier = false },
		},
	})
	t.eq(format.daily_spend(record({ 0 }, nil)), {
		period = "by day (UTC), Oct 30 – Oct 30",
		days = { { day = 20756, amount = 0, text = "API spend: $0.00", earlier = false } },
	}, "zero days still get a bar and date")
	t.eq(format.day_title(20756, { "API spend: $0.00", "more" }), "Fri, Oct 30 (UTC)\nAPI spend: $0.00\nmore")
	t.eq(format.daily_spend(record({}, nil)), nil, "no days")
	t.eq(format.daily_spend({ state = "ok", spent_usd = 58 }), nil, "a reading cached before days were read")
end)

t.test("format: a day's limit use never rounds down to nothing", function()
	local used = format.text.trend.used
	t.eq({ used("Week", 0), used("Week", 0.2), used("Week", 0.5), used("Week", 104.4), used("Week", nil) }, {
		"Week limit used: 0%",
		"Week limit used: <1%",
		"Week limit used: 1%",
		"Week limit used: 104%",
		"Week limit used: no readings",
	})
end)

t.test("format: each vendor's API balance is a fixed provider billing page", function()
	t.eq(format.api_balance("claude"), { url = "https://platform.claude.com/spending/billing", site = "Claude Console" })
	t.eq(
		format.api_balance("codex"),
		{ url = "https://platform.openai.com/settings/organization/billing/credit-grants", site = "OpenAI Platform" }
	)
	t.eq(format.api_balance("openrouter"), nil, "OpenRouter's balance is read, not linked")
	t.eq(format.api_balance(nil), nil, "an invalid account")
	t.eq(format.text.spend.opens("OpenAI Platform"), "Opens OpenAI Platform billing")
end)

t.test("format: tone maps use the documented tone names", function()
	t.eq(format.VIEW_TONE, { good = "accent", warn = "warning", bad = "error", muted = "muted" })
	t.eq(format.CHROME_TONE, { good = "accent", warn = "warn", bad = "error", muted = "muted" })
end)
