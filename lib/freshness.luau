--!strict
-- Only the observation time makes a Claude reading current.

local util = require("./util")

local CLAUDE_MAX_AGE_S = 5 * 60
local M = {}

function M.stale_claude(vendor: any, fetched_at: any, now: number): boolean
	if vendor ~= "claude" then
		return false
	end
	local observed = util.parse_iso(fetched_at)
	return observed ~= nil and (observed > now or now - observed >= CLAUDE_MAX_AGE_S)
end

function M.current(state: any, stale: boolean): boolean
	return not stale and (state == "ok" or state == "no-session")
end

-- A reset in any window calls for a new reading.
function M.needs_claude_reading(state: string?, observed: number?, windows: any, now: number): boolean
	if observed == nil or observed > now or not M.current(state, now - observed >= CLAUDE_MAX_AGE_S)
		or type(windows) ~= "table" or #windows == 0 then
		return true
	end
	for _, window in windows do
		if util.has_elapsed(window.reset_at, now) then
			return true
		end
	end
	return false
end

return M
