--!strict
-- Claude reads a local snapshot. Another attempt to read that file does not
-- make its percentages current; only the observation time can do that.

local util = require("./util")

local CLAUDE_MAX_AGE_S = 5 * 60
local M = {}

function M.stale_claude(vendor: any, fetched_at: any, now: number): boolean
	if vendor ~= "claude" then
		return false
	end
	local observed = util.parse_iso(fetched_at)
	return observed ~= nil and now - observed >= CLAUDE_MAX_AGE_S
end

function M.current(state: any, stale: boolean): boolean
	return not stale and (state == "ok" or state == "no-session")
end

return M
