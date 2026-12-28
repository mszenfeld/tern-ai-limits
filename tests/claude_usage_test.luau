-- The PTY is faked. No CLI, Keychain or network calls are made by these tests.
local fake = require("./support/fake")
local t = require("./support/t")
local engine_mod = require("../lib/engine")
local format = require("../lib/format")
local screen = require("../lib/usage_screen")
local usage = require("../lib/sources/claude_usage")
local util = require("../lib/util")
local widgets = require("../lib/widgets")

local NOW = util.parse_iso("2026-12-31T23:50:00Z") :: number
local DIR = "/home/test/synergy"
local DEFAULT = "/home/test/.claude"
local FILE = DIR .. "/ai-limits-status.json"
local OTHER_FILE = DEFAULT .. "/ai-limits-status.json"
local QUOTAS = table.concat({
	"Current session", "████████ 100%used", "Resets 12:20am (UTC) · 4h 30m of 5h", "",
	"Current week (all models)", "████ 55% used", "Resets Jan 3 at 9am (UTC) · day 5 of 7", "",
	"Current week (Fable)", "████ 27% used", "Resets Jan 4 at 10am (UTC)",
}, "\r\n")

local NO_SESSION_RESET = table.concat({
	"Current session", "██ 12% used", "",
	"Current week (all models)", "████ 100% used", "Resets Jan 3 at 9am (UTC) · day 5 of 7", "",
	"Current week (Fable)", "██ 27% used", "Resets Jan 4 at 10am (UTC)",
}, "\r\n")

local function next_timer(deps: any)
	local next = nil
	for _, timer in deps.timers do
		if not timer.fired and not timer.cancelled and (next == nil or timer.ms < next.ms) then
			next = timer
		end
	end
	assert(next, "expected a pending timer")
	next.fired = true
	next.fn()
end

local function write_snapshot(deps: any, file: string, observed: number, used: number, reset: number?)
	deps.files[file] = deps.encode_json({
		schema = 1,
		observed_at = observed,
		five_hour = { used_percentage = used, resets_at = reset or NOW + 1800 },
	}, false)
end

local function setup(default_profile: boolean?, windows: number?)
	local dir = if default_profile then DEFAULT else DIR
	local deps = fake.deps({
		now = NOW,
		platform = "macos",
		files = { ["/usr/bin/expect"] = "" },
		env = { CLAUDE_CONFIG_DIR = "/home/test/from-parent-shell" },
		claude_auth = { [dir] = { status = 0, stdout = '{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"team"}' } },
	})
	fake.write_config(deps, {
		accounts = {
			{ id = "synergy", vendor = "claude", label = "Synergy", config_dir = if default_profile then nil else DIR },
			{ id = "other", vendor = "claude", label = "Other" },
		},
		openrouter = false,
		intervals = if windows then { windows = windows } else nil,
	})
	write_snapshot(deps, dir .. "/ai-limits-status.json", NOW - 360, 78)
	local pty = {
		calls = 0,
		controls = {} :: { string },
		profiles = {} :: { string },
		outputs = {} :: { [string]: string },
		startup = "Quick safety check:\r\n  Yes, I trust this folder\r\n❯ No, exit",
		output = QUOTAS,
	}
	deps.spawn = function(argv, opts)
		t.eq(argv, { "/usr/bin/expect", "-N", "-n", "scripts/claude-usage.exp" })
		local profile = opts.env.CLAUDE_CONFIG_DIR
		table.insert(pty.profiles, profile)
		pty.calls += 1
		opts.stdout(pty.startup)
		return {
			write = function(_, command)
				table.insert(pty.controls, command)
				if command == "up\n" then
					opts.stdout("\27[2J\27[H❯ Yes, I trust this folder\r\n  No, exit")
				elseif command == "enter\n" then
					opts.stdout('❯ Try "edit a file"')
				elseif command == "usage\n" then
					opts.stdout(pty.outputs[profile] or pty.output)
				elseif command == "quit\n" then
					opts.exit(0)
				end
			end,
			stop = function() end,
		}
	end
	local store = fake.store(deps)
	return deps, pty, store, engine_mod.Engine.new(deps, store)
