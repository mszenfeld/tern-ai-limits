--!strict
-- Manual quota reads use Claude Code's own /usage dialog, never the CLI's
-- credential store. Headless /usage only reports session cost and tokens.

local claude = require("./claude")
local plans = require("../plans")
local result = require("../result")
local screen = require("../usage_screen")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type AccountSpec = types.AccountSpec
type SourceResult = types.SourceResult
type Window = { kind: string, used_pct: number, reset_at: string }

local SECONDS_PER_DAY = 86400
local HOURS_5 = 5 * 3600
local SETTLE_MS = 550
local MAX_OUTPUT = 256 * 1024
local MONTHS: { [string]: number } = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }
local M = {}

local function reset_time(row: string, now: number, duration: number): number?
	local stamp = string.match(row, "^resets%s+(.+)%s+%(utc%)")
	if stamp == nil then
		return nil
	end
	local month, day, clock = string.match(stamp, "^(%a%a%a)%s+(%d%d?)%s+at%s+(.+)$")
	local face = clock or stamp
	local hour, minute, meridiem = string.match(face, "^(%d%d?):(%d%d)%s*([ap]m)$")
	if hour == nil then
		hour, meridiem = string.match(face, "^(%d%d?)%s*([ap]m)$")
	end
	local h, m = tonumber(hour), tonumber(minute) or 0
	if h == nil or h < 1 or h > 12 or m > 59 then
		return nil
	end
	local offset = (h % 12 + (if meridiem == "pm" then 12 else 0)) * 3600 + m * 60
	local today = now // SECONDS_PER_DAY
	local at: number
	if month == nil then
		at = today * SECONDS_PER_DAY + offset
		if at <= now then
			at += SECONDS_PER_DAY
		end
	else
		local mo, d = MONTHS[month], tonumber(day)
		if mo == nil or d == nil or d < 1 then
			return nil
		end
		local y, current_month = util.civil_from_days(today)
		if current_month == 12 and mo == 1 then
			y += 1
		end
		if d > util.days_in_month(y, mo) then
			return nil
		end
		at = util.days_from_civil(y, mo, d) * SECONDS_PER_DAY + offset
	end
	return if at > now and at - now <= duration + 60 then at else nil
end

-- Only the shared headers carry quota. Insights, scoped windows and the
-- session's token counters must never be mistaken for a subscription limit.
function M.windows(rows: { [number]: string }, now: number): { Window }?
	local session, week: Window? = nil, nil
	local kind: string? = nil
	local used: number? = nil
	for y = 1, 120 do
		local row = string.lower(util.trim(rows[y] or ""))
		if string.find(row, "refreshing usage", 1, true) or string.find(row, "failed to load usage", 1, true) then
			return nil
		elseif row == "current session" or row == "current week" or row == "current week (all models)" then
			if kind ~= nil then
				return nil
			end
			kind = if row == "current session" then "session" else "week"
			used = nil
		elseif kind ~= nil and row ~= "" then
			if used == nil then
				local pct, unit = string.match(row, "^(%d%d?%d?)%%%s*(%a+)$")
				local n = tonumber(pct)
				if n == nil or n > 100 or (unit ~= "used" and unit ~= "left") then
					return nil
				end
				used = if unit == "left" then 100 - n else n
			else
				local reset = reset_time(row, now, if kind == "session" then HOURS_5 else 7 * SECONDS_PER_DAY)
				if reset == nil then
					return nil
				end
				local window: Window = { kind = kind, used_pct = used, reset_at = util.iso_utc(reset) }
				if kind == "session" and session == nil then
					session = window
				elseif kind == "week" and week == nil then
					week = window
				else
					return nil
				end
				kind = nil
			end
		end
	end
	if kind ~= nil then
		return nil
	elseif session ~= nil and week ~= nil then
		return { session, week }
	elseif session ~= nil then
		return { session }
	elseif week ~= nil then
		return { week }
	end
	return nil
end

