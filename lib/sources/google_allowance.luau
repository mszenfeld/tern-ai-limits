--!strict
-- The monthly allowance a Google AI Ultra plan has for other companies'
-- coding agents, which Google keeps apart from Antigravity's limits. Only the
-- agents Google lists may use the plan. omp is one of them: it handles the
-- login and the request, and records each reading it takes.

local types = require("../types")
local util = require("../util")

type Deps = types.Deps
export type Window = {
	kind: string,
	model: string,
	seconds: number,
	used_pct: number,
	reset_at: string?,
	read_at: string,
}

local allowance = {}

local PROVIDER = "google-ai-ultra"
-- omp's recorded readings, from its local database. omp asks Google only
-- around its own use of the plan, never while idle, so polling must not make
-- it ask. `--redact` keeps the account's email out of the answer.
allowance.HISTORY = {
	"omp", "usage", "--history", "--days", "7", "--json", "--redact", "--no-extensions", "--provider", PROVIDER,
}
-- Has omp ask Google and record the answer.
allowance.READ = { "omp", "usage", "--json", "--redact", "--no-extensions", "--provider", PROVIDER }

local MAX_OUTPUT_BYTES = 256 * 1024

-- Epoch seconds from omp's milliseconds, or nil when they are no date.
local function seconds(ms: any): number?
	local value = util.finite(ms)
	local t = if value ~= nil then value // 1000 else nil
	return if t ~= nil and util.in_time_range(t) then t else nil
end

-- The newest reading; omp lists the oldest first. Nil without one, or when
-- the allowance has renewed since: nobody has read what is left of the new one.
local function parse(payload: any, now: number): Window?
	local entries = if util.is_object(payload) then payload.entries else nil
	if not util.is_list(entries) then
		return nil
	end
	for index = #entries, 1, -1 do
		local entry = entries[index]
		if not util.is_object(entry) or entry.provider ~= PROVIDER or entry.limitId ~= "monthly" then
			continue
		end
		local used, read, reset = util.finite(entry.usedFraction), seconds(entry.recordedAt), seconds(entry.resetsAt)
		if used == nil or read == nil or (reset ~= nil and reset <= now) then
			return nil
		end
		return {
			kind = "window",
			model = "Third-party agents",
			seconds = util.month_seconds(reset),
			used_pct = util.round(math.clamp(used, 0, 1) * 100, 1),
			reset_at = if reset ~= nil then util.iso_utc(reset) else nil,
			read_at = util.iso_utc(read),
		}
	end
	return nil
end

-- Calls `done` with the allowance, or nil when omp is missing, has no Google
-- AI Ultra login or has no reading. `read` asks for a new reading first.
function allowance.fetch(deps: Deps, timeout_ms: number, read: boolean, done: (Window?) -> ())
	local started = deps.monotonic_ms()
	local function last_reading()
		local left = timeout_ms - (deps.monotonic_ms() - started)
		if left <= 0 then
			done(nil)
			return
		end
		deps.run(allowance.HISTORY, { timeout_ms = left }, function(answer)
			local decoded, payload = false, nil :: any
			if answer.status == 0 and #answer.stdout <= MAX_OUTPUT_BYTES then
				decoded, payload = deps.decode_json(answer.stdout)
			end
			done(if decoded then parse(payload, deps.now()) else nil)
		end)
	end
	if read then
		-- Half the time: a slow answer still leaves the last reading.
		deps.run(allowance.READ, { timeout_ms = timeout_ms // 2 }, last_reading)
	else
		last_reading()
	end
end

return allowance