end

local function read_terminal(text: string, now: number?): any
	local terminal = screen.new()
	for offset = 1, #text, 7 do
		screen.feed(terminal, string.sub(text, offset, offset + 6))
	end
	return usage.windows(terminal.rows, now or NOW)
end

t.test("Claude /usage: parse the rendered shared windows and year rollover, not the scoped chart", function()
	local windows = read_terminal(QUOTAS)
	t.eq(windows, {
		{ kind = "session", used_pct = 100, reset_at = "2027-01-01T00:20:00Z" },
		{ kind = "week", used_pct = 55, reset_at = "2027-01-03T09:00:00Z" },
	})
	t.eq(read_terminal("Current week\r\n45% left\r\nResets Jan 3 at 9am (UTC)"), { windows[2] })
	t.eq(read_terminal("Current session\r\n3% used\r\nResets 12:20am (PST)"), nil)
	t.eq(read_terminal("Current session\r\n3% used\r\nResets 12:20am (UTC)", NOW + 1800), nil, "do not roll an elapsed 5-hour window into tomorrow")
end)

t.test("Claude /usage: a complete shared week closes a session with no reset line", function()
	t.eq(read_terminal(NO_SESSION_RESET), {
		{ kind = "session", used_pct = 12 },
		{ kind = "week", used_pct = 100, reset_at = "2027-01-03T09:00:00Z" },
	})
	for _, partial in {
		"Current session\r\n12% used\r\nCurrent week\r\n100% used",
		"Current session\r\n12% used\r\nCurrent week (Fable)\r\n27% used\r\nResets Jan 4 at 10am (UTC)",
		"Current session\r\n12% used\r\nCurrent session\r\n" .. QUOTAS,
		"Current session\r\n12% used\r\nResets 12:20am (PST)\r\nCurrent week\r\n100% used\r\nResets Jan 3 at 9am (UTC)",
		NO_SESSION_RESET .. "\r\nRefreshing usage…",
		NO_SESSION_RESET .. "\r\nFailed to load usage",
	} do
		t.eq(read_terminal(partial), nil)
	end
end)

t.test("Claude /usage: promotion badges on the headers don't hide the shared windows", function()
	local promo = table.concat({
		"2x usage and a free reset", "",
		"Current session · 2x", "██ 1% used", "Resets 12:20am (UTC) · 4h 30m of 5h", "",
		"Current week (all models) · Up to 2x", "████ 31% used", "Resets Jan 3 at 9am (UTC) · day 5 of 7",
		"Up to 2x usage until Jan 3, 4pm PT · Terms apply: clau.de/2x-terms", "",
		"Current week (Fable) · 2x", "██ 5% used", "Resets Jan 3 at 9am (UTC)",
	}, "\r\n")
	local week = { kind = "week", used_pct = 31, reset_at = "2027-01-03T09:00:00Z" }
	t.eq(read_terminal(promo), { { kind = "session", used_pct = 1, reset_at = "2027-01-01T00:20:00Z" }, week })
	t.eq(read_terminal((string.gsub(promo, "Resets 12:20am[^\r]*\r\n", "", 1))), { { kind = "session", used_pct = 1 }, week })
	t.eq(read_terminal(promo .. "\r\nRefreshing usage…"), nil)
	t.eq(read_terminal("Current week (Fable) · 2x\r\n5% used\r\nResets Jan 3 at 9am (UTC)"), nil)
end)

t.test("Claude /usage: incomplete, refreshing and erased values cannot become readings", function()
	t.eq(read_terminal(QUOTAS .. "\r\nRefreshing usage…"), nil)
	t.eq(read_terminal(QUOTAS .. "\r\nFailed to load usage"), nil)
	t.eq(read_terminal(QUOTAS .. "\27[H\27[2JLoading usage…"), nil)
	t.eq(read_terminal("Current session\r\n101% used\r\nResets 12:20am (UTC)"), nil)
	t.eq(read_terminal("Current session\r\n100% used"), nil)
	local windows = read_terminal(QUOTAS .. "\27[2;1H\27[2K80% used")
	t.eq(windows[1].used_pct, 80, "a redraw replaces the earlier value")
end)

