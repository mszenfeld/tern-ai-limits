--!strict
-- Monthly API credit cycles anchored at midnight UTC (port of ai_limits/cycles.py).

local util = require("./util")

local cycles = {}

local function anchor(y: number, m: number, cycle_day: number): number
	local day = math.min(cycle_day, util.days_in_month(y, m))
	return util.days_from_civil(y, m, day) * 86400
end

-- UTC cycle bounds (epoch seconds) around `now`, clamping the billing day
-- separately in each month.
function cycles.bounds(cycle_day: number, now: number): (number, number)
	local y, m = util.civil_from_days(math.floor(now) // 86400)
	local current = anchor(y, m, cycle_day)
	if now >= current then
		if m == 12 then
			return current, anchor(y + 1, 1, cycle_day)
		end
		return current, anchor(y, m + 1, cycle_day)
	end
	if m == 1 then
		return anchor(y - 1, 12, cycle_day), current
	end
	return anchor(y, m - 1, cycle_day), current
end

-- Rounded, nonnegative credits remaining and whether spending exceeded the grant.
function cycles.estimate_remaining(grant_usd: number, spent_usd: number): (number, boolean)
	return math.max(0, util.round(grant_usd - spent_usd, 2)), spent_usd > grant_usd
end

return cycles
