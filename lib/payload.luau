--!strict
-- The K4 status payload from current settings and the safe cache (port of
-- ai_limits/payload.py). JSON null is an absent Lua field.

local due = require("./due")
local freshness = require("./freshness")
local types = require("./types")
local util = require("./util")

type Settings = types.Settings
type Cache = types.Cache
type Payload = types.Payload
type Issue = types.Issue
type AccountSpec = types.AccountSpec
type InvalidAccount = types.InvalidAccount

type Row = { [string]: any }

local payload = {}

payload.KIND = "ai-limits/status"
payload.SCHEMA = 1
payload.VERSION = "0.1.0"

local CREDIT_DATA_FIELDS = {
	"provider",
	"key_name",
	"key_service",
	"grant_usd",
	"spent_usd",
	"remaining_usd",
	"over_grant",
	"cycle_start",
	"cycle_end",
	"data_as_of",
}

local function record_for(sources: { [string]: any }, key: string, vendor: string): Row?
	local record = sources[key]
	if util.is_object(record) and record.vendor == vendor then
		return record
	end
	return nil
end

local function timestamp(value: any): string?
	local parsed = util.parse_iso(value)
	return if parsed ~= nil then util.iso_utc(parsed) else nil
end

local function money(value: any): number?
	local number = util.finite(value)
	return if number ~= nil then util.round(number, 2) else nil
end

local function status(record: Row?): Row
	local values: Row = record or {}
	return {
		state = values.state,
		reason = values.reason,
		http_status = values.http_status,
		attempted_at = timestamp(values.attempted_at),
		fetched_at = timestamp(values.fetched_at),
	}
end

local function limits(record: Row?): Row
	local values: Row = record or {}
	local windows: { Row } = {}
	local raw_windows = values.windows
	if util.is_list(raw_windows) then
		for index = 1, #raw_windows do
			local window = raw_windows[index]
			if not util.is_object(window) then
				continue
			end
			local kind = window.kind
			if kind ~= "session" and kind ~= "week" and kind ~= "window" then
				continue
			end
			local used = util.finite(window.used_pct)
			if used == nil then
				continue
			end
			table.insert(windows, {
				kind = kind,
				model = window.model,
				seconds = if kind == "window" then window.seconds else nil,
				used_pct = util.round(used, 1),
				remaining_pct = util.round(100 - used, 1),
				reset_at = timestamp(window.reset_at),
			})
		end
	end

	local codex_credits: Row? = nil
	local codex = values.codex_credits
	if util.is_object(codex) then
		codex_credits = { balance = money(codex.balance), unlimited = codex.unlimited == true }
	end

	local out = status(record)
	out.reading_source = values.reading_source
	out.windows = windows
	out.banked_resets = values.banked_resets
	out.codex_credits = codex_credits
	return out
end

local function credits(spec: AccountSpec, record: Row?): Row
	local provider = if spec.vendor == "claude" then "anthropic" else "openai"
	local out: Row
	if spec.credits == nil then
		out = status(if record ~= nil and record.state == "not-configured" then record else nil)
		out.state = "not-configured"
		out.provider = provider
	else
		local values: Row = record or {}
		out = status(record)
		for _, key in CREDIT_DATA_FIELDS do
			out[key] = values[key]
		end
		out.provider = provider
	end
	for _, key in { "grant_usd", "spent_usd", "remaining_usd" } do
		out[key] = money(out[key])
	end
	for _, key in { "cycle_start", "cycle_end", "data_as_of" } do
		out[key] = timestamp(out[key])
	end
	return out
end

local function invalid_account(spec: InvalidAccount): Row
	local out = limits(nil)
	out.state = "error"
	out.reason = spec.reason
	out.field = spec.field
	return {
		id = spec.id,
		vendor = spec.vendor,
		label = spec.label,
		plan = nil,
		limits = out,
		credits = nil,
	}
end

local SUMMARY_WINDOW_FIELDS = { "kind", "model", "seconds", "remaining_pct", "reset_at" }