t.test("Claude background polling: new profile readings reach the widgets before the windows interval", function()
	local deps, pty, _, engine = setup()
	deps.claude_auth[DEFAULT] = deps.claude_auth[DIR]
	local function widget(id: string)
		return widgets.view(engine.payload, id, format.new(deps.now(), deps.localtime))
	end
	write_snapshot(deps, FILE, NOW - 120, 78)
	write_snapshot(deps, OTHER_FILE, NOW - 120, 95)
	engine:refresh("due")
	t.eq(widget("synergy").text, "Synergy 22%")
	t.eq(widget("other").text, "Other 5%")

	-- Claude wrote the reading in the same second as the previous poll.
	write_snapshot(deps, FILE, NOW, 62)
	fake.set_now(deps, NOW + 60)
	engine:refresh("due")
	t.eq(widget("synergy").value, 0.38)
	t.eq(engine.payload.accounts[1].limits.fetched_at, util.iso_utc(NOW))
	t.eq(widget("other").text, "Other 5%")

	fake.set_now(deps, NOW + 120)
	write_snapshot(deps, OTHER_FILE, NOW + 90, 100)
	engine:refresh("due")
	t.eq(widget("synergy").value, 0.38)
	t.eq(widget("other").value, 0)
	t.eq(#deps.calls.run, 4, "an unchanged snapshot doesn't recheck login before the interval")
	t.eq(pty.calls, 0, "current status-line readings don't open Claude")
	fake.check(deps)
end)

t.test("Claude background polling: cold start and an expired snapshot refresh both widgets independently", function()
	for _, case in { "stale", "reset" } do
		local deps, pty, _, engine = setup()
		deps.claude_auth[DEFAULT] = deps.claude_auth[DIR]
		pty.startup = '❯ Try "edit a file"'
		pty.outputs[""] = (string.gsub(QUOTAS, "100%%used", "30%%used", 1))
		if case == "reset" then
			write_snapshot(deps, FILE, NOW - 1, 78, NOW)
		end

		engine:refresh("due")
		for _ = 1, 4 do
			next_timer(deps)
		end
		t.eq(pty.profiles, { DIR, "" }, case)
		local f = format.new(NOW, deps.localtime)
		t.eq(widgets.view(engine.payload, "synergy", f).text, "Synergy 0%", case)
		t.eq(widgets.view(engine.payload, "other", f).text, "Other 45%", case)
		for _, account in engine.payload.accounts do
			t.eq(account.limits.reading_source, "claude-usage", case)
			t.eq(account.limits.fetched_at, util.iso_utc(NOW), case)
		end

		fake.set_now(deps, NOW + 60)
		engine:refresh("due")
		t.eq(pty.calls, 2, "visible readings don't need another usage probe")
		fake.check(deps)
	end
end)

t.test("Claude /usage: a missing session reset no longer stalls Synergy or the other widget", function()
	local deps, pty, store, engine = setup()
	deps.claude_auth[DEFAULT] = deps.claude_auth[DIR]
	pty.startup = '❯ Try "edit a file"'
	pty.outputs[DIR] = NO_SESSION_RESET
	pty.outputs[""] = "Current week\r\n45% left\r\nResets Jan 4 at 10am (UTC)"
	engine:refresh("due")
	for _ = 1, 4 do
		next_timer(deps)
	end
	t.falsy(engine.refreshing, "finish on the rendered values, not the deadline")
	t.eq(fake.pending_timers(deps), 0)
	local f = format.new(NOW, deps.localtime)
	t.eq(widgets.view(engine.payload, "synergy", f).text, "Synergy 0%")
	t.eq(widgets.view(engine.payload, "other", f).text, "Other 45%")
	local limits = engine.payload.accounts[1].limits
	t.eq(limits.state, "ok")
	t.eq(limits.reading_source, "claude-usage")
	t.eq(limits.windows[1].remaining_pct, 88)
	t.eq(limits.windows[1].reset_at, nil)
	t.eq(engine.payload.summary.next_reset.kind, "week")
	t.eq(store.saved().sources["synergy:limits"].windows[2].used_pct, 100)

	fake.set_now(deps, NOW + 60)
	engine:refresh("due")
	t.eq(pty.profiles, { DIR, "" }, "no extra probe while the reading is fresh")
	engine:refresh("usage", "synergy")
	next_timer(deps)
	next_timer(deps)
	t.falsy(engine.refreshing)
	t.eq(engine.payload.accounts[1].limits.fetched_at, util.iso_utc(NOW + 60))
	t.eq(pty.profiles, { DIR, "", DIR })
	fake.check(deps)
end)

t.test("Claude background polling: a failed usage attempt survives reload and doesn't delay another profile", function()
	local deps, pty, store, engine = setup()
	write_snapshot(deps, FILE, NOW - 240, 78)
	write_snapshot(deps, OTHER_FILE, NOW - 180, 95)
	deps.claude_auth[DEFAULT] = deps.claude_auth[DIR]
	pty.startup = '❯ Try "edit a file"'
	pty.outputs[DIR] = QUOTAS .. "\r\nRefreshing usage…"

	engine:refresh("due")
	fake.set_now(deps, NOW + 60)
	engine:refresh("due")
	for _ = 1, 3 do
		next_timer(deps)
	end
	local limits = engine.payload.accounts[1].limits
	t.eq(limits.state, "timeout")
	t.eq(limits.fetched_at, util.iso_utc(NOW - 240), "the failed probe cannot replace the last observation")
	t.eq(widgets.view(engine.payload, "synergy", format.new(deps.now(), deps.localtime)).value, nil)
	t.eq(pty.profiles, { DIR })

	fake.set_now(deps, NOW + 120)
	local restarted = engine_mod.Engine.new(deps, store)
	restarted:refresh("due")
	for _ = 1, 2 do
		next_timer(deps)
	end
	t.eq(pty.profiles, { DIR, "" }, "the failure cooldown survives reload and applies only to Synergy")
	t.eq(restarted.payload.accounts[2].limits.reading_source, "claude-usage")

	-- A status-line update can still arrive during the cooldown. Its own
	-- poll time must not delay the next /usage once that reading resets.
	write_snapshot(deps, FILE, NOW + 150, 62, NOW + 240)
	fake.set_now(deps, NOW + 180)
	restarted:refresh("due")
	t.eq(restarted.payload.accounts[1].limits.windows[1].remaining_pct, 38)
	fake.set_now(deps, NOW + 300)
	restarted:refresh("due")
	t.eq(pty.profiles, { DIR, "" })
	t.eq(widgets.view(restarted.payload, "synergy", format.new(deps.now(), deps.localtime)).value, nil)

	pty.outputs[DIR] = nil
	fake.set_now(deps, NOW + 360)
	restarted:refresh("due")
	for _ = 1, 2 do
		next_timer(deps)
	end
	t.eq(pty.profiles, { DIR, "", DIR }, "retry the failed profile at its own interval")
	t.eq(restarted.payload.accounts[1].limits.reading_source, "claude-usage")
	t.eq(restarted.payload.accounts[1].limits.fetched_at, util.iso_utc(NOW + 360))
	fake.check(deps)
end)

t.test("Claude background polling: an early snapshot is not published when login verification fails", function()
	local deps, pty, _, engine = setup(nil, 240)
	write_snapshot(deps, FILE, NOW - 10, 78)
	engine:refresh("due")
	write_snapshot(deps, FILE, NOW + 30, 62)
	local auth = deps.claude_auth[DIR]
	deps.claude_auth[DIR] = { status = 127 }
	fake.set_now(deps, NOW + 60)
	engine:refresh("due")
	local limits = engine.payload.accounts[1].limits
	t.eq(limits.reason, "claude-auth-unavailable")
	t.eq(limits.fetched_at, util.iso_utc(NOW - 10))
	t.eq(limits.windows[1].remaining_pct, 22)

	deps.claude_auth[DIR] = auth
	fake.set_now(deps, NOW + 120)
	engine:refresh("due")
	t.eq(engine.payload.accounts[1].limits, limits, "retry the unchanged input at the regular interval")

	fake.set_now(deps, NOW + 300)
	engine:refresh("due")
	t.eq(engine.payload.accounts[1].limits.fetched_at, util.iso_utc(NOW + 30))
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 38)
	t.eq(pty.calls, 0)
	fake.check(deps)
end)

