-- lib/history.luau: the readings behind the trend charts, as tern.kv keeps
-- them, and the series a chart draws from them.

local t = require("./support/t")
local history = require("../lib/history")
local util = require("../lib/util")

local WEEK_RESET = "2026-11-04T17:59:00Z"
local R = util.parse_iso(WEEK_RESET) :: number
local S = R - 604800
local STEP = 604800 / history.SLOTS

local function account(id: string, fetched: number?, windows: { any }, state: string?): any
	return {
		id = id,
		vendor = "claude",
		label = id,
		credits = { state = "not-configured" },
		limits = {
			state = state or "ok",
			fetched_at = if fetched ~= nil then util.iso_utc(fetched) else nil,
			windows = windows,
		},
	}
end

local function week(used: number, reset: number?, model: string?): any
	return {
		kind = "week",
		model = model,
		used_pct = used,
		remaining_pct = 100 - used,
		reset_at = util.iso_utc(reset or R),
	}
end

local function record(h: history.History, accounts: { any }, now: number): boolean
	return history.record(h, { accounts = accounts }, now)
end

local function balance(fetched: number?, usd: number?, state: string?): any
	return {
		id = "openrouter",
		vendor = "openrouter",
		state = state or "ok",
		fetched_at = if fetched ~= nil then util.iso_utc(fetched) else nil,
		balance_usd = usd,
	}
end

-- A moment on a 2-hour slot boundary.
local B = 7200 * 249000

t.test("history: the main window is the plain week, else a week, else the longest", function()
	local session = { kind = "session", used_pct = 5 }
	local fable = { kind = "week", model = "Fable", used_pct = 1 }
	local plain = { kind = "week", used_pct = 40 }
	t.eq(history.primary({ session, fable, plain }), plain)
	t.eq(history.primary({ session, fable }), fable)
	t.eq(history.primary({ { kind = "window", seconds = 7200 }, session }), session)
	t.eq(history.primary({ { kind = "window" } }), nil, "no window with a length")
	t.eq(history.primary({}), nil)
end)

t.test("history: one reading per slot, the newest kept", function()
	local h = history.empty()
	local t1 = S + 10 * STEP + 60
	local session = { kind = "session", used_pct = 5, reset_at = util.iso_utc(t1 + 3600) }
	t.eq(record(h, { account("claude", t1, { session, week(40) }) }, t1), true)
	local track = h.tracks.claude
	t.eq(track.kind, "week")
	t.eq(track.model, nil)
	t.eq(track.reset, R)
	t.eq(track.duration, 604800)
	t.eq(track.points, { { t = t1, v = 40 } })
	t.eq(record(h, { account("claude", t1, { week(40) }) }, t1 + 60), false, "the same reading again")

	local t2 = t1 + 300
	t.eq(record(h, { account("claude", t2, { week(41) }) }, t2), true)
	t.eq(track.points, { { t = t2, v = 41 } }, "a reading in the same slot replaces it")
	local t3 = S + 12 * STEP + 5
	t.eq(record(h, { account("claude", t3, { week(45) }) }, t3), true)
	t.eq(track.points, { { t = t2, v = 41 }, { t = t3, v = 45 } }, "a later slot adds one")
	t.eq(record(h, { account("claude", t1, { week(40) }) }, t3), false, "an older reading is ignored")
	t.eq(record(h, { account("claude", t3 + 60, { week(130) }) }, t3 + 60), true)
	t.eq(track.points[2], { t = t3 + 60, v = 100 }, "clamped to 100")
end)

