--!strict
-- How a usage window or a credit cycle is going: how much of its time has
-- gone, and where the use since it opened leads at the same rate. Pure: no
-- `tern` global.

local util = require("./util")

-- The vendors' windows: the 5-hour session and the week of Claude and
-- Codex; a Codex `window` carries its own `seconds`.
local SESSION_S = 5 * 3600
local WEEK_S = 7 * 86400

-- A projection waits until this share of the window has gone: before it,
-- the rate rests on too little use to say where it leads.
local MIN_ELAPSED = 0.1

export type Pace = {
	start: number, -- when the window opened (UTC epoch seconds)
	reset: number, -- when it resets
	duration: number, -- its length in seconds
	elapsed: number, -- share of its time gone, 0–1
	used: number, -- share of the limit used, 0–1
	-- At the rate since `start`: when the limit runs out, if before `reset`;
	-- else the share used at `reset`. Neither before MIN_ELAPSED, after the
	-- reset, with nothing used yet or with the limit already used up.
	runs_out: number?,
	at_reset: number?,
}

local M = {}

M.MIN_ELAPSED = MIN_ELAPSED

-- A payload window's length in seconds, or nil when it has none.
function M.duration(window: any): number?
	if window.kind == "session" then
		return SESSION_S
	elseif window.kind == "week" then
		return WEEK_S
	end
	local seconds = util.finite(window.seconds)
	return if seconds ~= nil and seconds > 0 then seconds else nil
end

-- How a payload window (`used_pct`, `reset_at`) is going at `now`, or nil
-- without a length, a reset time or a percentage.
function M.window(window: any, now: number): Pace?
	local duration = M.duration(window)
	local reset = if type(window.reset_at) == "string" then util.parse_iso(window.reset_at) else nil
	local used_pct = util.finite(window.used_pct)
	if duration == nil or reset == nil or used_pct == nil then
		return nil
	end
	local start = reset - duration
	local elapsed = math.clamp((now - start) / duration, 0, 1)
	local used = math.clamp(used_pct / 100, 0, 1)
	local out: Pace = { start = start, reset = reset, duration = duration, elapsed = elapsed, used = used }
	if elapsed >= MIN_ELAPSED and now < reset and used > 0 and used < 1 then
		local runs_out = start + (now - start) / used
		if runs_out < reset then
			out.runs_out = runs_out
		else
			out.at_reset = used / elapsed
		end
	end
	return out
end

-- The share of a credit cycle (`cycle_start`, `cycle_end`) gone at `now`,
-- 0–1, or nil without both bounds.
function M.cycle(credits: any, now: number): number?
	local start = if type(credits.cycle_start) == "string" then util.parse_iso(credits.cycle_start) else nil
	local finish = if type(credits.cycle_end) == "string" then util.parse_iso(credits.cycle_end) else nil
	if start == nil or finish == nil or finish <= start then
		return nil
	end
	return math.clamp((now - start) / (finish - start), 0, 1)
end

return M
