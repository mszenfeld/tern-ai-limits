--!strict
-- When a cached source record needs another attempt (port of
-- ai_limits/engine.py `_record_is_due`).

local types = require("./types")
local util = require("./util")

type Intervals = types.Intervals
type RefreshMode = types.RefreshMode

local due = {}

-- Manual refreshes never retry a source attempted less than this long ago.
due.REFRESH_FLOOR_S = 30

function due.interval(intervals: Intervals, kind: string): number
	if kind == "windows" then
		return intervals.windows
	elseif kind == "costs" then
		return intervals.costs
	end
	return intervals.balance
end

-- A future attempt timestamp means the wall clock moved back. Allow a new
-- attempt to establish a timestamp on the current clock.
function due.attempt_is_due(attempted: number, now: number, interval: number): boolean
	local elapsed = now - attempted
	return elapsed < 0 or elapsed >= interval
end

-- Automatic mode skips Keychain denials and Keychain timeouts until a manual
-- refresh, so macOS does not prompt again on every tick.
function due.record_is_due(
	kind: string,
	vendor: string,
	record: { [string]: any }?,
	intervals: Intervals,
	now: number,
	mode: RefreshMode
): boolean
	if record == nil or record.vendor ~= vendor then
		return true
	end
	if mode == "due" and (record.reason == "keychain-denied" or record.reason == "keychain-timeout") then
		return false
	end
	if mode == "due" and kind == "costs" and record.state == "ok" and util.has_elapsed(record.cycle_end, now) then
		return true
	end
	local attempted = util.parse_iso(record.attempted_at)
	if attempted == nil then
		return true
	end
	local interval = if mode == "force" then due.REFRESH_FLOOR_S else due.interval(intervals, kind)
	return due.attempt_is_due(attempted, now, interval)
end

return due