t.test("history: a new window or another main window starts a new track", function()
	local h = history.empty()
	local t1 = S + 50 * STEP
	record(h, { account("claude", t1, { week(40) }) }, t1)
	record(h, { account("claude", t1 + STEP, { week(41, R + 3) }) }, t1 + STEP)
	t.eq(h.tracks.claude.reset, R + 3, "a reset that drifts by seconds is the same window")
	t.eq(#h.tracks.claude.points, 2)

	local t2 = R + 100
	t.eq(record(h, { account("claude", t2, { week(2, R + 604800) }) }, t2), true)
	t.eq(h.tracks.claude.reset, R + 604800)
	t.eq(h.tracks.claude.points, { { t = t2, v = 2 } }, "the next week")

	t.eq(record(h, { account("claude", t2 + 60, { week(3, R + 604800, "Fable") }) }, t2 + 60), true)
	t.eq(h.tracks.claude.model, "Fable")
	t.eq(#h.tracks.claude.points, 1, "a week of one model is another window")
end)

t.test("history: an unused window that opens anew at every reading is drawn from its start", function()
	local h = history.empty()
	for i = 0, 40 do
		local at = S + i * 300
		-- The vendor's clock runs behind on odd readings, ahead on even ones.
		local start = at + (if i % 2 == 0 then 2 else -2)
		t.eq(record(h, { account("google", at, { week(0, start + 604800) }) }, at), true, "reading " .. i)
		t.eq(h.tracks.google.points, { { t = math.max(at, start), v = 0 } }, "reading " .. i)
		local s = history.series(h, "google", week(0, start + 604800), at) :: history.Series
		t.eq({ s.start, s.last, s.values[1] }, { start, 1, 100 })
	end

	-- First use: the window stays put and its readings add up.
	local opened = S + 41 * 300
	record(h, { account("google", opened + 60, { week(3, opened + 604800) }) }, opened + 60)
	record(h, { account("google", opened + 3 * STEP, { week(9, opened + 604800) }) }, opened + 3 * STEP)
	local s = history.series(h, "google", week(9, opened + 604800), opened + 3 * STEP) :: history.Series
	t.eq({ s.start, s.last, s.values[4] }, { opened, 4, 91 })

	-- A light user's fixed window keeps its readings at 0%.
	local light = history.empty()
	for i = 1, 3 do
		record(light, { account("codex", S + i * STEP, { week(0, R + i) }) }, S + i * STEP)
	end
	t.eq(#light.tracks.codex.points, 3)
	t.eq(
		record(history.empty(), { account("google", S - STEP - 1, { week(0) }) }, S),
		false,
		"a reading from well before the window"
	)
end)

t.test("history: only valid accounts with a fresh reading of their window count", function()
	local h = history.empty()
	local t1 = S + 50 * STEP
	local invalid = account("broken", t1, { week(10) })
	invalid.credits = nil
	t.eq(
		record(h, {
			account("expired", t1, { week(10) }, "not-logged-in"),
			invalid,
			account("unread", nil, { week(10) }),
			account("early", S - 60, { week(10) }),
			account("late", R + 60, { week(10) }),
			account("none", t1, {}),
			account("no-reset", t1, { { kind = "week", used_pct = 10 } }),
		}, t1),
		false
	)
	t.eq(h.tracks, {})
	t.eq(record(h, { account("idle", t1, { week(10) }, "no-session") }, t1), true, "no session still reads the week")
	t.eq(record(history.empty(), { account("claude", t1, { week(10) }) }, R + 604801), false, "a window long over")
end)

t.test("history: a track goes once its window has been over for as long again", function()
	local h = history.empty()
	record(h, { account("claude", S + STEP, { week(10) }) }, S + STEP)
	t.eq(record(h, {}, R + 604800), false, "kept through the following window")
	t.truthy(h.tracks.claude ~= nil)
	t.eq(record(h, {}, R + 604801), true)
	t.eq(h.tracks.claude, nil)
end)

t.test("history: what tern.kv held is checked and copied element by element", function()
	local function tagged(list: { any }): { any }
		return setmetatable(list, { __metatable = "json array" })
	end
	local points = tagged({
		{ t = S + 10, v = 10 },
		{ t = S + 5, v = 5 },
		{ t = S + 20, v = 120 },
		{ t = "soon", v = 1 },
		"junk",
	})
	local h = history.safe({
		schema = 1,
		tracks = {
			claude = { kind = "week", model = "", reset = R, duration = 604800, points = points },
			month = { kind = "month", reset = R, duration = 1, points = {} },
			flat = { kind = "week", reset = R, duration = 0, points = {} },
			undated = { kind = "week", duration = 604800, points = {} },
		},
	})
	t.eq(h.tracks.claude, {
		kind = "week",
		model = nil,
		reset = R,
		duration = 604800,
		points = { { t = S + 10, v = 10 }, { t = S + 20, v = 100 } },
	}, "out-of-order and broken readings dropped, percentages clamped")
	t.eq(h.tracks.month, nil)
	t.eq(h.tracks.flat, nil)
	t.eq(h.tracks.undated, nil)
	local balances = history.safe({
		schema = 1,
		balances = { openrouter = tagged({ { t = 5, v = -2 }, { t = 4, v = 1 } }), empty = {} },
	}).balances
	t.eq(balances, { openrouter = { { t = 5, v = -2 } } }, "a balance may be negative; an empty one is dropped")
	t.eq(history.safe({ schema = 2, tracks = {} }), history.empty(), "another schema")
	t.eq(history.safe("history"), history.empty())
	t.eq(history.safe({ schema = 1 }), history.empty())

	local many = {}
	for i = 1, 100 do
		table.insert(many, { t = S + i, v = i % 100 })
	end
	local capped = history.safe({ schema = 1, tracks = { a = { kind = "week", reset = R, duration = 604800, points = many } } })
	t.eq(#capped.tracks.a.points, history.SLOTS + 1, "the newest readings")
	t.eq(capped.tracks.a.points[1].t, S + 100 - history.SLOTS)
end)

t.test("history: only charts bound to the current source survive a configuration change", function()
	local now = S + 10 * STEP
	local current = {
		["claude:limits"] = string.rep("a", 64),
		["codex:limits"] = string.rep("b", 64),
		openrouter = string.rep("c", 64),
	}
	local h = history.empty()
	history.reconcile(h, current)
	history.record(h, {
		accounts = { account("claude", now, { week(70) }), account("codex", now, { week(10) }) },
		balances = { balance(now, 15) },
	}, now)
	local restarted = history.safe(h)
	t.falsy(history.reconcile(restarted, current), "unchanged bindings survive restart")
	t.truthy(history.series(restarted, "claude", week(70), now))
	t.truthy(history.balance_series(restarted, "openrouter", now))

	local changed = {
		["claude:limits"] = string.rep("d", 64),
		["codex:limits"] = current["codex:limits"],
		openrouter = string.rep("e", 64),
	}
	t.truthy(history.reconcile(restarted, changed))
	t.eq(history.series(restarted, "claude", week(70), now), nil)
	t.eq(history.balance_series(restarted, "openrouter", now), nil)
	t.truthy(history.series(restarted, "codex", week(10), now), "another credential is unaffected")
	record(restarted, { account("claude", now + STEP, { week(20) }) }, now + STEP)
	t.eq(restarted.tracks.claude.points, { { t = now + STEP, v = 20 } }, "cannot join readings across logins")

	h.bindings = {}
	local legacy = history.safe(h)
	t.truthy(history.reconcile(legacy, current), "unbound legacy charts cannot be attributed")
	t.eq(history.series(legacy, "claude", week(70), now), nil)
	t.eq(history.balance_series(legacy, "openrouter", now), nil)
end)

-- Midnights in the week from Wed, Oct 28 at 17:59, by day of October.
local function midnight(day: number): number
	return (util.parse_iso("2026-10-01T00:00:00Z") :: number) + (day - 1) * 86400
end

local function use(h: history.History, id: string): { [string]: number }
	local days = {}
	for day, pct in history.daily_use(h, id) do
		days[string.sub(util.iso_utc(day * 86400), 6, 10)] = math.round(pct * 100) / 100
	end
	return days
end

t.test("history: limit use is what readings rose by, spread over the UTC days between them", function()
	local h = history.empty()
	for _, reading in {
		{ S + 60, 0 },
		{ midnight(29), 10 },
		{ midnight(31), 30 },
		{ midnight(31) + 43200, 25 },
		{ midnight(31) + 64800, 31 },
		{ midnight(31) + 75600, 4 },
	} do
		record(h, { account("claude", reading[1], { week(reading[2]) }) }, reading[1])
	end
	t.eq(use(h, "claude"), { ["10-29"] = 10, ["10-30"] = 10, ["10-31"] = 10 }, "an early reset counts from nothing; the first day is cut short")

	local late = history.empty()
	record(late, { account("claude", midnight(30) + 3600, { week(50) }) }, midnight(30) + 3600)
	t.eq(use(late, "claude"), {}, "one reading late in the window tells nothing by day")
	record(late, { account("claude", midnight(32), { week(73) }) }, midnight(32))
	t.eq(use(late, "claude"), { ["10-31"] = 11.74 }, "nor does the day that reading came in on")

	local session = history.empty()
	for i = 1, 2 do
		record(session, { account("claude", S + i * 600, { { kind = "session", used_pct = i * 10, reset_at = util.iso_utc(S + 7200) } }) }, S + i * 600)
	end
	t.eq(use(session, "claude"), {}, "a 5-hour window has no days")
	t.eq(use(h, "codex"), {}, "no readings")
end)

t.test("history: the days of finished windows stay for the span of the API spend bars", function()
	local h = history.empty()
	local function read(t_: number, used: number, reset: number)
		record(h, { account("claude", t_, { week(used, reset) }) }, t_)
	end
	read(S + 60, 0, R)
	read(midnight(29), 10, R)
	read(R - 60, 90, R)
	t.eq(h.daily, {}, "a window under way keeps its readings")
	local before = use(h, "claude")
	read(R + 3600, 5, R + 604800)
	t.eq(h.tracks.claude.reset, R + 604800)
	local after = use(h, "claude")
	t.eq(after["10-30"], before["10-30"])
	t.eq(after["11-04"], before["11-04"] + 5, "a day two windows share has the use of both")
	t.eq(use(history.safe(h), "claude"), after, "and a restart keeps it")

	read(R + 7200, 6, R + 604800)
	local other = history.safe(h)
	record(other, { account("claude", R + 7300, { week(1, R + 604800, "Fable") }) }, R + 7300)
	t.eq(use(other, "claude"), {}, "another main window doesn't take over the days")

	t.truthy(history.reconcile(history.safe(h), {}), "nor does another login")
	local moved = history.safe(h)
	history.reconcile(moved, {})
	t.eq(moved.daily, {})

	record(h, {}, R + 1209601)
	t.eq({ h.tracks.claude, use(h, "claude")["11-04"] }, { nil, after["11-04"] + 1 }, "days outlive their window's readings")
	record(h, {}, midnight(34) + history.USE_DAYS * 86400)
	t.eq(use(h, "claude"), { ["11-04"] = after["11-04"] + 1 }, "each day goes once it is too old")
	record(h, {}, midnight(35) + history.USE_DAYS * 86400)
	t.eq(h.daily, {}, "until the last of them is too old")
end)

t.test("history: a series interpolates between readings and ends at now", function()
	local h = history.empty()
	h.tracks.claude = {
		kind = "week",
		reset = R,
		duration = 604800,
		points = { { t = S + STEP, v = 10 }, { t = S + 3 * STEP, v = 30 } },
	}
	local s = history.series(h, "claude", week(30), S + 5 * STEP + 100) :: history.Series
	t.eq(s.start, S)
	t.eq(s.step, STEP)
	t.eq(s.duration, 604800)
	t.eq(s.last, 6, "the point nearest now")
	t.eq(s.values[1], nil, "before the first reading")
	t.eq(s.values[2], 90)
	t.eq(s.values[3], 80, "between two readings")
	t.eq(s.values[4], 70)
	t.eq(s.values[5], 70, "the newest reading holds until now")
	t.eq(s.values[6], 70)
	t.eq(s.values[7], nil, "ahead of now")

	local between = history.series(h, "claude", week(30), S + 3 * STEP + 1000) :: history.Series
	t.eq(between.last, 4)
	t.eq(between.values[4], 70)
	t.eq(history.series(h, "claude", week(30, R + 604800), R + 100), nil, "another window")
	t.eq(history.series(h, "codex", week(30), S + STEP), nil, "no track")
	h.tracks.claude.points = {}
	t.eq(history.series(h, "claude", week(30), S + STEP), nil, "no reading")
end)

t.test("history: a balance keeps one reading per 2-hour slot of the last week", function()
	local h = history.empty()
	t.eq(history.record(h, { balances = { balance(B + 60, 10) } }, B + 60), true)
	t.eq(h.balances.openrouter, { { t = B + 60, v = 10 } })
	t.eq(history.record(h, { balances = { balance(B + 60, 10) } }, B + 120), false, "the same reading again")
	history.record(h, { balances = { balance(B + 600, 9.5) } }, B + 600)
	t.eq(h.balances.openrouter, { { t = B + 600, v = 9.5 } }, "the same slot")
	history.record(h, { balances = { balance(B + 7200, 9) } }, B + 7200)
	t.eq(#h.balances.openrouter, 2, "the next slot")
	t.eq(history.record(h, { balances = { balance(B + 7300, 5, "error") } }, B + 7300), false, "a failed read")
	t.eq(history.record(h, { balances = { balance(nil, 5) } }, B + 7300), false, "an unread balance")

	t.eq(history.record(h, { balances = {} }, B + 600 + history.BALANCE_SPAN + 1), true)
	t.eq(h.balances.openrouter, { { t = B + 7200, v = 9 } }, "a reading older than a week goes")
	t.eq(history.record(h, { balances = {} }, B + 7200 + history.BALANCE_SPAN + 1), true)
	t.eq(h.balances.openrouter, nil, "no reading left")
	t.eq(
		history.record(h, { balances = { balance(B, 3) } }, B + history.BALANCE_SPAN + 1),
		false,
		"a reading too old to keep is not added"
	)
end)

t.test("history: a balance's week and what it went down by", function()
	local h = history.empty()
	local start = B - history.BALANCE_SPAN
	local step = history.BALANCE_SPAN / history.SLOTS
	h.balances.openrouter = {
		{ t = start + 10 * step, v = 10 },
		{ t = start + 12 * step, v = 6 },
		{ t = start + 13 * step, v = 20 },
		{ t = start + 14 * step, v = 19 },
	}
	local s = history.balance_series(h, "openrouter", B) :: history.Series
	t.eq(s.start, start)
	t.eq(s.step, step)
	t.eq(s.duration, history.BALANCE_SPAN)
	t.eq(s.last, history.SLOTS + 1, "the week ends at now")
	t.eq(s.values[10], nil, "before the first reading")
	t.eq(s.values[11], 10)
	t.eq(s.values[12], 8, "between two readings")
	t.eq(s.values[15], 19)
	t.eq(s.values[history.SLOTS + 1], 19, "the newest reading at now")
	t.eq(history.spend(h, "openrouter"), { spent = 5, seconds = 4 * step }, "the top-up is left out")
	t.eq(history.balance_series(h, "other", B), nil)
	t.eq(history.spend(h, "other"), nil)
	h.balances.openrouter = { { t = B, v = 3 } }
	t.eq(history.spend(h, "openrouter"), nil, "one reading")
end)
