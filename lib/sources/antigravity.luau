--!strict
-- Google AI subscription quota from the Antigravity CLI's own `agy usage`,
-- which answers without a model call. agy handles the login and the request.

local google_allowance = require("./google_allowance")
local result = require("../result")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type SourceResult = types.SourceResult
type Window = { kind: string, model: string, used_pct: number, reset_at: string? }

local antigravity = {}

-- agy starts a new log file on every run; polling would pile them up.
antigravity.USAGE = { "agy", "--log-file", "/dev/null", "usage", "--json" }
antigravity.LOGIN_STATUS = { "agy", "--log-file", "/dev/null", "login", "--status" }

local MAX_OUTPUT_BYTES = 256 * 1024
local KINDS: { [string]: string } = { ["5h"] = "session", weekly = "week" }

-- "Gemini Models" reads "Gemini" beside a window's name.
local function group_label(name: any): string?
	local label = util.display_label(name)
	return if label ~= nil then (string.gsub(label, "%s+[Mm]odels$", "")) else nil
end

-- The windows of every model group, each group's session before its week, or
-- nil for an unsupported response. Buckets that are disabled, counted instead
-- of measured as a share, or of another length have no percentage to show.
local function parse(payload: any): { Window }?
	local command = if util.is_object(payload) and payload.status == "SUCCESS" then payload.command else nil
	local data = if util.is_object(command) then command.data else nil
	local groups = if util.is_object(data) then data.groups else nil
	if not util.is_list(groups) then
		return nil
	end
	local windows: { Window } = {}
	for group_index = 1, #groups do
		local group = groups[group_index]
		if not util.is_object(group) then
			return nil
		end
		local label = group_label(group.name)
		-- Plans with a shared pool have groups that only carry information.
		local buckets = group.buckets
		if buckets == nil or label == nil then
			continue
		elseif not util.is_list(buckets) then
			return nil
		end
		local first = #windows + 1
		for index = 1, #buckets do
			local bucket = buckets[index]
			if not util.is_object(bucket) then
				return nil
			end
			local kind = if type(bucket.window) == "string" then KINDS[bucket.window] else nil
			if kind == nil or bucket.disabled == true or bucket.remaining_fraction == nil then
				continue
			end
			local left = util.finite(bucket.remaining_fraction)
			local reset = util.parse_iso(bucket.reset_time)
			if left == nil or (bucket.reset_time ~= nil and reset == nil) then
				return nil
			end
			table.insert(windows, if kind == "session" then first else #windows + 1, {
				kind = kind,
				model = label,
				used_pct = util.round((1 - math.clamp(left, 0, 1)) * 100, 1),
				-- An unused window has no reset yet; some versions send the epoch.
				reset_at = if reset ~= nil and reset > 0 then util.iso_utc(reset) else nil,
			})
		end
	end
	return windows
end

-- `read_allowance` asks for a new reading of the allowance for other agents,
-- not only the last one. Without that allowance the limits stand alone.
function antigravity.fetch(
	deps: Deps,
	timeout_ms: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?,
	read_allowance: boolean?
)
	local started = deps.monotonic_ms()
	-- What is left of the time budget, or nil once the read should stop.
	local function remaining(): number?
		local left = timeout_ms - (deps.monotonic_ms() - started)
		return if left > 0 and (alive == nil or alive()) then left else nil
	end

	local budget = remaining()
	if budget == nil then
		done(result.make("timeout"))
		return
	end
	deps.run(antigravity.USAGE, { timeout_ms = budget }, function(usage)
		if usage.timed_out then
			done(result.make("timeout"))
			return
		elseif usage.status == 126 or usage.status == 127 or usage.status == -2 then
			done(result.make("no-credentials", "antigravity-cli-missing"))
			return
		elseif usage.status == 0 then
			local decoded, payload = false, nil :: any
			if #usage.stdout <= MAX_OUTPUT_BYTES then
				decoded, payload = deps.decode_json(usage.stdout)
			end
			local windows: { any }? = if decoded then parse(payload) else nil
			if windows == nil then
				done(result.make("error", "bad-response"))
				return
			end
			local outcome = result.make("ok", nil, nil, { windows = windows })
			local left = remaining()
			if left == nil then
				done(outcome)
				return
			end
			google_allowance.fetch(deps, left, read_allowance == true, function(window)
				if window ~= nil then
					table.insert(windows, window)
				end
				done(outcome)
			end)
			return
		end
		-- agy exits the same way signed out as after any other failure.
		local left = remaining()
		if left == nil then
			done(result.make("timeout"))
			return
		end
		deps.run(antigravity.LOGIN_STATUS, { timeout_ms = left }, function(login)
			if login.timed_out then
				done(result.make("timeout"))
			elseif login.status == 1 then
				done(result.make("not-logged-in", "antigravity-login"))
			else
				done(result.make("error", "antigravity-usage-error"))
			end
		end)
	end)
end

return antigravity