local function probe(deps: Deps, directory: string, plan: string?, timeout_ms: number, done: (SourceResult) -> (), alive: () -> boolean)
	local terminal = screen.new()
	local phase = "prompt"
	local trust_key: string? = nil
	local child: types.ChildHandle? = nil
	local settle: types.TimerHandle? = nil
	local deadline: types.TimerHandle? = nil
	local output = 0
	local finished = false
	local function finish(outcome: SourceResult)
		if finished then
			return
		end
		finished = true
		if settle ~= nil then
			settle:cancel()
		end
		if deadline ~= nil then
			deadline:cancel()
		end
		if child ~= nil and not pcall(child.write, child, "quit\n") then
			child:stop()
		end
		if alive() then
			done(outcome)
		end
	end
	local function unavailable()
		finish(result.make("error", "claude-usage-unavailable"))
	end
	local function inspect()
		if not alive() then
			unavailable()
			return
		end
		if phase == "quota" then
			local now = deps.now()
			local windows = M.windows(terminal.rows, now)
			if windows ~= nil then
				finish({
					state = if windows[1].kind == "session" then "ok" else "no-session",
					observed_at = now,
					data = { windows = windows, plan = plan, reading_source = "claude-usage" },
				})
			end
			return
		end
		local trust, selected, prompt, setup = false, nil :: string?, false, false
		for y = 1, 120 do
			local line = string.lower(util.trim(terminal.rows[y] or ""))
			local compact = string.gsub(line, "%s+", "")
			if string.find(compact, "yes,itrustthisfolder", 1, true) then
				trust = true
				if string.sub(compact, 1, 1) == ">" then
					selected = "enter"
				end
			elseif string.find(compact, "no,exit", 1, true) then
				trust = true
				if string.sub(compact, 1, 1) == ">" then
					selected = "up"
				end
			elseif string.find(compact, "darkmode(colorblind-friendly)", 1, true)
				or string.find(compact, "choosethetextstyle", 1, true) then
				setup = true
			elseif line == ">" or string.match(line, "^>%s+try%f[%W]") ~= nil then
				prompt = true
			end
		end
		if child == nil then
			unavailable()
		elseif setup then
			finish(result.make("error", "claude-usage-setup"))
		elseif trust then
			if selected ~= nil and trust_key ~= selected then
				trust_key = selected
				if selected == "enter" then
					terminal = screen.new()
				end
				child:write(selected .. "\n")
			end
		elseif prompt then
			phase = "quota"
			terminal = screen.new()
			child:write("usage\n")
		end
	end
	child = deps.spawn({ "/usr/bin/expect", "-N", "-n", "scripts/claude-usage.exp" }, {
		cwd = deps.plugin_dir,
		env = {
			CLAUDE_CONFIG_DIR = directory,
			AI_LIMITS_USAGE_DIR = deps.plugin_data .. "/claude-usage",
			AI_LIMITS_DAEMON_PATH = deps.getenv("PATH") or "",
		},
		stdout = function(chunk)
			if finished then
				return
			end
			output += #chunk
			if output > MAX_OUTPUT then
				unavailable()
				return
			end
			screen.feed(terminal, chunk)
			if settle ~= nil then
				settle:cancel()
			end
			settle = deps.after(SETTLE_MS, function()
				settle = nil
				if not finished and not pcall(inspect) then
					unavailable()
				end
			end)
		end,
		exit = unavailable,
	})
	if child == nil then
		unavailable()
		return
	end
	deadline = deps.after(timeout_ms, function()
		finish(result.make("timeout"))
	end)
end

function M.fetch(deps: Deps, spec: AccountSpec, timeout_ms: number, done: (SourceResult) -> (), alive: () -> boolean)
	if deps.platform ~= "macos" or not deps.exists("/usr/bin/expect") then
		done(result.make("error", "claude-usage-unavailable"))
		return
	end
	local dir = if spec.config_dir == nil then "" else claude.directory(deps, spec.config_dir)
	local start = deps.monotonic_ms()
	claude.auth_status(deps, spec.config_dir, timeout_ms, function(auth)
		if not alive() then
			return
		end
		local remaining_ms = timeout_ms - (deps.monotonic_ms() - start)
		if auth.timed_out or remaining_ms <= 0 then
			done(result.make("timeout"))
			return
		end
		if auth.status ~= 0 or #auth.stdout > 16384 then
			done(result.make("error", "claude-usage-login"))
			return
		end
		local decoded, status = deps.decode_json(auth.stdout)
		if not decoded or not util.is_object(status) or status.loggedIn ~= true or status.authMethod ~= "claude.ai"
			or (status.apiProvider ~= nil and status.apiProvider ~= "firstParty") then
			done(result.make("error", "claude-usage-login"))
			return
		end
		probe(deps, dir, plans.label("claude", status.subscriptionType), remaining_ms, done, alive)
	end)
end

return M
