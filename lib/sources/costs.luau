--!strict
-- Subscription API grant estimates from organization spending, not cash
-- balances (port of ai_limits/sources/costs.py). Sums are exact decimals.

local cycles = require("../cycles")
local decimal = require("../decimal")
local http = require("../http")
local result = require("../result")
local secrets = require("../secrets")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type AccountSpec = types.AccountSpec
type SourceResult = types.SourceResult
type Dec = decimal.Dec

local costs = {}

costs.MAX_PAGES = 20
costs.ANTHROPIC_URL = "https://api.anthropic.com/v1/organizations/analytics/cost"
costs.OPENAI_URL = "https://api.openai.com/v1/organization/costs"

local function amount(value: any): Dec
	local parsed = decimal.parse(value)
	if parsed == nil then
		error("Invalid cost amount", 0)
	end
	return parsed
end

local function rows_of(page: { [string]: any }): { any }
	local rows = page.data
	if rows == nil then
		return {}
	end
	if not util.is_list(rows) then
		error("Invalid cost data", 0)
	end
	return rows
end

local function finite_total(total: Dec): number
	local dollars = decimal.to_cents(total)
	if util.finite(dollars) == nil then
		error("Invalid cost amount", 0)
	end
	return dollars
end

-- USD analytics costs, summed in cents and rounded once; plus data_refreshed_at.
-- Raises on invalid shapes or amounts.
function costs.parse_anthropic(pages: { { [string]: any } }): (number, string?)
	local total = decimal.zero()
	for _, page in pages do
		local rows = rows_of(page)
		for index = 1, #rows do
			local row = rows[index]
			local cost = if util.is_object(row) then row.cost else nil
			if not util.is_object(cost) then
				error("Invalid cost row", 0)
			end
			if cost.currency == "USD" then
				total = decimal.add(total, decimal.shift(amount(cost.amount), -2))
			end
		end
	end
	local refreshed = if pages[1] ~= nil then util.parse_iso(pages[1].data_refreshed_at) else nil
	return finite_total(total), if refreshed ~= nil then util.iso_utc(refreshed) else nil
end

-- USD amounts across every daily bucket and page. Raises on invalid shapes.
function costs.parse_openai(pages: { { [string]: any } }): number
	local total = decimal.zero()
	for _, page in pages do
		local buckets = rows_of(page)
		for index = 1, #buckets do
			local bucket = buckets[index]
			local results = if util.is_object(bucket) then bucket.results else nil
			if not util.is_list(results) then
				error("Invalid cost bucket", 0)
			end
			for result_index = 1, #results do
				local entry = results[result_index]
				local value = if util.is_object(entry) then entry.amount else nil
				if not util.is_object(value) then
					error("Invalid cost result", 0)
				end
				local currency = value.currency
				if type(currency) == "string" and string.lower(currency) == "usd" then
					total = decimal.add(total, amount(value.value))
				end
			end
		end
	end
	return finite_total(total)
end

local function with_metadata(metadata: { [string]: any }, extra: { [string]: any }): { [string]: any }
	local data = table.clone(metadata)
	for key, value in extra do
		data[key] = value
	end
	return data
end

-- Estimates the configured grant minus this cycle's paginated API spending.
function costs.fetch(
	deps: Deps,
	spec: AccountSpec,
	timeout_ms: number,
	now: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?
)
	local vendor = spec.vendor
	local provider = if vendor == "claude" then "anthropic" else "openai"
	local credits = spec.credits
	if credits == nil then
		done(result.make("not-configured", nil, nil, { provider = provider }))
		return
	end
	local start, finish = cycles.bounds(credits.cycle_day, now)
	local metadata = {
		provider = provider,
		key_name = credits.key_name,
		key_service = if credits.keychain ~= nil then credits.keychain.service else nil,
		grant_usd = util.round(credits.grant_usd, 2),
		cycle_start = util.iso_utc(start),
		cycle_end = util.iso_utc(finish),
	}

	secrets.read(deps, credits.key_name, credits.keychain, function(key, state, reason)
		if state ~= nil then
			done(result.make(state, reason, nil, table.clone(metadata)))
			return
		end
		if key == nil then
			done(result.make("no-credentials", "admin-key-missing", nil, table.clone(metadata)))
			return
		end

		local base_url: string
		local headers: { http.Header }
		if vendor == "claude" then
			base_url = costs.ANTHROPIC_URL .. "?starting_at=" .. util.iso_utc(start) .. "&limit=1000"
			headers = {
				{ name = "x-api-key", value = key },
				{ name = "anthropic-version", value = "2023-06-01" },
				{ name = "anthropic-beta", value = "analytics-usage-cost-2026-08-24" },
			}
		else
			base_url = costs.OPENAI_URL
				.. "?start_time="
				.. string.format("%d", start)
				.. "&bucket_width=1d&limit=31"
			headers = { { name = "Authorization", value = "Bearer " .. key } }
		end

		local pages: { { [string]: any } } = {}

		local function summarize()
			local ok, spent, data_as_of = pcall(function(): (number, string?)
				if vendor == "claude" then
					return costs.parse_anthropic(pages)
				end
				return costs.parse_openai(pages), nil
			end)
			if not ok then
				done(result.make("error", "bad-response", nil, table.clone(metadata)))
				return
			end
			local remaining, over_grant = cycles.estimate_remaining(credits.grant_usd, spent)
			done(result.make(
				"ok",
				nil,
				nil,
				with_metadata(metadata, {
					spent_usd = spent,
					remaining_usd = remaining,
					over_grant = over_grant,
					data_as_of = data_as_of,
				})
			))
		end

		local function request(url: string)
			if alive ~= nil and not alive() then
				done(result.make("timeout"))
				return
			end
			http.get_json(deps, url, headers, timeout_ms, function(page, failure)
				if failure ~= nil then
					if failure.status == 401 or failure.status == 403 then
						done(result.make("error", "key-rejected", failure.status, table.clone(metadata)))
					else
						done(result.make(failure.state, failure.reason, failure.status, table.clone(metadata)))
					end
					return
				end
				if not util.is_object(page) then
					done(result.make("error", "bad-response", nil, table.clone(metadata)))
					return
				end
				table.insert(pages, page)
				local next_page = page.next_page
				local cursor = if type(next_page) == "string"
					then next_page
					elseif type(next_page) == "number" then tostring(next_page)
					else nil
				if #pages >= costs.MAX_PAGES or not util.truthy(page.has_more) or not util.truthy(next_page) or cursor == nil then
					summarize()
					return
				end
				request(base_url .. "&page=" .. util.pct_encode(cursor))
			end)
		end

		request(base_url)
	end)
end

return costs
