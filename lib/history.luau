--!strict
-- Readings kept so the panel can draw how things went: each account's main
-- usage window (`primary`) since it opened, how much of it went on each day
-- before that, and each balance over the last BALANCE_SPAN. One track per
-- account and at most one reading per slot, SLOTS slots to a window or to the
-- balance span; a window's track goes once the window has been over for as
-- long again, leaving its days, a balance reading once it is older than the
-- span. Pure: the host keeps it in tern.kv under "history".

local pace = require("./pace")
local util = require("./util")

local M = {}

M.SCHEMA = 1
-- A week in 2-hour slots, a 5-hour session in slots under 4 minutes.
M.SLOTS = 84
-- How far back a balance chart reaches: a week, in the same 2-hour slots.
M.BALANCE_SPAN = 7 * 86400
-- How many UTC days of use to keep: those of the API spend bars.
M.USE_DAYS = 31

local DAY = 86400

local KINDS = { session = true, week = true, window = true }

-- A reading: when it was taken (UTC epoch seconds) and its value: the
-- percentage used of a window, the amount of a balance in USD.
export type Point = { t: number, v: number }
export type Track = { kind: string, model: string?, reset: number, duration: number, points: { Point } }
export type History = {
	schema: number,
	bindings: { [string]: string },
	tracks: { [string]: Track },
	-- The days of an account's finished windows: a point per UTC day, from its
	-- midnight, with the percentage of the window used on it.
	daily: { [string]: Track },
	balances: { [string]: { Point } },
}

-- A trend: SLOTS + 1 points `step` seconds apart from `start`. `values[i]`
-- is the value at point i: interpolated between readings, the latest
-- reading at point `last` (the one nearest now), nil before the first
-- reading and after `last`. A window's values are the percentage left.
export type Series = { start: number, step: number, duration: number, values: { [number]: number }, last: number }

-- What a balance went down by over its readings, top-ups left out, and
-- the time those readings cover.
export type Spend = { spent: number, seconds: number }

local function model_of(window: any): string?
	local model = window.model
	return if type(model) == "string" and model ~= "" then model else nil
end

local function parse(iso: any): number?
	return if type(iso) == "string" then util.parse_iso(iso) else nil
end

