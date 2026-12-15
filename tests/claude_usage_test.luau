-- The PTY is faked. No CLI, Keychain or network calls are made by these tests.
local fake = require("./support/fake")
local t = require("./support/t")
local engine_mod = require("../lib/engine")
local screen = require("../lib/usage_screen")
local usage = require("../lib/sources/claude_usage")
local util = require("../lib/util")

local NOW = util.parse_iso("2026-12-31T23:50:00Z") :: number
local DIR = "/home/test/synergy"
local FILE = DIR .. "/ai-limits-status.json"
local QUOTAS = table.concat({
	"Current session", "████████ 100%used", "Resets 12:20am (UTC) · 4h 30m of 5h", "",
	"Current week (all models)", "████ 55% used", "Resets Jan 3 at 9am (UTC) · day 5 of 7", "",
	"Current week (Fable)", "████ 27% used", "Resets Jan 4 at 10am (UTC)",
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

local function setup(default_profile: boolean?)
	local dir = if default_profile then "/home/test/.claude" else DIR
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
	})
	deps.files[dir .. "/ai-limits-status.json"] = deps.encode_json({
		schema = 1,
		observed_at = NOW - 360,
		five_hour = { used_percentage = 78, resets_at = NOW + 1800 },
	}, false)
	local pty = {
		calls = 0,
		controls = {} :: { string },
		startup = "Quick safety check:\r\n  Yes, I trust this folder\r\n❯ No, exit",
		output = QUOTAS,
	}
	deps.spawn = function(argv, opts)
		t.eq(argv, { "/usr/bin/expect", "-N", "-n", "scripts/claude-usage.exp" })
		t.eq(opts.env.CLAUDE_CONFIG_DIR, if default_profile then "" else DIR)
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
					opts.stdout(pty.output)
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

t.test("Claude /usage: incomplete, refreshing and erased values cannot become readings", function()
	t.eq(read_terminal(QUOTAS .. "\r\nRefreshing usage…"), nil)
	t.eq(read_terminal(QUOTAS .. "\r\nFailed to load usage"), nil)
	t.eq(read_terminal(QUOTAS .. "\27[H\27[2JLoading usage…"), nil)
	t.eq(read_terminal("Current session\r\n101% used\r\nResets 12:20am (UTC)"), nil)
	t.eq(read_terminal("Current session\r\n100% used"), nil)
	local windows = read_terminal(QUOTAS .. "\27[2;1H\27[2K80% used")
	t.eq(windows[1].used_pct, 80, "a redraw replaces the earlier value")
end)

t.test("Claude /usage: targeted manual refresh works immediately after a snapshot poll", function()
	local deps, pty, store, engine = setup()
	engine:refresh("due")
	t.eq(pty.calls, 0, "automatic polling never opens the CLI")
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 22)
	engine:refresh("usage", "synergy")
	for _ = 1, 4 do
		next_timer(deps)
	end
	t.eq(pty.controls, { "up\n", "enter\n", "usage\n", "quit\n" })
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
	engine:refresh("force")
	t.eq(engine.payload.accounts[1].limits.reading_source, nil)
	t.eq(engine.payload.accounts[1].limits.windows[1].remaining_pct, 6, "a newer status line reading resumes normal polling")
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
		engine:refresh("due")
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
	engine:refresh("due")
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
	engine:refresh("due")
	pty.output = QUOTAS .. "\r\nRefreshing usage…"
	engine:refresh("panel")
	for _ = 1, 5 do
		next_timer(deps)
	end
	local limits = engine.payload.accounts[1].limits
	t.falsy(engine.refreshing)
	t.eq(limits.state, "timeout")
	t.eq(limits.fetched_at, util.iso_utc(NOW - 360))
	t.eq(limits.windows[1].remaining_pct, 22)
	t.eq(engine.payload.summary.tightest, nil, "last reading is not shown as current")
	t.eq(pty.controls[#pty.controls], "quit\n")
end)

t.test("Claude /usage: the implicit profile starts like plain Claude even with an inherited override", function()
	local deps, pty, _, engine = setup(true)
	pty.startup = '❯ Try "edit a file"'
	engine:refresh("usage", "synergy")
	for _ = 1, 2 do
		next_timer(deps)
	end
	t.eq(deps.calls.run[1].argv, { "env", "-u", "CLAUDE_CONFIG_DIR", "claude", "auth", "status" })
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