t.test("Claude /usage: targeted manual refresh works immediately after a snapshot poll", function()
	local deps, pty, store, engine = setup()
	write_snapshot(deps, FILE, NOW - 30, 78)
	engine:refresh("due")
	t.eq(pty.calls, 0, "the current snapshot doesn't need /usage")
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 22)
	engine:refresh("usage", "synergy")
	for _ = 1, 4 do
		next_timer(deps)
	end
	t.eq(pty.controls, { "up\n", "enter\n", "usage\n", "quit\n" })
	t.eq(pty.profiles, { DIR })
	local reading = engine.payload.accounts[1].limits
	t.eq(reading.reading_source, "claude-usage")
	t.eq(reading.windows[1].remaining_pct, 0)
	t.eq(reading.fetched_at, util.iso_utc(NOW))
	t.eq(reading.windows[2].remaining_pct, 45)
	t.eq(engine.payload.summary.tightest.remaining_pct, 0)
	t.eq(store.saved().sources["synergy:limits"].windows[1].used_pct, 100)
	t.eq(string.find(store.text, DIR, 1, true), nil, "the cache holds no profile path")

	fake.set_now(deps, NOW + 29)
	engine:refresh("usage", "synergy")
	t.eq(pty.calls, 1, "repeat manual reads still obey the floor")
	fake.set_now(deps, NOW + 30)
	engine:refresh("force")
	t.eq(engine.payload.accounts[1].limits.fetched_at, util.iso_utc(NOW))
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 0, "older snapshots cannot replace the manual read")

	deps.files[FILE] = deps.encode_json({
		schema = 1, observed_at = NOW + 60,
		five_hour = { used_percentage = 94, resets_at = NOW + 1800 },
	}, false)
	fake.set_now(deps, NOW + 60)
	engine:refresh("due")
	t.eq(engine.payload.accounts[1].limits.reading_source, nil)
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 6, "a new snapshot replaces the manual read on the next background check")
	t.eq(pty.calls, 1)
	fake.check(deps)