-- Whether `track` follows this window: the same kind, model and length, and
-- a reset within half a window of its own (Codex's drifts by seconds; the
-- next window's is a whole window later).
local function same(track: Track, window: any, duration: number, reset: number): boolean
	return track.kind == window.kind
		and track.model == model_of(window)
		and track.duration == duration
		and math.abs(track.reset - reset) < duration / 2
end

-- Adds a reading to `points` unless it is not newer than the last one; a
-- reading in the last one's slot (counted from `start`) replaces it.
-- Returns whether `points` changed.
local function add(points: { Point }, point: Point, start: number, step: number): boolean
	local last = points[#points]
	if last ~= nil and point.t <= last.t then
		return false
	end
	if last ~= nil and math.floor((last.t - start) / step) == math.floor((point.t - start) / step) then
		points[#points] = point
	else
		table.insert(points, point)
	end
	return true
end

-- The values of `points` at SLOTS + 1 times `step` apart from `start`, up to
-- point `last`, where the newest reading stands.
local function sample(points: { Point }, start: number, step: number, last: number): { [number]: number }
	local count = #points
	local values: { [number]: number } = {}
	local j = 1
	for i = 0, last do
		local t = start + i * step
		if i == last then
			values[i + 1] = points[count].v
			continue
		end
		while j < count and points[j + 1].t <= t do
			j += 1
		end
		local a = points[j]
		if t >= a.t then
			if j == count then
				values[i + 1] = a.v
			else
				local b = points[j + 1]
				values[i + 1] = a.v + (b.v - a.v) * (t - a.t) / (b.t - a.t)
			end
		end
	end
	return values
end

function M.empty(): History
	return { schema = M.SCHEMA, bindings = {}, tracks = {}, daily = {}, balances = {} }
end

-- The window an account's trend follows: its first week without a model,
-- else its first week, else its longest window with a known length.
function M.primary(windows: { any }): any
	local week: any = nil
	local longest: any = nil
	local longest_s = 0
	for _, window in windows do
		if window.kind == "week" then
			if model_of(window) == nil then
				return window
			end
			week = week or window
		end
		local duration = pace.duration(window)
		if duration ~= nil and duration > longest_s then
			longest, longest_s = window, duration
		end
	end
	return week or longest
end

-- Readings in time order, the newest SLOTS + 1, each value clamped to
-- `lo`..`hi`. Lists from tern.kv carry a protected metatable, so they are
-- read element by element.
local function safe_points(raw: any, lo: number, hi: number): { Point }
	local points: { Point } = {}
	if not util.is_list(raw) then
		return points
	end
	for index = 1, #raw do
		local item = raw[index]
		if type(item) ~= "table" then
			continue
		end
		local t, v = util.finite(item.t), util.finite(item.v)
		local previous = points[#points]
		if t ~= nil and v ~= nil and (previous == nil or t > previous.t) then
			table.insert(points, { t = t, v = math.clamp(v, lo, hi) })
		end
	end
	local extra = #points - (M.SLOTS + 1)
	if extra <= 0 then
		return points
	end
	local kept: { Point } = {}
	for index = extra + 1, #points do
		table.insert(kept, points[index])
	end
	return kept
end

local function safe_track(raw: any, most: number): Track?
	if type(raw) ~= "table" then
		return nil
	end
	local kind = raw.kind
	local reset, duration = util.finite(raw.reset), util.finite(raw.duration)
	if type(kind) ~= "string" or not KINDS[kind] or reset == nil or duration == nil or duration <= 0 then
		return nil
	end
	return {
		kind = kind,
		model = if type(raw.model) == "string" and raw.model ~= "" then raw.model else nil,
		reset = reset,
		duration = duration,
		points = safe_points(raw.points, 0, most),
	}
end

local function safe_tracks(raw: any, most: number): { [string]: Track }
	local tracks: { [string]: Track } = {}
	if type(raw) == "table" then
		for id, track in raw do
			local safe = safe_track(track, most)
			if type(id) == "string" and safe ~= nil then
				tracks[id] = safe
			end
		end
	end
	return tracks
end

-- A checked copy of what tern.kv held: anything else reads as empty.
function M.safe(raw: any): History
	local out = M.empty()
	if type(raw) ~= "table" or raw.schema ~= M.SCHEMA then
		return out
	end
	if type(raw.bindings) == "table" then
		for key, binding in raw.bindings do
			if type(key) == "string" and util.is_binding(binding) then
				out.bindings[key] = binding
			end
		end
	end
	out.tracks = safe_tracks(raw.tracks, 100)
	-- Two windows can share a day, so its use can pass 100%.
	out.daily = safe_tracks(raw.daily, math.huge)
	if type(raw.balances) == "table" then
		for id, points in raw.balances do
			if type(id) == "string" then
				local safe = safe_points(points, -math.huge, math.huge)
				if #safe > 0 then
					out.balances[id] = safe
				end
			end
		end
	end
	return out
end

-- The engine's binding map is replaced, not mutated. A chart must match that
-- configuration even when its cache record and its history were saved separately.
function M.reconcile(h: History, bindings: { [string]: string }): boolean
	local changed = false
	for _, tracks in { h.tracks, h.daily } do
		for id in tracks do
			local key = id .. ":limits"
			if bindings[key] == nil or h.bindings[key] ~= bindings[key] then
				tracks[id] = nil
				changed = true
			end
		end
	end
	for id in h.balances do
		if bindings[id] == nil or h.bindings[id] ~= bindings[id] then
			h.balances[id] = nil
			changed = true
		end
	end
	h.bindings = bindings
	return changed
end

-- How much of account `id`'s main window went on each UTC day (counted from
-- the Unix epoch), in percent of the limit: what its readings rose by, spread
-- evenly over the time between two of them. A vendor can reset a limit ahead
-- of time: a reading under half the last one counts from nothing, a smaller
-- drop is no use. A day has no entry when nothing was read around it or its
-- start went unread. Empty for windows under two days.
function M.daily_use(h: History, id: string): { [number]: number }
	local days: { [number]: number } = {}
	local track, past = h.tracks[id], h.daily[id]
	if
		past ~= nil
		and (
			track == nil
			or (past.kind == track.kind and past.model == track.model and past.duration == track.duration)
		)
	then
		for _, point in past.points do
			days[point.t // DAY] = point.v
		end
	end
	if track == nil or track.duration < 2 * DAY or #track.points == 0 then
		return days
	end
	-- A window opens unused: a first reading within a day tells what went
	-- since. After a later one, only the readings themselves count.
	local start = track.reset - track.duration
	local previous = track.points[1]
	if previous.t - start <= DAY then
		previous = { t = start, v = 0 }
	end
	local first = previous.t // DAY
	local partial = previous.t % DAY ~= 0 and days[first] == nil
	for _, point in track.points do
		local span = point.t - previous.t
		if span <= 0 then
			continue
		end
		local used = if point.v < previous.v / 2 then point.v else math.max(point.v - previous.v, 0)
		for day = previous.t // DAY, point.t // DAY do
			local seconds = math.min(point.t, (day + 1) * DAY) - math.max(previous.t, day * DAY)
			if seconds > 0 and not (partial and day == first) then
				days[day] = (days[day] or 0) + used * seconds / span
			end
		end
		previous = point
	end
	return days
end

-- Keeps the days of an account's track, which is about to go.
local function keep_days(h: History, id: string, now: number)
	local track = h.tracks[id]
	local days = M.daily_use(h, id)
	local today = now // DAY
	local points: { Point } = {}
	for day = today - M.USE_DAYS + 1, today do
		if days[day] ~= nil then
			table.insert(points, { t = day * DAY, v = days[day] })
		end
	end
	if #points > 0 then
		h.daily[id] = { kind = track.kind, model = track.model, reset = track.reset, duration = track.duration, points = points }
	end
end

-- Adds each valid account's newest reading of its main window and each
-- balance's newest amount, then drops what is too old to draw. Returns
-- whether `h` changed.
function M.record(h: History, payload: any, now: number): boolean
	local changed = false
	local accounts = if type(payload.accounts) == "table" then payload.accounts else {}
	for _, account in accounts do
		local limits = account.limits
		if
			account.credits == nil
			or type(account.id) ~= "string"
			or type(limits) ~= "table"
			or (limits.state ~= "ok" and limits.state ~= "no-session")
			or type(limits.windows) ~= "table"
		then
			continue
		end
		local window = M.primary(limits.windows)
		local t = parse(limits.fetched_at)
		local duration = if window ~= nil then pace.duration(window) else nil
		local reset = if window ~= nil then parse(window.reset_at) else nil
		local used = if window ~= nil then util.finite(window.used_pct) else nil
		if t == nil or duration == nil or reset == nil or used == nil then
			continue
		end
		local start, step = reset - duration, duration / M.SLOTS
		-- An unused window can open anew at every reading, by the vendor's clock
		-- and so just after the read began: such a reading stands at its start.
		if used == 0 and t < start and start - t <= step then
			t = start
		end
		if t > reset or t < start or now > reset + duration then
			continue
		end
		local track = h.tracks[account.id]
		if track == nil or not same(track, window, duration, reset) then
			if track ~= nil then
				keep_days(h, account.id, now)
			end
			track = { kind = window.kind, model = model_of(window), reset = reset, duration = duration, points = {} }
			h.tracks[account.id] = track
			changed = true
		elseif track.reset ~= reset then
			track.reset = reset
			changed = true
			-- Readings from before an unused window opened are not part of it.
			while used == 0 and #track.points > 0 and track.points[1].t < start do
				table.remove(track.points, 1)
			end
		end
		local point: Point = { t = t, v = math.clamp(used, 0, 100) }
		changed = add(track.points, point, start, step) or changed
	end

	local step = M.BALANCE_SPAN / M.SLOTS
	local oldest = now - M.BALANCE_SPAN
	local balances = if type(payload.balances) == "table" then payload.balances else {}
	for _, balance in balances do
		local t = parse(balance.fetched_at)
		local amount = util.finite(balance.balance_usd)
		if balance.state ~= "ok" or type(balance.id) ~= "string" or t == nil or amount == nil or t < oldest then
			continue
		end
		local points = h.balances[balance.id]
		if points == nil then
			points = {}
			h.balances[balance.id] = points
		end
		changed = add(points, { t = t, v = amount }, 0, step) or changed
	end

	local stale: { string } = {}
	for id, track in h.tracks do
		if now > track.reset + track.duration then
			table.insert(stale, id)
		end
	end
	for _, id in stale do
		keep_days(h, id, now)
		h.tracks[id] = nil
		changed = true
	end
	local oldest_day = (now // DAY - M.USE_DAYS + 1) * DAY
	for id, past in h.daily do
		while #past.points > 0 and past.points[1].t < oldest_day do
			table.remove(past.points, 1)
			changed = true
		end
		if #past.points == 0 then
			h.daily[id] = nil
			changed = true
		end
	end
	local kept: { [string]: { Point } } = {}
	for id, points in h.balances do
		local old = 0
		while old < #points and points[old + 1].t < oldest do
			old += 1
		end
		if old == 0 then
			kept[id] = points
		else
			changed = true
			if old < #points then
				kept[id] = table.move(points, old + 1, #points, 1, {})
			end
		end
	end
	h.balances = kept
	return changed
end

-- The trend of `account_id`'s `window` at `now` in percent left, or nil
-- when the history has no reading of that window.
function M.series(h: History, account_id: string, window: any, now: number): Series?
	local track = h.tracks[account_id]
	local duration = pace.duration(window)
	local reset = parse(window.reset_at)
	if track == nil or duration == nil or reset == nil or not same(track, window, duration, reset) then
		return nil
	end
	if #track.points == 0 then
		return nil
	end
	local start, step = reset - duration, duration / M.SLOTS
	local last = math.clamp(math.floor((now - start) / step + 0.5), 0, M.SLOTS)
	local values = sample(track.points, start, step, last)
	for i, used in values do
		values[i] = 100 - used
	end
	return { start = start, step = step, duration = duration, values = values, last = last + 1 }
end

-- The balance `id` over the BALANCE_SPAN up to `now`, in USD, or nil
-- without a reading.
function M.balance_series(h: History, id: string, now: number): Series?
	local points = h.balances[id]
	if points == nil or #points == 0 then
		return nil
	end
	local start, step = now - M.BALANCE_SPAN, M.BALANCE_SPAN / M.SLOTS
	return {
		start = start,
		step = step,
		duration = M.BALANCE_SPAN,
		values = sample(points, start, step, M.SLOTS),
		last = M.SLOTS + 1,
	}
end

-- How much balance `id` went down by across its readings, or nil with
-- fewer than two.
function M.spend(h: History, id: string): Spend?
	local points = h.balances[id]
	if points == nil or #points < 2 then
		return nil
	end
	local spent = 0
	for i = 2, #points do
		local drop = points[i - 1].v - points[i].v
		if drop > 0 then
			spent += drop
		end
	end
	return { spent = spent, seconds = points[#points].t - points[1].t }
end

return M
