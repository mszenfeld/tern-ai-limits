--!strict
-- Kimi Code quota from the official CLI's local server, its only
-- machine-readable source. `kimi web --json` listens on 127.0.0.1 with a
-- token made for that one process; kimi handles the login and the request.

local http = require("../http")
local result = require("../result")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type SourceResult = types.SourceResult
type Window = { kind: string, seconds: number?, used_pct: number, reset_at: string? }

local kimi = {}

kimi.ARGV = { "kimi", "web", "--port", "0", "--json" }
-- A server started to read a number runs none of the user's scheduled
-- prompts, installs nothing and reports no use of its own.
kimi.ENV = { KIMI_DISABLE_CRON = "1", KIMI_CODE_NO_AUTO_UPDATE = "1", KIMI_DISABLE_TELEMETRY = "1" }
kimi.PATH = "/api/v1/oauth/usage"

local MAX_BOOT_BYTES = 16 * 1024
local DAY_S = 86400

-- The server's address and token from the line it prints once ready.
local function parse_boot(deps: Deps, line: string): (string?, string?)
	local ok, boot = deps.decode_json(line)
	if not ok or not util.is_object(boot) or type(boot.origin) ~= "string" or type(boot.token) ~= "string" then
		return nil, nil
	end
	local origin = string.match(boot.origin, "^http://127%.0%.0%.1:%d+$")
	local token = string.match(boot.token, "^[%w_%-]+$")
	if origin == nil or token == nil then
		return nil, nil
	end
	return origin, token
end

-- The monthly total also covers Kimi's other products. Its Code share
-- (`monthCode`) is part of it, not a limit of its own.
local LIMITS: { { key: string, kind: string } } = {
	{ key = "limit5h", kind = "session" },
	{ key = "limit7d", kind = "week" },
	{ key = "monthTotal", kind = "window" },
}

-- The length of the month that ends at `reset`, all Kimi says of it. Some
-- subscriptions renew every 30 days, others on the same day of each month:
-- the longer of the two, as a window taken to open later than it did has no
-- place for its first readings, and so no chart.
local function month_seconds(reset: number?): number
	local days = 30
	if reset ~= nil then
		local year, month, day = util.civil_from_days(reset // DAY_S)
		local before = if month == 1 then 31 else util.days_in_month(year, month - 1)
		-- A day the month before lacks, such as Feb 31, stands for its last.
		days = math.max(days, before, day)
	end
	return days * DAY_S
end

local function parse_windows(usages: any): { Window }?
	if not util.is_object(usages) then
		return nil
	end
	local windows: { Window } = {}
	for _, limit in LIMITS do
		local raw = usages[limit.key]
		if raw == nil then
			continue
		end
		local used = if util.is_object(raw) then util.finite(raw.usedRatio) else nil
		local reset = if util.is_object(raw) then util.parse_iso(raw.resetAt) else nil
		if used == nil or (raw.resetAt ~= nil and reset == nil) then
			return nil
		end
		table.insert(windows, {
			kind = limit.kind,
			seconds = if limit.kind == "window" then month_seconds(reset) else nil,
			used_pct = util.round(math.clamp(used, 0, 1) * 100, 1),
			reset_at = if reset ~= nil then util.iso_utc(reset) else nil,
		})
	end
	return windows
end

local function parse(value: any): SourceResult
	local data = if util.is_object(value) and value.code == 0 then value.data else nil
	if not util.is_object(data) then
		return result.make("error", "bad-response")
	elseif data.kind == "ok" then
		local windows = parse_windows(if util.is_object(data.quota) then data.quota.usages else nil)
		if windows == nil then
			return result.make("error", "bad-response")
		elseif #windows == 0 then
			-- What a login without a Kimi Code plan gets.
			return result.make("no-credentials", "kimi-no-limits")
		end
		return result.make("ok", nil, nil, { windows = windows })
	elseif data.kind ~= "error" then
		return result.make("error", "bad-response")
	end
	-- What the server got from Kimi, whose own message stays unread.
	local status = util.finite(data.status)
	if status == nil then
		return result.make("error", "network")
	elseif status == 401 then
		return result.make("not-logged-in", "kimi-login")
	end
	return result.make("error", if status == 429 then "rate-limited" else "http", status)
end

function kimi.fetch(deps: Deps, timeout_ms: number, done: (SourceResult) -> (), alive: (() -> boolean)?)
	if timeout_ms <= 0 or (alive ~= nil and not alive()) then
		done(result.make("timeout"))
		return
	end
	local started = deps.monotonic_ms()
	local child: types.ChildHandle? = nil
	local timer: types.TimerHandle? = nil
	local finished = false
	local booted = false
	local output = ""

	local function finish(outcome: SourceResult)
		if finished then
			return
		end
		finished = true
		if timer ~= nil then
			pcall(timer.cancel, timer)
		end
		if child ~= nil then
			pcall(child.quit, child)
		end
		done(outcome)
	end

	local function server_error()
		finish(result.make("error", "kimi-server-error"))
	end

	local function stdout(chunk: string)
		if finished or booted then
			return
		end
		output ..= chunk
		local line = string.match(output, "^([^\n]*)\n")
		if line == nil then
			if #output > MAX_BOOT_BYTES then
				server_error()
			end
			return
		end
		booted = true
		output = ""
		local origin, token = parse_boot(deps, line)
		if origin == nil or token == nil then
			server_error()
			return
		end
		local left = timeout_ms - (deps.monotonic_ms() - started)
		if left <= 0 or (alive ~= nil and not alive()) then
			finish(result.make("timeout"))
			return
		end
		local headers = { { name = "Authorization", value = "Bearer " .. token } }
		http.get_json(deps, origin .. kimi.PATH, headers, left, function(value, failure)
			if failure == nil then
				finish(parse(value))
			elseif failure.state == "timeout" then
				finish(result.make("timeout"))
			else
				-- The local server failed, not Kimi.
				server_error()
			end
		end)
	end

	child = deps.spawn(kimi.ARGV, {
		env = kimi.ENV,
		cwd = deps.home,
		stdout = stdout,
		exit = function(status)
			if status == 126 or status == 127 then
				finish(result.make("no-credentials", "kimi-cli-missing"))
			else
				server_error()
			end
		end,
	})
	if child == nil then
		finish(result.make("no-credentials", "kimi-cli-missing"))
	elseif not finished then
		timer = deps.after(timeout_ms, function()
			finish(result.make("timeout"))
		end)
	end
end

return kimi