end)

t.test("Claude on panel open: stale, elapsed and missing readings launch /usage once", function()
	for _, case in { "stale", "elapsed", "missing" } do
		local deps, pty, _, engine = setup()
		if case == "elapsed" then
			deps.files[FILE] = deps.encode_json({
				schema = 1, observed_at = NOW - 1,
				five_hour = { used_percentage = 78, resets_at = NOW },
				seven_day = { used_percentage = 55, resets_at = NOW + 86400 },
			}, false)
		elseif case == "missing" then
			deps.files[FILE] = nil
		end
		engine:refresh("force")
		engine:refresh("panel")
		t.truthy(engine.refreshing, case)
		engine:refresh("panel")
		for _ = 1, 4 do
			next_timer(deps)
		end
		local reading = engine.payload.accounts[1].limits
		t.eq(pty.calls, 1, case)
		t.eq(reading.reading_source, "claude-usage", case)
		t.eq(reading.windows[1].remaining_pct, 0, case)
		t.falsy(engine.refreshing, case)
		fake.set_now(deps, NOW + 30)
		engine:refresh("panel")
		t.eq(pty.calls, 1, "reopening with fresh data doesn't relaunch Claude")
	end
end)

t.test("Claude on panel open: a queued open uses a newer local snapshot before launching the CLI", function()
	local deps, pty, _, engine = setup()
	local auth = deps.claude_auth[DIR]
	deps.claude_auth[DIR] = fake.HANG
	engine:refresh("force")
	t.truthy(engine.refreshing)
	engine:refresh("panel")
	deps.files[FILE] = deps.encode_json({
		schema = 1, observed_at = NOW - 1,
		five_hour = { used_percentage = 62, resets_at = NOW + 1800 },
	}, false)
	deps.claude_auth[DIR] = auth
	fake.release(deps, 1, auth)
	t.falsy(engine.refreshing)
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 38)
	t.eq(pty.calls, 0)
