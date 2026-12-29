--!strict
-- Organization API spend per UTC day and for the reporting cycle, not a
-- balance. Sums use exact decimals.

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

-- Whose organization an account's spend report covers, by vendor. A vendor
-- without an entry has no report.
costs.PROVIDERS = { claude = "anthropic", codex = "openai" } :: { [string]: string }
costs.MAX_PAGES = 20
-- The UTC days a read covers, today included: the most one Anthropic request
-- may span, and never less than the current reporting cycle so far.
costs.DAYS = 31
costs.ANTHROPIC_URL = "https://api.anthropic.com/v1/organizations/analytics/cost"
costs.OPENAI_URL = "https://api.openai.com/v1/organization/costs"

local DAY_SECONDS = 86400

local function amount(value: any): Dec
	local parsed = decimal.parse(value)
	if parsed == nil then
		error("Invalid cost amount", 0)
	end
	return parsed
end

local function rows_of(page: { [string]: any }): { any }
	local rows = page.data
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

-- Exact sums for days with costs and for the reporting cycle. The two
-- bounds are UTC midnights; individual rows may start at other times.
type Sums = { from: number, cycle_start: number, cycle: Dec, days: { Dec } }

local function sums_from(from: number, cycle_start: number): Sums
	return { from = from, cycle_start = cycle_start, cycle = decimal.zero(), days = table.create(costs.DAYS) }
end

local function add_cost(sums: Sums, day: number, value: Dec)
	local index = (day - sums.from) // DAY_SECONDS + 1
	if index < 1 or index > costs.DAYS then
		return
	end
	local so_far = sums.days[index]
	sums.days[index] = if so_far == nil then value else decimal.add(so_far, value)
	if day >= sums.cycle_start then
		sums.cycle = decimal.add(sums.cycle, value)
	end
end

-- Round the cycle total and each day independently, once per sum.
local function rounded(sums: Sums): (number, { number })
	local daily = table.create(costs.DAYS, 0)
	for index, day in sums.days do
		daily[index] = finite_total(day)
	end
	return finite_total(sums.cycle), daily
end

-- USD analytics costs (in cents) since `cycle_start` and per day from `from`,
-- plus data_refreshed_at. A day without costs has no row. Raises on invalid
-- shapes, days or amounts.
function costs.parse_anthropic(
	pages: { { [string]: any } },
	from: number,
	cycle_start: number
): (number, { number }, string?)
	local sums = sums_from(from, cycle_start)
	for _, page in pages do
		local rows = rows_of(page)
		for index = 1, #rows do
			local row = rows[index]
			if not util.is_object(row) then
				error("Invalid cost row", 0)
			end
			local cost = row.cost
			local day = util.parse_iso(row.starting_at)
			if not util.is_object(cost) or day == nil then
				error("Invalid cost row", 0)
			end
			if cost.currency == "USD" then
				add_cost(sums, day, decimal.shift(amount(cost.amount), -2))
			end
		end
	end
	local refreshed = if pages[1] ~= nil then util.parse_iso(pages[1].data_refreshed_at) else nil
	local spent, daily = rounded(sums)
	return spent, daily, if refreshed ~= nil then util.iso_utc(refreshed) else nil
end

-- USD amounts of the daily buckets on every page, since `cycle_start` and per
-- day from `from`. Raises on invalid shapes, days or amounts.
function costs.parse_openai(pages: { { [string]: any } }, from: number, cycle_start: number): (number, { number })
	local sums = sums_from(from, cycle_start)
	for _, page in pages do
		local buckets = rows_of(page)
		for index = 1, #buckets do
			local bucket = buckets[index]
			if not util.is_object(bucket) then
				error("Invalid cost bucket", 0)
			end
			local results = bucket.results
			local day = util.finite(bucket.start_time)
			if not util.is_list(results) or day == nil then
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
					add_cost(sums, day, amount(value.value))
				end
			end
		end
	end
	return rounded(sums)
end

local function with_metadata(metadata: { [string]: any }, extra: { [string]: any }): { [string]: any }
	local data = table.clone(metadata)
	for key, value in extra do
		data[key] = value
	end
	return data
end

-- Reads the last DAYS UTC days of paginated API spending, including today.
-- The same read supplies the cycle total and the days before the cycle.
function costs.fetch(
	deps: Deps,
	spec: AccountSpec,
	timeout_ms: number,
	now: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?
)
	local vendor = spec.vendor
	local provider = costs.PROVIDERS[vendor]
	local credits = spec.credits
	if credits == nil then
		done(result.make("not-configured", nil, nil, { provider = provider }))
		return
	end
	local start, finish = cycles.bounds(credits.cycle_day, now)
	local today = now // DAY_SECONDS * DAY_SECONDS
	local from = today - (costs.DAYS - 1) * DAY_SECONDS
	local metadata = {
		provider = provider,
		key_name = credits.key_name,
		key_service = if credits.keychain ~= nil then credits.keychain.service else nil,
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
			-- Daily rows need an end, and today's row one past today.
			base_url = costs.ANTHROPIC_URL
				.. "?starting_at="
				.. util.iso_utc(from)
				.. "&ending_at="
				.. util.iso_utc(today + DAY_SECONDS)
				.. "&time_bucket_width=1d&limit=1000"
			headers = {
				{ name = "x-api-key", value = key },
				{ name = "anthropic-version", value = "2023-06-01" },
				{ name = "anthropic-beta", value = "analytics-usage-cost-2026-08-24" },
			}
		else
			base_url = costs.OPENAI_URL
				.. "?start_time="
				.. string.format("%d", from)
				.. "&bucket_width=1d&limit="
				.. tostring(costs.DAYS)
			headers = { { name = "Authorization", value = "Bearer " .. key } }
		end

		local pages: { { [string]: any } } = {}

		local function summarize()
			local ok, spent, daily, data_as_of = pcall(function(): (number, { number }, string?)
				if vendor == "claude" then
					return costs.parse_anthropic(pages, from, start)
				end
				return costs.parse_openai(pages, from, start)
			end)
			if not ok then
				done(result.make("error", "bad-response", nil, table.clone(metadata)))
				return
			end
			done(result.make(
				"ok",
				nil,
				nil,
				with_metadata(metadata, {
					spent_usd = spent,
					data_as_of = data_as_of,
					daily_from = util.iso_utc(from),
					daily_usd = daily,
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
				if not util.truthy(page.has_more) then
					summarize()
					return
				end
				if #pages >= costs.MAX_PAGES or cursor == nil or cursor == "" then
					done(result.make("error", "bad-response", nil, table.clone(metadata)))
					return
				end
				request(base_url .. "&page=" .. util.pct_encode(cursor))
			end)
		end

		request(base_url)
	end)
end

return costs
