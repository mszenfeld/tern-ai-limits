--!strict
-- Codex usage windows classified by duration rather than response position
-- (port of ai_limits/sources/codex.py).

local creds = require("../creds")
local decimal = require("../decimal")
local http = require("../http")
local result = require("../result")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type AccountSpec = types.AccountSpec
type SourceResult = types.SourceResult

local codex = {}

codex.URL = "https://chatgpt.com/backend-api/wham/usage"

local function reset_at(window: { [string]: any }, now: number): string?
	local absolute = util.finite(window.reset_at)
	local relative = util.finite(window.reset_after_seconds)
	local t = if absolute ~= nil then absolute elseif relative ~= nil then now + relative else nil
	if t == nil or not util.in_time_range(t) then
		return nil
	end
	return util.iso_utc(t)
end

-- Python float(value) for numbers and numeric strings, rounded to cents.
local function credit_balance(value: any): number?
	local number: number? = nil
	if type(value) == "number" then
		number = value
	elseif type(value) == "string" and decimal.parse(value) ~= nil then
		number = tonumber(util.trim(value))
	end
	local finite = util.finite(number)
	return if finite ~= nil then util.round(finite, 2) else nil
end

-- Python int(value): numbers truncate toward zero, strings must be integers.
local function whole_number(value: any): number?
	local number: number? = nil
	if type(value) == "number" then
		local finite = util.finite(value)
		if finite ~= nil then
			number = if finite >= 0 then math.floor(finite) else math.ceil(finite)
		end
	elseif type(value) == "string" then
		local digits = string.match(value, "^%s*([+-]?%d+)%s*$")
		if digits ~= nil then
			number = tonumber(digits)
		end
	end
	if number == nil or number ~= number then
		return nil
	end
	return if number == 0 then 0 else number
end

-- Base and additional usage limits, banked resets, Codex credits and plan.
function codex.parse_usage(payload: { [string]: any }, now: number): { [string]: any }
	local windows: { { [string]: any } } = {}

	local function add_limits(rate_limit: any, model: string?)
		if not util.is_object(rate_limit) then
			return
		end
		for _, slot in { { "primary_window", "session" }, { "secondary_window", "week" } } do
			local window = rate_limit[slot[1]]
			if not util.is_object(window) then
				continue
			end
			local used = util.finite(window.used_percent)
			if used == nil then
				continue
			end
			local duration = util.finite(window.limit_window_seconds)
			local kind = slot[2]
			local seconds = nil
			if duration == 18000 then
				kind = "session"
			elseif duration == 604800 then
				kind = "week"
			elseif duration ~= nil then
				kind, seconds = "window", duration
			end
			table.insert(windows, {
				kind = kind,
				model = model,
				seconds = seconds,
				used_pct = util.round(math.clamp(used, 0, 100), 1),
				reset_at = reset_at(window, now),
			})
		end
	end

	add_limits(payload.rate_limit, nil)
	local additional = payload.additional_rate_limits
	if util.is_list(additional) then
		for index = 1, #additional do
			local limit = additional[index]
			if util.is_object(limit) then
				local name = limit.limit_name
				add_limits(limit.rate_limit, if type(name) == "string" then name else nil)
			end
		end
	end

	local banked_resets = nil
	local reset_credits = payload.rate_limit_reset_credits
	if util.is_object(reset_credits) then
		banked_resets = whole_number(reset_credits.available_count)
	end

	local codex_credits = nil
	local credits = payload.credits
	if util.is_object(credits) and credits.has_credits == true then
		codex_credits = {
			balance = credit_balance(credits.balance),
			unlimited = credits.unlimited == true,
		}
	end

	local plan = payload.plan_type
	return {
		plan = if type(plan) == "string" and util.trim(plan) ~= "" then util.title_case(plan) else nil,
		windows = windows,
		banked_resets = banked_resets,
		codex_credits = codex_credits,
	}
end

-- Reads usage for the configured Codex account, keeping its routing headers.
function codex.fetch(
	deps: Deps,
	spec: AccountSpec,
	timeout_ms: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?
)
	local now = deps.now()
	creds.read_codex_login(deps, spec.codex_home, now, function(login, state, reason)
		if login == nil then
			done(result.make(state or "no-credentials", reason))
			return
		end
		if alive ~= nil and not alive() then
			done(result.make("timeout"))
			return
		end
		local headers = {
			{ name = "Authorization", value = "Bearer " .. login.token },
			{ name = "Accept", value = "application/json" },
		}
		if login.account_id ~= nil then
			table.insert(headers, { name = "ChatGPT-Account-ID", value = login.account_id })
		end
		if login.residency ~= nil then
			table.insert(headers, { name = "x-openai-internal-codex-residency", value = login.residency })
		end
		http.get_json(deps, codex.URL, headers, timeout_ms, function(payload, failure)
			if failure ~= nil then
				if failure.status == 401 or failure.status == 403 then
					done(result.make("token-expired", nil, failure.status))
				else
					done(result.make(failure.state, failure.reason, failure.status))
				end
				return
			end
			if not util.is_object(payload) then
				done(result.make("error", "bad-response"))
				return
			end
			local parsed = codex.parse_usage(payload, now)
			done(result.make("ok", nil, nil, {
				plan = parsed.plan or login.plan,
				store = login.store,
				windows = parsed.windows,
				banked_resets = parsed.banked_resets,
				codex_credits = parsed.codex_credits,
				extra_usage = nil,
				ignored_fields = {},
			}))
		end)
	end, alive)
end

return codex