end)

t.test("Claude on panel open: an incomplete dialog times out and leaves the last reading historical", function()
	local deps, pty, _, engine = setup()
	engine:refresh("force")
	pty.output = QUOTAS .. "\r\nRefreshing usage…"
	engine:refresh("panel")
	for _ = 1, 5 do
		next_timer(deps)
	end
	local limits = engine.payload.accounts[1].limits
	t.falsy(engine.refreshing)
	t.eq(limits.state, "timeout")
	t.eq(limits.reason, "claude-usage-timeout")
	t.eq(limits.fetched_at, util.iso_utc(NOW - 360))
	t.eq(limits.windows[1].remaining_pct, 22)
	t.eq(engine.payload.summary.tightest, nil, "last reading is not shown as current")
	t.eq(pty.controls[#pty.controls], "quit\n")
end)

t.test("Claude /usage: distinguish a login timeout from a missing terminal prompt", function()
	local deps, pty, _, engine = setup()
	local auth = deps.claude_auth[DIR]
	deps.claude_auth[DIR] = { timed_out = true }
	engine:refresh("usage", "synergy")
	t.eq(engine.payload.accounts[1].limits.reason, "claude-auth-timeout")
	t.eq(pty.calls, 0)

	deps.claude_auth[DIR] = auth
	pty.startup = "Loading…"
	fake.set_now(deps, NOW + 30)
	engine:refresh("usage", "synergy")
	next_timer(deps)
	next_timer(deps)
	t.eq(engine.payload.accounts[1].limits.reason, "claude-startup-timeout")
	t.eq(pty.controls, { "quit\n" })
	fake.check(deps)
end)

t.test("Claude /usage: the implicit profile starts like plain Claude even with an inherited override", function()
	local deps, pty, _, engine = setup(true)
	pty.startup = '❯ Try "edit a file"'
	engine:refresh("usage", "synergy")
	for _ = 1, 2 do
		next_timer(deps)
	end
	t.eq(deps.calls.run[1].argv, { "env", "-u", "CLAUDE_CONFIG_DIR", "claude", "auth", "status" })
	t.eq(pty.profiles, { "" })
	t.eq(pty.controls, { "usage\n", "quit\n" })
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 0)
end)

t.test("Claude /usage: a theme chooser never receives the usage command", function()
	local deps, pty, _, engine = setup()
	pty.startup = "Choose the text style\r\n❯ Dark mode (colorblind-friendly)"
	engine:refresh("usage", "synergy")
	next_timer(deps)
	t.eq(pty.controls, { "quit\n" })
	t.eq(engine.payload.accounts[1].limits.reason, "claude-usage-setup")
end)

t.test("Claude /usage: an API-key login is rejected before opening a terminal", function()
	local deps, pty, _, engine = setup()
	deps.claude_auth[DIR].stdout = '{"loggedIn":true,"authMethod":"api_key"}'
	engine:refresh("usage", "synergy")
	t.eq(pty.calls, 0)
	t.eq(engine.payload.accounts[1].limits.reason, "claude-usage-login")
	t.eq(engine.payload.accounts[1].limits.fetched_at, nil)
end)

t.test("Claude /usage: a weekly reset in the next year carries the year", function()
	local now = util.parse_iso("2026-12-28T08:05:00Z") :: number
	t.eq(read_terminal(table.concat({
		"Current session · 2x", "0% used", "",
		"Current week (all models) · 2x", "0% used", "Resets Jan 1, 2027 at 9am (UTC) · day 3 of 7",
		"Up to 2x usage until Jan 3, 4pm PT · Terms apply: clau.de/2x-terms", "",
		"Current week (Fable)", "0% used", "Resets Jan 1, 2027 at 9am (UTC)",
	}, "\r\n"), now), {
		{ kind = "session", used_pct = 0 },
		{ kind = "week", used_pct = 0, reset_at = "2027-01-01T09:00:00Z" },
	})
	for _, reset in { "Jan 1, 2026 at 9am", "Jan 1, 2028 at 9am", "Jan 1, 27 at 9am" } do
		t.eq(read_terminal("Current week\r\n0% used\r\nResets " .. reset .. " (UTC)", now), nil, reset)
	end
end)

t.test("Claude on panel open: a weekly reset in the next year is read before the deadline", function()
	local deps, pty, _, engine = setup()
	pty.startup = '❯ Try "edit a file"'
	pty.output = (string.gsub(QUOTAS, "Jan (%d) at", "Jan %1, 2027 at"))
	engine:refresh("panel")
	next_timer(deps)
	next_timer(deps)
	t.falsy(engine.refreshing, "finish on the rendered values, not the deadline")
	t.eq(fake.pending_timers(deps), 0)
	local limits = engine.payload.accounts[1].limits
	t.eq(limits.state, "ok")
	t.eq(limits.windows[2].reset_at, "2027-01-03T09:00:00Z")
	t.eq(widgets.view(engine.payload, "synergy", format.new(NOW, deps.localtime)).text, "Synergy 0%")
	fake.check(deps)
end)

t.test("Claude on panel open: a finished account is shown while another one is still being read", function()
	for _, case in { "status line", "/usage" } do
		local deps, pty, store, engine = setup()
		deps.claude_auth[DEFAULT] = deps.claude_auth[DIR]
		pty.startup = '❯ Try "edit a file"'
		pty.outputs[DIR] = QUOTAS .. "\r\nRefreshing usage…"
		if case == "status line" then
			write_snapshot(deps, OTHER_FILE, NOW - 10, 0)
		else
			pty.outputs[""] = (string.gsub(QUOTAS, "100%%used", "0%%used", 1))
		end
		local published = 0
		engine:on_change(function()
			published += 1
		end)
		engine:refresh("panel")
		if case == "/usage" then
			for _ = 1, 4 do
				next_timer(deps)
			end
		end

		t.truthy(engine.refreshing, case)
		t.eq(engine.refreshing_limits, { synergy = true }, case)
		t.eq(published, 2, case)
		t.eq(engine.payload.accounts[1].limits.windows, {}, "an unchecked login stays hidden")
		local other = engine.payload.accounts[2].limits
		t.eq(other.state, "ok", case)
		t.eq(other.windows[1].remaining_pct, 100, case)
		t.eq(store.saves, 0, "the cache is saved once, when the refresh ends")

		while engine.refreshing do
			next_timer(deps)
		end
		t.eq(engine.refreshing_limits, nil, case)
		t.eq(engine.payload.accounts[1].limits.reason, "claude-usage-timeout", case)
		t.eq(engine.payload.accounts[2].limits, other, case)
		t.eq(store.saves, 1, case)
		local saved = store.saved().sources["other:limits"]
		t.eq(saved.state, "ok", case)
		t.eq(saved.manual_attempted_at, if case == "/usage" then util.iso_utc(NOW) else nil, case)
		fake.check(deps)
	end
end)

t.test("Claude on panel open: a queued login check hides an in-flight reading from the previous login", function()
	for _, case in { "cold", "cached" } do
		local deps, pty, _, engine = setup(nil, 60)
		deps.claude_auth[DEFAULT] = {
			status = 0,
			stdout = '{"loggedIn":true,"authMethod":"claude.ai","email":"before@example.test"}',
		}
		write_snapshot(deps, OTHER_FILE, NOW - 300, 20)
		if case == "cached" then
			fake.set_now(deps, NOW - 60)
			engine:refresh("force")
			t.eq(engine.payload.accounts[2].limits.windows[1].remaining_pct, 80)
			fake.set_now(deps, NOW)
		end
		pty.startup = '❯ Try "edit a file"'
		pty.outputs[DIR] = QUOTAS .. "\r\nRefreshing usage…"
		engine:refresh("due")
		t.eq(pty.profiles, { DIR, "" }, "both PTYs start after the initial login checks")

		local published = {}
		engine:on_change(function()
			table.insert(published, engine.payload.accounts[2].limits.windows)
		end)
		engine:refresh("panel")
		deps.claude_auth[DEFAULT] = fake.HANG
		for _ = 1, 4 do
			next_timer(deps)
		end
		t.eq(pty.controls, { "usage\n", "usage\n", "quit\n" }, "the default profile finishes first")
		t.truthy(engine.refreshing, case)
		t.eq(engine.refreshing_limits, { synergy = true, other = true }, case)

		next_timer(deps)
		t.eq(#deps.hung, 1, "the panel is waiting for the new login check")
		for _, windows in published do
			t.eq(windows, {}, case .. ": no publication before the new login check may expose old windows")
		end
		fake.release(deps, 1, {
			status = 0,
			stdout = '{"loggedIn":true,"authMethod":"claude.ai","email":"after@example.test"}',
		})
		t.falsy(engine.refreshing, case)
		t.eq(engine.payload.accounts[2].limits.reason, "claude-login-changed", case)
		t.eq(engine.payload.accounts[2].limits.windows, {}, case)
		fake.check(deps)
	end
end)

t.test("Claude on panel open: a shown profile is hidden again until the queued login check", function()
	local deps, pty, _, engine = setup()
	local auth = deps.claude_auth[DIR]
	deps.claude_auth[DEFAULT] = auth
	pty.startup = '❯ Try "edit a file"'
	pty.outputs[DIR] = QUOTAS .. "\r\nRefreshing usage…"
	engine:refresh("due")
	for _ = 1, 4 do
		next_timer(deps)
	end
	local reading = engine.payload.accounts[2].limits
	t.eq(reading.reading_source, "claude-usage")
	t.eq(reading.windows[1].remaining_pct, 0)
	t.eq(engine.refreshing_limits, { synergy = true })

	engine:refresh("panel")
	t.eq(engine.payload.accounts[2].limits.windows, {})
	t.eq(engine.refreshing_limits, { synergy = true, other = true })
	deps.claude_auth[DEFAULT] = fake.HANG
	fake.set_now(deps, NOW + 15)
	next_timer(deps)
	t.eq(engine.payload.accounts[2].limits.windows, {}, "the queued login check hasn't answered yet")
	t.eq(#deps.hung, 1)

	fake.release(deps, 1, auth)
	t.falsy(engine.refreshing)
	t.eq(engine.refreshing_limits, nil)
	t.eq(engine.payload.accounts[2].limits.windows, reading.windows)
	t.eq(engine.payload.accounts[2].limits.fetched_at, reading.fetched_at)
	t.eq(pty.profiles, { DIR, "" }, "rechecking the login inside the cooldown doesn't relaunch either profile")
	fake.check(deps)
end)

t.test("Claude on panel open: an auth timeout is published without a queued panel open", function()
	local deps, pty, _, engine = setup()
	deps.claude_auth[DIR] = { timed_out = true }
	engine:refresh("panel")
	t.falsy(engine.refreshing)
	local limits = engine.payload.accounts[1].limits
	t.eq(limits.state, "timeout")
	t.eq(limits.reason, "claude-auth-timeout")
	t.eq(pty.calls, 0)
	fake.check(deps)
end)
