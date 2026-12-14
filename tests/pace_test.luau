-- lib/pace.luau: how far a window or a credit cycle has run and where its
-- use leads at the same rate.

local t = require("./support/t")
local format = require("../lib/format")
local pace = require("../lib/pace")
local util = require("../lib/util")

local NOW = util.parse_iso("2026-11-02T13:49:00Z") :: number
-- The golden Claude week resets Wed Nov 4 17:59, so it opened Oct 28 17:59:
-- 417000 s (4 d 19 h 50 min) of its 604800 s have gone.
local WEEK_RESET = "2026-11-04T17:59:00Z"
local WEEK_GONE = 417000 / 604800

local function close(actual: number?, expected: number, label: string)
	t.truthy(actual ~= nil and math.abs(actual - expected) < 1e-9, label .. ": got " .. tostring(actual))
end

t.test("pace: window lengths", function()
	t.eq(pace.duration({ kind = "session" }), 5 * 3600)
	t.eq(pace.duration({ kind = "week" }), 7 * 86400)
	t.eq(pace.duration({ kind = "window", seconds = 7200 }), 7200)
	t.eq(pace.duration({ kind = "window" }), nil, "a window without seconds")
	t.eq(pace.duration({ kind = "window", seconds = 0 }), nil, "zero seconds")
end)

t.test("pace: a window used faster than its time runs out before its reset", function()
	local p = pace.window({ kind = "week", used_pct = 89, reset_at = WEEK_RESET }, NOW) :: pace.Pace
	close(p.elapsed, WEEK_GONE, "elapsed")
	close(p.used, 0.89, "used")
	t.eq(p.start, (util.parse_iso(WEEK_RESET) :: number) - 604800)
	close(p.runs_out, p.start + 417000 / 0.89, "runs out at the rate since the window opened")
	t.eq(p.at_reset, nil)
	t.eq(format.approx((p.runs_out :: number) - NOW), "14 h")

	local codex = pace.window({ kind = "week", used_pct = 22, reset_at = "2026-11-08T11:50:00Z" }, NOW) :: pace.Pace
	t.eq(format.approx((codex.runs_out :: number) - NOW), "3 d 20 h")
end)

t.test("pace: a window used slower than its time ends with some left", function()
	local p = pace.window({ kind = "week", used_pct = 1, reset_at = WEEK_RESET }, NOW) :: pace.Pace
	t.eq(p.runs_out, nil)
	close(p.at_reset, 0.01 / WEEK_GONE, "the share used at reset")
	t.eq(math.round((1 - (p.at_reset :: number)) * 100), 99)
	-- Half of a session gone (it resets 2.5 h from now) and half of it used.
	local even = pace.window({ kind = "session", used_pct = 50, reset_at = "2026-11-02T16:19:00Z" }, NOW) :: pace.Pace
	t.eq(even.elapsed, 0.5)
	t.eq(even.runs_out, nil, "even use lasts exactly to the reset")
	t.eq(even.at_reset, 1)
end)

t.test("pace: no projection too early, unused, used up or past the reset", function()
	-- A session that opened a minute ago: 1/300 of it gone.
	local early = pace.window({ kind = "session", used_pct = 30, reset_at = "2026-11-02T18:48:00Z" }, NOW) :: pace.Pace
	close(early.elapsed, 60 / 18000, "elapsed")
	t.eq(early.runs_out, nil)
	t.eq(early.at_reset, nil)
	local unused = pace.window({ kind = "week", used_pct = 0, reset_at = WEEK_RESET }, NOW) :: pace.Pace
	t.eq(unused.runs_out, nil)
	t.eq(unused.at_reset, nil)
	local spent = pace.window({ kind = "week", used_pct = 104, reset_at = WEEK_RESET }, NOW) :: pace.Pace
	t.eq(spent.used, 1, "clamped")
	t.eq(spent.runs_out, nil)
	t.eq(spent.at_reset, nil)
	local over = pace.window({ kind = "session", used_pct = 50, reset_at = "2026-11-02T13:00:00Z" }, NOW) :: pace.Pace
	t.eq(over.elapsed, 1, "a window past its reset has run its time")
	t.eq(over.runs_out, nil)
	t.eq(over.at_reset, nil)
end)

t.test("pace: a window without a length, reset or percentage has none", function()
	t.eq(pace.window({ kind = "window", used_pct = 10, reset_at = WEEK_RESET }, NOW), nil)
	t.eq(pace.window({ kind = "week", used_pct = 10 }, NOW), nil)
	t.eq(pace.window({ kind = "week", used_pct = 10, reset_at = "soon" }, NOW), nil)
	t.eq(pace.window({ kind = "week", reset_at = WEEK_RESET }, NOW), nil)
end)

t.test("pace: the share of a credit cycle gone", function()
	local gone = pace.cycle({ cycle_start = "2026-10-10T00:00:00Z", cycle_end = "2026-11-10T00:00:00Z" }, NOW)
	close(gone, 2036940 / 2678400, "23 d 13 h 49 min of 31 d")
	t.eq(pace.cycle({ cycle_start = "2026-11-10T00:00:00Z", cycle_end = "2026-12-10T00:00:00Z" }, NOW), 0, "not begun")
	t.eq(pace.cycle({ cycle_end = "2026-11-10T00:00:00Z" }, NOW), nil, "no start")
	t.eq(pace.cycle({ cycle_start = "2026-11-10T00:00:00Z", cycle_end = "2026-11-10T00:00:00Z" }, NOW), nil, "empty")
end)
