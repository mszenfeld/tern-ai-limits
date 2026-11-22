--!strict
-- Claude subscription windows from the OAuth usage endpoint (port of
-- ai_limits/sources/claude.py). An expired login is renewed first
-- (lib/renew.luau), then read with its new token.

local creds = require("../creds")
local renew = require("../renew")
local http = require("../http")
local result = require("../result")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type AccountSpec = types.AccountSpec
type SourceResult = types.SourceResult

local claude = {}

claude.URL = "https://api.anthropic.com/api/oauth/usage"

local FIXED_WINDOWS: { { key: string, kind: string, model: string? } } = {
	{ key = "five_hour", kind = "session", model = nil },
	{ key = "seven_day", kind = "week", model = nil },
	{ key = "seven_day_opus", kind = "week", model = "Opus" },
	{ key = "seven_day_sonnet", kind = "week", model = "Sonnet" },
}
local KNOWN_FIELDS = {
	five_hour = true,
	seven_day = true,
	seven_day_opus = true,
	seven_day_sonnet = true,
	limits = true,
	extra_usage = true,
}

local function scoped_model(scope: any): string?
	if not util.is_object(scope) then
		return nil
	end
	local model = scope.model
	if not util.is_object(model) then
		model = {}
	end
	local candidates = { model.display_name, model.id, scope.surface }
	for i = 1, 3 do
		local value = candidates[i]
		if type(value) == "string" and util.trim(value) ~= "" then
			return value
		end
	end
	return nil
end

-- Normalized windows, extra usage and the names of unknown structured fields.
function claude.parse_usage(payload: { [string]: any }): { [string]: any }
	local windows: { { [string]: any } } = {}
	local seen: { [string]: boolean } = {}

	local function add_window(raw: any, kind: string, model: string?, percent_key: string)
		if not util.is_object(raw) then
			return
		end
		local used = util.finite(raw[percent_key])
		local identity = kind .. "\0" .. (if model ~= nil then string.lower(model) else "")
		if used == nil or seen[identity] then
			return
		end
		local reset = util.parse_iso(raw.resets_at)
		table.insert(windows, {
			kind = kind,
			model = model,
			seconds = nil,
			used_pct = util.round(math.clamp(used, 0, 100), 1),
			reset_at = if reset ~= nil then util.iso_utc(reset) else nil,
		})
		seen[identity] = true
	end

	for _, fixed in FIXED_WINDOWS do
		add_window(payload[fixed.key], fixed.kind, fixed.model, "utilization")
	end

	local limits = payload.limits
	if util.is_list(limits) then
		for index = 1, #limits do
			local limit = limits[index]
			if not util.is_object(limit) then
				continue
			end
			local limit_kind = limit.kind
			if limit_kind == "session" then
				add_window(limit, "session", nil, "percent")
			elseif limit_kind == "weekly_all" then
				add_window(limit, "week", nil, "percent")
			elseif limit_kind == "weekly_scoped" then
				local model = scoped_model(limit.scope)
				if model ~= nil then
					add_window(limit, "week", model, "percent")
				end
			end
		end
	end

	local extra_usage = nil
	local extra = payload.extra_usage
	if util.is_object(extra) and extra.is_enabled == true then
		local used = util.finite(extra.used_credits)
		local limit_value = util.finite(extra.monthly_limit)
		if used ~= nil and limit_value ~= nil then
			local currency = extra.currency
			extra_usage = {
				used = util.round(used, 2),
				limit = util.round(limit_value, 2),
				currency = if type(currency) == "string" and util.trim(currency) ~= "" then currency else "USD",
			}
		end
	end

	local ignored: { string } = {}
	for key, value in payload do
		if type(key) == "string" and not KNOWN_FIELDS[key] and type(value) == "table" and next(value) ~= nil then
			table.insert(ignored, key)
		end
	end
	table.sort(ignored)

	local has_session = false
	for _, window in windows do
		if window.kind == "session" then
			has_session = true
		end
	end

	return {
		windows = windows,
		extra_usage = extra_usage,
		ignored_fields = ignored,
		has_session = has_session,
	}
end

-- Reads one login's usage, renewing the login first when it has expired.
function claude.fetch(
	deps: Deps,
	spec: AccountSpec,
	timeout_ms: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?
)
	local function usage(token: string, plan: string?, store: string)
		if alive ~= nil and not alive() then
			done(result.make("timeout"))
			return
		end
		local headers = {
			{ name = "Authorization", value = "Bearer " .. token },
			{ name = "Accept", value = "application/json" },
			{ name = "anthropic-beta", value = "oauth-2025-04-20" },
		}
		http.get_json(deps, claude.URL, headers, timeout_ms, function(payload, failure)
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
			local parsed = claude.parse_usage(payload)
			local has_week = false
			for _, window in parsed.windows do
				if window.kind == "week" then
					has_week = true
				end
			end
			local state = if not parsed.has_session and has_week then "no-session" else "ok"
			done(result.make(state, nil, nil, {
				plan = plan,
				store = store,
				windows = parsed.windows,
				extra_usage = parsed.extra_usage,
				ignored_fields = parsed.ignored_fields,
				banked_resets = nil,
				codex_credits = nil,
			}))
		end)
	end

	creds.read_claude_login(deps, spec.config_dir, deps.now(), function(login, state, reason, expired)
		if login ~= nil then
			usage(login.token, login.plan, login.store)
		elseif expired ~= nil then
			if alive ~= nil and not alive() then
				done(result.make("timeout"))
				return
			end
			renew.claude(deps, expired, timeout_ms, function(token, renew_state, renew_reason, status)
				if token == nil then
					done(result.make(renew_state or "token-expired", renew_reason, status))
				else
					usage(token, expired.plan, expired.store)
				end
			end, alive)
		else
			done(result.make(state or "no-credentials", reason))
		end
	end, alive)
end

return claude