local function summary(accounts: { Row }, balances: { Row }, now: number): Row
	local windows: { Row } = {}
	local valid: { Row } = {}
	local credit_accounts: { Row } = {}
	for _, account in accounts do
		if account.credits == nil then
			continue
		end
		table.insert(valid, account)
		local limits = account.limits
		if freshness.current(limits.state, freshness.stale_claude(account.vendor, limits.fetched_at, now)) then
			for _, window in limits.windows do
				if util.has_elapsed(window.reset_at, now) then
					continue
				end
				local entry: Row = { account_id = account.id, vendor = account.vendor, label = account.label }
				for _, key in SUMMARY_WINDOW_FIELDS do
					entry[key] = window[key]
				end
				table.insert(windows, entry)
			end
		end
		if account.credits.state == "ok" and not util.has_elapsed(account.credits.cycle_end, now) then
			table.insert(credit_accounts, account)
		end
	end

	-- Smallest remaining percentage; ties go to the earliest reset (none last),
	-- then to the first window.
	local tightest: Row? = nil
	local tightest_reset = math.huge
	for _, window in windows do
		local reset = util.parse_iso(window.reset_at) or math.huge
		if
			tightest == nil
			or window.remaining_pct < tightest.remaining_pct
			or (window.remaining_pct == tightest.remaining_pct and reset < tightest_reset)
		then
			tightest = window
			tightest_reset = reset
		end
	end

	local upcoming: Row? = nil
	for _, window in windows do
		local reset = util.parse_iso(window.reset_at)
		if reset ~= nil and reset > now and (upcoming == nil or window.reset_at < upcoming.reset_at) then
			upcoming = window
		end
	end
	local next_reset: Row? = nil
	if upcoming ~= nil then
		local copy = table.clone(upcoming)
		copy.remaining_pct = nil
		next_reset = copy
	end

	local credit_summary: Row? = nil
	if #credit_accounts > 0 then
		local remaining, grant = 0, 0
		local valid_until: string? = nil
		local parts: { Row } = {}
		for _, account in credit_accounts do
			remaining += account.credits.remaining_usd or 0
			grant += account.credits.grant_usd or 0
			local cycle_end = account.credits.cycle_end
			if type(cycle_end) == "string" and (valid_until == nil or cycle_end < valid_until) then
				valid_until = cycle_end
			end
			table.insert(parts, {
				account_id = account.id,
				vendor = account.vendor,
				label = account.label,
				remaining_usd = account.credits.remaining_usd,
			})
		end
		credit_summary = {
			remaining_usd = util.round(remaining, 2),
			grant_usd = util.round(grant, 2),
			valid_until = valid_until,
			parts = parts,
		}
	end

	local openrouter_usd = nil
	for _, balance in balances do
		if balance.state == "ok" then
			openrouter_usd = balance.balance_usd
			break
		end
	end

	local providers: { [string]: boolean } = {}
	local provider_count = 0
	for _, account in valid do
		if not providers[account.vendor] then
			providers[account.vendor] = true
			provider_count += 1
		end
	end

	return {
		tightest = tightest,
		next_reset = next_reset,
		credits = credit_summary,
		openrouter_usd = openrouter_usd,
		accounts = #valid,
		providers = provider_count,
	}
end

-- The status payload. `openrouter_available` exposes an automatically
-- detected OpenRouter key before its first cached fetch; explicit false in
-- settings always hides it. `extra_issues` follow settings.issues.
function payload.build(
	settings: Settings,
	cache: Cache,
	now: number,
	refreshing: boolean,
	openrouter_available: boolean,
	extra_issues: { Issue }
): Payload
	local sources: { [string]: any } = if type(cache.sources) == "table" then cache.sources else {}
	local intervals = settings.intervals
	local accounts: { Row } = {}
	local is_due = false
	local updated_at: string? = nil
	local attempted_at: string? = nil
	-- Status timestamps are normalized to UTC, so lexical order is time order.
	local function latest(previous: string?, value: any): string?
		return if type(value) == "string" and (previous == nil or value > previous) then value else previous
	end
	local function mark_read(source: Row)
		updated_at = latest(updated_at, source.fetched_at)
		attempted_at = latest(attempted_at, source.attempted_at)
	end
	for _, entry in settings.entries do
		if entry.kind == "invalid" then
			table.insert(accounts, invalid_account(entry))
			continue
		end
		local spec = entry :: AccountSpec
		local limits_record = record_for(sources, spec.id .. ":limits", spec.vendor)
		local credits_record = record_for(sources, spec.id .. ":credits", spec.vendor)
		local usage, estimate = limits(limits_record), credits(spec, credits_record)
		mark_read(usage)
		mark_read(estimate)
		table.insert(accounts, {
			id = spec.id,
			vendor = spec.vendor,
			label = spec.label,
			plan = spec.plan or (if limits_record ~= nil then limits_record.plan else nil),
			limits = usage,
			credits = estimate,
		})
		is_due = is_due
			or due.record_is_due("windows", spec.vendor, limits_record, intervals, now, "due")
			or due.record_is_due("costs", spec.vendor, credits_record, intervals, now, "due")
	end

	local balances: { Row } = {}
	local balance = record_for(sources, "openrouter", "openrouter")
	if settings.openrouter == true or (settings.openrouter == nil and (openrouter_available or balance ~= nil)) then
		local values: Row = balance or {}
		local row = status(balance)
		row.id = "openrouter"
		row.vendor = "openrouter"
		row.label = "OpenRouter"
		row.key_name = values.key_name
		row.key_service = values.key_service
		row.balance_usd = money(values.balance_usd)
		mark_read(row)
		table.insert(balances, row)
		is_due = is_due or due.record_is_due("balance", "openrouter", balance, intervals, now, "due")
	end

	local issues: { Row } = {}
	for _, issue in settings.issues do
		table.insert(issues, { field = issue.field, reason = issue.reason })
	end
	for _, issue in extra_issues do
		table.insert(issues, { field = issue.field, reason = issue.reason })
	end

	return {
		kind = payload.KIND,
		schema = payload.SCHEMA,
		version = payload.VERSION,
		generated_at = util.iso_utc(now),
		updated_at = updated_at,
		attempted_at = attempted_at,
		due = is_due,
		refreshing = refreshing,
		accounts = accounts,
		balances = balances,
		config_issues = issues,
		summary = summary(accounts, balances, now),
	}
end

return payload
