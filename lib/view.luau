--!strict
-- The AI Limits panel (block `ai-limits.panel`): the K4 payload as a page of
-- Tern nodes. A head row, a stats strip of what is known, Overview/Details
-- tabs, the active view, and the key legend in the dock. The page and the
-- legend sit in a centered column (role `ai-limits.page`). Overview lays the
-- accounts and the OpenRouter balance out in rows of at most four cards that
-- wrap by the panel's own width (panel.css). An account card shows each
-- window's bar with a tick at even pace, when it resets and where its pace
-- leads, then the trend of its main window since it opened (lib/history).
-- `new(ui)` takes `tern.ui`, so tests can render the view with a stub.

local due = require("./due")
local format = require("./format")
local history = require("./history")
local pace = require("./pace")
local types = require("./types")
local util = require("./util")

type UI = typeof(tern.ui)
type F = format.F
type Level = format.Level
type Payload = { [string]: any }

-- The panel's own state: which tab shows and the source Details selects.
export type PanelState = { tab: string, selected: string? }

-- What a render needs besides the payload: whether a refresh runs, the
-- `openrouter` setting (nil: read the balance once a key is stored), the
-- readings the trend charts draw and the intervals Details counts down.
export type RenderOpts = {
	refreshing: boolean,
	openrouter: boolean?,
	history: history.History?,
	intervals: types.Intervals?,
}

export type View = {
	render: (payload: Payload, state: PanelState, f: F, opts: RenderOpts) -> BlockView,
}

local T = format.text
local VIEW_TONE = format.VIEW_TONE

-- The span token of a value at a level: only what needs attention is colored.
local VALUE_TOKEN: { [string]: string } = { bad = "error", warn = "warning", muted = "muted" }

-- Key legends: a key, then what it does ("" when the next key shares it).
local LEGEND: { { string } } = { { "tab", "views" }, { "r", "refresh" }, { "esc", "close" } }
local DETAILS_LEGEND: { { string } } =
	{ { "tab", "views" }, { "up", "" }, { "down", "select" }, { "r", "refresh" }, { "esc", "close" } }

-- Roles panel.css styles: the centered column, the stats panel and the card
-- rows. A row of four holds two pairs, so it breaks into 2 × 2 before one
-- column; a row's `mark` is its card count. A gauge's reset or expiry time
-- is a caption under its bar, a trend chart sits at its own height, and the
-- OpenRouter balance is its card's large figure.
local PAGE_ROLE = "ai-limits.page"
local STATS_ROLE = "ai-limits.stats"
local TREND_ROLE = "ai-limits.trend"
local CARDS_ROLE = "ai-limits.cards"
local ROW_ROLE = "ai-limits.row"
local PAIR_ROLE = "ai-limits.pair"
local DUE_ROLE = "ai-limits.due"
local FIGURE_ROLE = "ai-limits.figure"
local VIEW_ID = "main.page.view"
local ROW_MAX = 4

local function list(value: any): { any }
	return if type(value) == "table" then value else {}
end

-- `node` with `props` merged into its props.
local function with(node: Node, props: { [string]: any }): Node
	local p: { [string]: any } = node.p or {}
	for k, v in props do
		p[k] = v
	end
	node.p = p
	return node
end

-- `base`, or `base` plus a counter when `used` already has it.
local function unique(used: { [string]: boolean }, base: string): string
	local key = base
	local n = 1
	while used[key] do
		n += 1
		key = base .. "_" .. tostring(n)
	end
	used[key] = true
	return key
end

-- A node key from an account id: node ids join keys with ".", so characters
-- outside [A-Za-z0-9_:-] become "_".
local function node_key(used: { [string]: boolean }, id: string): string
	return unique(used, (string.gsub(id, "[^%w_:%-]", "_")))
end

local function provider_icon(vendor: any): string
	return if vendor == "claude"
		then "provider-anthropic"
		elseif vendor == "codex" then "provider-openai"
		elseif vendor == "openrouter" then "provider:openrouter"
		else "warn"
end

-- Whether a source's state asks the user to do something.
local function needs_attention(state: format.StateText): boolean
	return state.level == "bad" or state.level == "warn"
end

-- The balances to draw. With `openrouter` unset and no key stored the
-- payload has none; next to the accounts the panel still shows OpenRouter,
-- not configured, with the hint that says how to store the key.
local function balances_of(payload: Payload, openrouter: boolean?): { any }
	local balances = list(payload.balances)
	if #balances == 0 and openrouter == nil and #list(payload.accounts) > 0 then
		return {
			{
				id = "openrouter",
				vendor = "openrouter",
				key_name = "AI_LIMITS_OPENROUTER_KEY",
				state = "not-configured",
				reason = "openrouter-key-missing",
			},
		}
	end
	return balances
end

-- One row of the Details tab: a source of numbers or a setting that needs
-- fixing. `record` holds its state and read times, `job` the refresh kind
-- whose interval it follows (nil for a setting), `extra` what the hint adds.
type Source = {
	id: string,
	item: string,
	icon: string,
	description: string,
	state: format.StateText,
	record: { [string]: any },
	job: string?,
	extra: string?,
	account: any,
	setting: boolean,
}

-- Every source in payload order: each account's limits, then its API
-- credits (an invalid account has its settings error alone), the balances,
-- then the settings that need fixing. Row ids are unique.
local function sources(payload: Payload, balances: { any }): { Source }
	local out: { Source } = {}
	local used: { [string]: boolean } = {}
	for i, account in list(payload.accounts) do
		local id = if type(account.id) == "string" then account.id else "account-" .. tostring(i)
		local who = format.account_name(account, true)
		local valid = type(account.credits) == "table"
		local icon = if valid then provider_icon(account.vendor) else "warn"
		local limits = if type(account.limits) == "table" then account.limits else {}
		local ignored: { string } = {}
		for _, name in list(limits.ignored_fields) do
			table.insert(ignored, tostring(name))
		end
		table.insert(out, {
			id = unique(used, id .. ":limits"),
			item = T.details.limits_item(who),
			icon = icon,
			description = format.source_description(account, "limits"),
			state = format.state_text(limits, "limits", account.vendor),
			record = limits,
			job = if valid then "windows" else nil,
			extra = if #ignored > 0 then T.limits.also_had(table.concat(ignored, ", ")) else nil,
			account = account,
			setting = not valid,
		})
		if valid then
			table.insert(out, {
				id = unique(used, id .. ":credits"),
				item = T.details.credits_item(who),
				icon = icon,
				description = format.source_description(account, "credits"),
				state = format.state_text(account.credits, "credits", account.vendor),
				record = account.credits,
				job = "costs",
				account = account,
				setting = false,
			})
		end
	end
	for _, balance in balances do
		table.insert(out, {
			id = unique(used, if type(balance.id) == "string" then balance.id else "openrouter"),
			item = T.details.balance_item,
			icon = provider_icon("openrouter"),
			description = T.source.openrouter(balance.key_name, balance.key_service),
			state = format.state_text(balance, "balance", balance.vendor),
			record = balance,
			job = "balance",
			setting = false,
		})
	end
	for _, issue in list(payload.config_issues) do
		local field = if type(issue.field) == "string" then issue.field else T.hint.unknown_field
		local storage = issue.reason == "storage-error"
		table.insert(out, {
			id = unique(used, "config:" .. field),
			item = if storage then T.details.storage_item(field) else T.details.config_item(field),
			icon = "gear",
			description = if storage then T.source.storage else T.source.config,
			state = { label = T.state.error, level = "bad", hint = format.issue_hint(issue) },
			record = {},
			setting = true,
		})
	end
	return out
end

-- How many sources and settings need attention: the Details tab's count.
local function attention(list_of: { Source }): number
	local n = 0
	for _, source in list_of do
		if needs_attention(source.state) then
			n += 1
		end
	end
	return n
end

-- The source Details selects: `wanted` while it is listed, else the first
-- that needs attention, else the first.
local function pick(list_of: { Source }, wanted: string?): Source?
	local first: Source? = nil
	for _, source in list_of do
		if source.id == wanted then
			return source
		end
		if first == nil and needs_attention(source.state) then
			first = source
		end
	end
	return first or list_of[1]
end

local M = {}

-- The node id of the tab strip, for the block's `select` events.
M.TABS_ID = "main.page.tabs"
-- The node id of the Details table, for its `select` events.
M.SOURCES_ID = VIEW_ID .. ".list.sources"

-- The row ids of the Details tab in order, and the one it selects for
-- `wanted`: what the block's ↑ and ↓ move through.
function M.source_ids(payload: Payload, openrouter: boolean?, wanted: string?): ({ string }, string?)
	local listed = sources(payload, balances_of(payload, openrouter))
	local ids: { string } = {}
	for _, source in listed do
		table.insert(ids, source.id)
	end
	local selected = pick(listed, wanted)
	return ids, if selected ~= nil then selected.id else nil
end

-- How many cards each row of the grid holds: rows of at most four, as even
-- as the count allows (5 → 3 + 2, 7 → 4 + 3, 9 → 3 + 3 + 3).
function M.row_sizes(count: number): { number }
	local rows = math.ceil(count / ROW_MAX)
	local sizes: { number } = {}
	for i = 1, rows do
		sizes[i] = count // rows + (if i <= count % rows then 1 else 0)
	end
	return sizes
end

function M.new(ui: UI): View
	local function note(key: string, text: string, token: string?): Node
		return ui.node("text", { key = key, spans = { ui.span(text, token or "muted") } })
	end

	-- A value in mono, colored by its level ("12% left").
	local function value_spans(text: string, level: Level): { Span }
		local token = VALUE_TOKEN[level]
		return { ui.span(text, if token ~= nil then "mono " .. token else "mono") }
	end

	-- One level: the label and its value on a line, the bar under them when
	-- there is a value to draw (with a tick at even pace when the level runs
	-- on a clock), then when it resets or expires. The value keeps its width
	-- and the label gives way, so every value ends at the card's edge and
	-- every time starts under the bar, whatever the width.
	local function gauge(
		key: string,
		label: Node,
		value: number?,
		spans: { Span },
		level: Level,
		due: { Span }?,
		mark: { [string]: any }?
	): Node
		local children: { Node } = {
			ui.node("row", { key = "line", justify = "between", align = "baseline", gap = "md" }, {
				with(label, { key = "label", truncate = "end" }),
				ui.node("text", { key = "value", spans = spans, wrap = "none", basis = "content" }),
			}),
		}
		if value ~= nil then
			table.insert(
				children,
				ui.node("meter", {
					key = "bar",
					value = value,
					size = "md",
					tone = VIEW_TONE[level],
					marks = if mark ~= nil then { mark } else nil,
				})
			)
		end
		if due ~= nil then
			table.insert(children, ui.node("text", { key = "due", role = DUE_ROLE, spans = due }))
		end
		return ui.node("col", { key = key, gap = "xs" }, children)
	end

	-- The tick on a bar of what is left where even use would have it by now:
	-- at the share of the window (or cycle) still to come.
	local function pace_mark(elapsed: number?): { [string]: any }?
		if elapsed == nil then
			return nil
		end
		local left = 1 - elapsed
		return { at = left, title = T.pace.mark(math.round(left * 100)) }
	end

	-- When a window resets and where its use leads at the same rate:
	-- "resets Wed 17:59 · in 2 d 4 h · runs out in ~14 h", the projection in
	-- warning when the limit runs out before the reset.
	local function window_due(window: any, p: pace.Pace?, f: F): { Span }?
		local at = f.reset(window.reset_at)
		if at == nil then
			return nil
		end
		local spans: { Span } = { ui.span(T.resets(at) .. " · " .. f.countdown(window.reset_at), "muted") }
		if p ~= nil and p.runs_out ~= nil then
			table.insert(spans, ui.span(" · ", "muted"))
			table.insert(spans, ui.span(T.pace.runs_out(f.approx(p.runs_out - f.now)), "warning"))
		elseif p ~= nil and p.at_reset ~= nil then
			table.insert(spans, ui.span(" · " .. T.pace.at_reset(math.round((1 - p.at_reset) * 100)), "muted"))
		end
		return spans
	end

	-- The x labels of a trend: the day (or, for a span under two days, the
	-- hour) at each point where it changes, blank elsewhere.
	local function axis(s: history.Series, f: F): { string }
		local by_day = s.duration >= 2 * 86400
		local labels: { string } = {}
		local previous: string? = nil
		for i = 0, history.SLOTS do
			local t = s.start + i * s.step
			local tick = if by_day then f.weekday(t) else f.hour(t)
			table.insert(labels, if previous ~= nil and tick ~= previous then tick else "")
			previous = tick
		end
		return labels
	end

	-- How the account's main window went since it opened: what was left at
	-- each point beside even pace, from 100% at the start to 0 at the reset.
	-- The x axis spans the whole window, so the line ends at now and the rest
	-- of the window lies ahead of it. Nil without a reading of that window.
	local function trend(account: any, windows: { any }, f: F, h: history.History?): Node?
		if h == nil or type(account.id) ~= "string" then
			return nil
		end
		local window = history.primary(windows)
		if window == nil then
			return nil
		end
		local s = history.series(h, account.id, window, f.now)
		if s == nil then
			return nil
		end
		local left: { { [string]: any } } = {}
		local even: { { [string]: any } } = {}
		for i = 0, history.SLOTS do
			local t = s.start + i * s.step
			local paced = 100 * (1 - i / history.SLOTS)
			local value = s.values[i + 1]
			local stamp = f.stamp(t)
			local title = if value ~= nil
				then T.trend.point(stamp, math.round(value), math.round(paced))
				else T.trend.ahead(stamp, math.round(paced))
			table.insert(left, { value = value, title = title })
			table.insert(even, { value = paced, title = title })
		end
		local name = format.window_label(window)
		return ui.node("col", { key = "trend", gap = "xs" }, {
			note("since", T.trend.since(name, f.stamp(s.start))),
			ui.node("chart", {
				key = "chart",
				role = TREND_ROLE,
				kind = "line",
				size = "sm",
				min = 0,
				max = 100,
				unit = "%",
				labels = axis(s, f),
				series = {
					{ label = T.trend.left, token = VIEW_TONE[format.level(window.remaining_pct)], values = left },
					{ label = T.trend.even, token = "muted", values = even },
				},
				aria = T.trend.aria(name),
			}),
		})
	end

	-- A balance over the last week: its amount at each point, the area under
	-- it filled, the latest amount beside its end. Nil without a reading.
	local function balance_trend(balance: any, f: F, h: history.History?): Node?
		if h == nil or type(balance.id) ~= "string" then
			return nil
		end
		local s = history.balance_series(h, balance.id, f.now)
		if s == nil then
			return nil
		end
		local values: { { [string]: any } } = {}
		for i = 0, history.SLOTS do
			local value = s.values[i + 1]
			local stamp = f.stamp(s.start + i * s.step)
			table.insert(values, {
				value = value,
				title = if value ~= nil then T.balance.point(stamp, f.money(value)) else stamp,
			})
		end
		return ui.node("col", { key = "trend", gap = "xs" }, {
			note("since", T.balance.trend),
			ui.node("chart", {
				key = "chart",
				role = TREND_ROLE,
				kind = "area",
				size = "sm",
				unit = "$",
				labels = axis(s, f),
				series = values,
				last = f.money(s.values[s.last]),
				aria = T.balance.aria,
			}),
		})
	end

	-- What a balance went down by across its readings and, once they cover a
	-- day, how long it lasts at that rate: "$2.40 spent in 3 d · lasts ~9 d
	-- at this rate". Nil before an hour of readings or a cent spent.
	local function balance_spend(balance: any, amount: number, f: F, h: history.History?): Node?
		if h == nil or type(balance.id) ~= "string" then
			return nil
		end
		local spend = history.spend(h, balance.id)
		if spend == nil or spend.seconds < 3600 or spend.spent < 0.005 then
			return nil
		end
		local text = T.balance.spent(f.money(spend.spent), f.approx(spend.seconds))
		if spend.seconds >= 86400 and amount > 0 then
			text ..= " · " .. T.balance.lasts(f.approx(amount / (spend.spent / spend.seconds)))
		end
		return ui.node("text", { key = "spend", role = DUE_ROLE, spans = { ui.span(text, "muted") } })
	end

	local function label(text: string, title: string?): Node
		return ui.node("text", { spans = { ui.span(text) }, title = title or text })
	end

	local function head(payload: Payload, f: F, refreshing: boolean): Node
		local summary = if type(payload.summary) == "table" then payload.summary else {}
		local facts: { string } = {}
		local accounts = util.finite(summary.accounts) or 0
		if accounts > 0 then
			table.insert(facts, T.counts(accounts, util.finite(summary.providers) or 0))
		end
		local since = f.since(payload.updated_at)
		table.insert(facts, if since ~= nil then T.updated(since) else T.not_read)
		local controls: { Node } = {}
		if refreshing then
			table.insert(controls, with(ui.badge(T.refreshing, "pending"), { key = "busy" }))
		end
		table.insert(
			controls,
			ui.button(T.refresh, {
				key = "refresh",
				icon = "repeat",
				keys = { "r" },
				busy = refreshing,
				actions = { click = "refresh" },
			})
		)
		local meta = "   " .. table.concat(facts, " · ")
		return ui.node("row", { key = "head", justify = "between", align = "center" }, {
			ui.node("text", { key = "title", spans = { ui.span(T.title, "title"), ui.span(meta, "muted") } }),
			ui.node("row", { key = "end", gap = "sm", align = "center" }, controls),
		})
	end

	-- The credits tile: the summed estimate, else why there is none.
	local function credits_tile(payload: Payload, summary: { [string]: any }, f: F): { [string]: any }?
		local credits = summary.credits
		if type(credits) == "table" then
			local per_vendor: { [string]: number } = {}
			for _, part in list(credits.parts) do
				local vendor = tostring(part.vendor)
				per_vendor[vendor] = (per_vendor[vendor] or 0) + 1
			end
			local parts: { string } = {}
			for _, part in list(credits.parts) do
				local name = if (per_vendor[tostring(part.vendor)] or 0) > 1
					then format.account_name(part, true)
					else format.vendor_name(part.vendor, true)
				table.insert(parts, T.credits.part(name, f.money(part.remaining_usd)))
			end
			return {
				label = T.tile.credits,
				value = T.credits.approximate(f.money(credits.remaining_usd)),
				sub = T.of(f.money(credits.grant_usd)) .. " · " .. table.concat(parts, " · "),
				title = T.credits.tip,
			}
		end
		local configured, missing = 0, 0
		for _, account in list(payload.accounts) do
			local c = account.credits
			if type(c) == "table" and c.state ~= "not-configured" then
				configured += 1
				if c.reason == "admin-key-missing" then
					missing += 1
				end
			end
		end
		if configured == 0 then
			return nil
		end
		local sub: { Span } = if missing > 0
			then { ui.span(T.credits.keys_missing(missing), "warning") }
			else { ui.span(T.credits.not_connected) }
		return { label = T.tile.credits, value = T.tile.none, tone = VIEW_TONE.muted, sub = sub, title = T.credits.tip }
	end

	-- At most four tiles, each only when the payload has something for it.
	local function stats(payload: Payload, balances: { any }, f: F): Node?
		local summary = if type(payload.summary) == "table" then payload.summary else {}
		local items: { { [string]: any } } = {}

		if #list(payload.accounts) > 0 then
			local tightest = summary.tightest
			local pct = if type(tightest) == "table" then util.finite(tightest.remaining_pct) else nil
			if pct ~= nil then
				table.insert(items, {
					label = T.tile.tightest,
					value = { ui.span(tostring(math.round(pct)) .. "%"), ui.span(" " .. T.left, "muted") },
					sub = format.account_name(tightest, true) .. " · " .. format.window_label(tightest),
					tone = VIEW_TONE[format.level(pct)],
				})
			else
				table.insert(items, { label = T.tile.tightest, value = T.tile.none, tone = VIEW_TONE.muted })
			end

			local reset = summary.next_reset
			if type(reset) == "table" then
				table.insert(items, {
					label = T.tile.next_reset,
					value = f.countdown(reset.reset_at),
					sub = (f.reset(reset.reset_at) or T.tile.none)
						.. " · "
						.. format.vendor_name(reset.vendor, true)
						.. " · "
						.. format.window_label(reset),
				})
			else
				table.insert(items, { label = T.tile.next_reset, value = T.tile.none, tone = VIEW_TONE.muted })
			end

			local credits = credits_tile(payload, summary, f)
			if credits ~= nil then
				table.insert(items, credits)
			end
		end

		local balance = balances[1]
		if balance ~= nil then
			local amount = util.finite(balance.balance_usd)
			if balance.state == "ok" and amount ~= nil then
				table.insert(items, { label = format.vendor_name("openrouter"), value = f.money(amount), sub = T.balance.account })
			else
				local state = format.state_text(balance, "balance", balance.vendor)
				table.insert(items, {
					label = format.vendor_name("openrouter"),
					value = T.tile.none,
					tone = VIEW_TONE.muted,
					sub = { ui.span(state.label, VALUE_TOKEN[state.level]) },
					title = state.hint,
				})
			end
		end

		if #items == 0 then
			return nil
		end
		return ui.node("stats", { key = "stats", role = STATS_ROLE, items = items })
	end

	local function tabs(state: PanelState, listed: { Source }): Node
		local count = attention(listed)
		local details: { Span } = if count > 0
			then { ui.span(T.tabs.details .. " "), ui.span(tostring(count), "warning") }
			else { ui.span(T.tabs.details) }
		local items: { { id: string, label: Spans } } = {
			{ id = "overview", label = T.tabs.overview },
			{ id = "details", label = details },
		}
		return ui.node("tabs", { key = "tabs", active = state.tab, items = items })
	end

	-- The credits of an account card (Hermes creditsRow): the estimate with
	-- its bar, or the state; then the notes that go with it.
	local function credits_rows(body: { Node }, account: any, f: F)
		local credits = account.credits
		local state = format.state_text(credits, "credits", account.vendor)
		local remaining, grant = util.finite(credits.remaining_usd), util.finite(credits.grant_usd)
		local ratio: number? = nil
		local level: Level = "muted"
		local spans: { Span }
		local due: { Span }? = nil
		if remaining ~= nil and grant ~= nil then
			if grant > 0 then
				ratio = math.clamp(remaining / grant, 0, 1)
				level = format.level((ratio :: number) * 100)
			end
			local cycle = f.cycle(credits.cycle_end)
			if cycle ~= nil then
				due = { ui.span(T.credits.expires(cycle) .. " · " .. f.countdown(credits.cycle_end), "muted") }
			end
			spans = value_spans(T.credits.value(f.money(remaining), f.money(grant)), level)
		else
			spans = { ui.span(state.label, VALUE_TOKEN[state.level]) }
		end
		table.insert(
			body,
			gauge("credits", label(T.credits.row, T.credits.tip), ratio, spans, level, due, pace_mark(pace.cycle(credits, f.now)))
		)
		if remaining == 0 and grant ~= nil then
			table.insert(body, note("zero", T.credits.zero))
		end
		if state.hint ~= nil then
			table.insert(body, note("credits-hint", state.hint))
		end
	end

	-- One account as a card (Hermes accountGroup): its usage windows, the
	-- trend of its main window, then its API credits, then notes. A failed
	-- read puts the state in a badge at the head's end and its hint in the
	-- body.
	local function account_card(account: any, key: string, id: string, f: F, h: history.History?): Node
		local limits = if type(account.limits) == "table" then account.limits else {}
		local windows = list(limits.windows)
		local body: { Node } = {}

		local status: Node? = nil
		if limits.state ~= "ok" and limits.state ~= "no-session" then
			local state = format.state_text(limits, "limits", account.vendor)
			status = with(ui.badge(state.label, VIEW_TONE[state.level]), { key = "status" })
			if state.hint ~= nil then
				table.insert(body, note("status-hint", state.hint))
			end
		end

		if limits.state == "no-session" then
			table.insert(body, gauge("session", label(T.window.session), nil, { ui.span(T.no_session, "muted") }, "muted"))
		end
		for i, window in windows do
			local pct = util.finite(window.remaining_pct)
			local level: Level = format.level(pct)
			local text = if pct ~= nil then T.pct_left(pct) else T.no_session
			local p = pace.window(window, f.now)
			table.insert(
				body,
				gauge(
					"w" .. tostring(i),
					label(format.window_label(window)),
					if pct ~= nil then pct / 100 else nil,
					value_spans(text, level),
					level,
					window_due(window, p, f),
					pace_mark(if p ~= nil then p.elapsed else nil)
				)
			)
		end
		if limits.state == "ok" and #windows == 0 then
			table.insert(body, note("no-windows", T.limits.no_windows))
		end
		local chart = trend(account, windows, f, h)
		if chart ~= nil then
			table.insert(body, chart)
		end

		local credits = account.credits
		if type(credits) == "table" and credits.state ~= "not-configured" then
			credits_rows(body, account, f)
		end

		local extra = limits.extra_usage
		if type(extra) == "table" then
			local used = f.currency(extra.used, extra.currency)
			table.insert(body, note("extra", T.extra_usage(used, f.currency(extra.limit, extra.currency))))
		end
		local codex = limits.codex_credits
		if type(codex) == "table" then
			local value = if codex.unlimited == true
				then T.unlimited
				elseif util.finite(codex.balance) == nil then T.tile.none
				else f.number(codex.balance)
			table.insert(body, note("codex-credits", T.codex_credits(value)))
		end
		local banked = util.finite(limits.banked_resets)
		if account.vendor == "codex" and banked ~= nil then
			table.insert(body, note("banked", T.banked(banked), "success"))
		end

		local props: { [string]: any } = {
			key = key,
			icon = if account.credits == nil then "warn" else provider_icon(account.vendor),
			meta = if type(account.plan) == "string" then account.plan else nil,
		}
		if status ~= nil then
			table.insert(body, status)
			props["end"] = id .. ".status"
		end
		return ui.card(format.account_name(account), body, props)
	end

	-- The OpenRouter balance as a card among the accounts: the amount as the
	-- card's large figure, what it went down by and how long it lasts, its
	-- trend over the last week; else the state. Then the hint that goes with
	-- it.
	local function balance_card(balance: any, key: string, f: F, h: history.History?): Node
		local state = format.state_text(balance, "balance", balance.vendor)
		local amount = util.finite(balance.balance_usd)
		local body: { Node }
		if amount ~= nil then
			body = {
				ui.node("col", { key = "balance", gap = "none" }, {
					ui.node("text", { key = "amount", role = FIGURE_ROLE, spans = { ui.span(f.money(amount)) }, wrap = "none" }),
					note("sub", T.balance.account),
				}),
			}
			local spend = balance_spend(balance, amount, f, h)
			if spend ~= nil then
				table.insert(body, spend)
			end
			local chart = balance_trend(balance, f, h)
			if chart ~= nil then
				table.insert(body, chart)
			end
		else
			body = { gauge("balance", label(T.balance.row), nil, { ui.span(state.label, VALUE_TOKEN[state.level]) }, "muted") }
		end
		if state.hint ~= nil then
			table.insert(body, note("hint", state.hint))
		end
		return ui.card(format.vendor_name(balance.vendor), body, {
			key = key,
			icon = provider_icon(balance.vendor),
			meta = T.payg,
		})
	end

	local function edit_settings(): Node
		return ui.button(T.empty.edit, { key = "edit", icon = "gear", actions = { click = "settings" } })
	end

	-- The cards, accounts then balances, in rows of `M.row_sizes`. Rows are
	-- wrapping rows: panel.css gives every card a 340 px basis, so a row
	-- breaks where the panel's width runs out, and a row of four breaks
	-- between its two pairs first.
	local function grid(accounts: { any }, balances: { any }, f: F, h: history.History?): Node
		local entries: { { account: any, balance: any, key: string } } = {}
		local used: { [string]: boolean } = {}
		for i, account in accounts do
			local id = if type(account.id) == "string" then account.id else "account-" .. tostring(i)
			table.insert(entries, { account = account, key = node_key(used, id) })
		end
		for i, balance in balances do
			local id = if type(balance.id) == "string" then balance.id else "balance-" .. tostring(i)
			table.insert(entries, { balance = balance, key = node_key(used, id) })
		end
		local function card(i: number, parent: string): Node
			local entry = entries[i]
			return if entry.account ~= nil
				then account_card(entry.account, entry.key, parent .. "." .. entry.key, f, h)
				else balance_card(entry.balance, entry.key, f, h)
		end
		local function wrapping(props: { [string]: any }, children: { Node }): Node
			props.wrap, props.gap, props.align = true, "md", "stretch"
			return ui.node("row", props, children)
		end

		local rows: { Node } = {}
		local first = 1
		for r, size in M.row_sizes(#entries) do
			local key = "r" .. tostring(r)
			local id = VIEW_ID .. "." .. key
			local children: { Node } = {}
			if size == ROW_MAX then
				for p = 1, 2 do
					local pair = "p" .. tostring(p)
					local at = first + 2 * (p - 1)
					table.insert(
						children,
						wrapping({ key = pair, role = PAIR_ROLE }, { card(at, id .. "." .. pair), card(at + 1, id .. "." .. pair) })
					)
				end
			else
				for i = first, first + size - 1 do
					table.insert(children, card(i, id))
				end
			end
			table.insert(rows, wrapping({ key = key, role = ROW_ROLE, mark = tostring(size) }, children))
			first += size
		end
		return ui.node("col", { key = "view", gap = "md", role = CARDS_ROLE }, rows)
	end

	local function overview(payload: Payload, balances: { any }, f: F, h: history.History?): Node
		local accounts = list(payload.accounts)
		if #accounts > 0 or #balances > 0 then
			return grid(accounts, balances, f, h)
		end
		local issues = list(payload.config_issues)
		if #issues > 0 then
			return ui.node("empty", {
				key = "view",
				tone = "error",
				icon = "warn",
				title = T.empty.attention,
				text = format.issue_hint(issues[1]),
			}, { edit_settings() })
		end
		return ui.node("empty", { key = "view", icon = "gauge", title = T.empty.title, text = T.empty.body }, {
			edit_settings(),
		})
	end

	-- When a source is read next, from its last attempt and its interval:
	-- the countdown, "within a minute" once it is due (the host ticks every
	-- minute), "paused" after a Keychain denial or timeout, which wait for a
	-- manual refresh. Nil for a setting or a source never attempted.
	local function next_check(source: Source, f: F, intervals: types.Intervals?): (string?, number?)
		local attempted = if type(source.record.attempted_at) == "string"
			then util.parse_iso(source.record.attempted_at)
			else nil
		if source.job == nil or intervals == nil or attempted == nil then
			return nil, nil
		end
		local reason = source.record.reason
		if reason == "keychain-denied" or reason == "keychain-timeout" then
			return T.details.paused, nil
		end
		local interval = due.interval(intervals, source.job :: string)
		local left = attempted + interval - f.now
		return if left < 60 then T.details.soon else f.within(left), interval
	end

	-- A moment read, as a fact: "08:41 · 2 min ago".
	local function moment(iso: any, f: F): { Span }
		local at, since = f.reset(iso), f.since(iso)
		if at == nil or since == nil then
			return { ui.span(T.details.never, "muted") }
		end
		return { ui.span(at, "mono"), ui.span(" · " .. T.ago(since), "muted") }
	end

	-- The selected source's card: what it reads, when, how often, the facts
	-- of its kind, then its hint, in warning when it needs you. A setting
	-- carries Edit settings.
	local function detail(source: Source?, f: F, intervals: types.Intervals?): Node
		local props: { [string]: any } = { key = "detail", min = { w = "44ch" }, max = { w = "56ch" } }
		if source == nil then
			return ui.card(T.details.none, { note("pick", T.details.pick) }, props)
		end
		local record = source.record
		local facts: { { Spans } } = {}
		local function fact(name: string, value: Spans)
			local item: { Spans } = { name, value }
			table.insert(facts, item)
		end
		fact(T.details.fact.source, source.description)
		if not source.setting then
			fact(T.details.fact.read, moment(record.fetched_at, f))
			if record.attempted_at ~= nil and record.attempted_at ~= record.fetched_at then
				fact(T.details.fact.tried, moment(record.attempted_at, f))
			end
			local next, interval = next_check(source, f, intervals)
			if next == T.details.paused then
				fact(T.details.fact.checks, { ui.span(T.details.paused_until, "warning") })
			elseif next ~= nil and interval ~= nil then
				fact(T.details.fact.checks, T.details.every(f.approx(interval), next))
			end
		end
		local status = util.finite(record.http_status)
		if status ~= nil then
			fact(T.details.fact.http, { ui.span(tostring(status), "mono") })
		end
		if source.job == "windows" and type(source.account.plan) == "string" then
			fact(T.details.fact.plan, source.account.plan)
		elseif source.job == "costs" then
			local from, to = f.cycle(record.cycle_start), f.cycle(record.cycle_end)
			if from ~= nil and to ~= nil then
				fact(T.details.fact.cycle, T.details.cycle(from, to))
			end
			local spent, grant = util.finite(record.spent_usd), util.finite(record.grant_usd)
			if spent ~= nil and grant ~= nil then
				fact(T.details.fact.spent, { ui.span(f.money(spent), "mono"), ui.span(" " .. T.of(f.money(grant)), "muted") })
			end
			if type(record.data_as_of) == "string" then
				fact(T.details.fact.costs, moment(record.data_as_of, f))
			end
		end
		local children: { Node } = {
			with(ui.badge(source.state.label, VIEW_TONE[source.state.level]), { key = "status" }),
			with(ui.kv(facts), { key = "facts" }),
		}
		local hint = source.state.hint
		if source.extra ~= nil then
			hint = if hint ~= nil then hint .. " " .. source.extra else source.extra
		end
		if hint ~= nil then
			table.insert(children, note("hint", hint, if needs_attention(source.state) then "warning" else "muted"))
		end
		if source.setting then
			table.insert(children, ui.button(T.empty.edit, { key = "edit", size = "sm", icon = "gear", actions = { click = "settings" } }))
		end
		props.icon = source.icon
		props["end"] = VIEW_ID .. ".detail.status"
		return ui.card(source.item, children, props)
	end

	-- Every source as a row of a selectable table (what it is, its state,
	-- when it was read and is read next) beside the selected one's card.
	-- The table wraps under the card when the panel is too narrow for both.
	local function details(listed: { Source }, state: PanelState, f: F, intervals: types.Intervals?): Node
		local selected = pick(listed, state.selected)
		-- The node form keys a row's cells by column id; TableRow types the
		-- builder's positional cells.
		local rows: { { [string]: any } } = {}
		for _, source in listed do
			local since = f.since(source.record.fetched_at)
			local next = next_check(source, f, intervals)
			table.insert(rows, {
				id = source.id,
				cells = {
					item = { text = source.item, icon = source.icon } :: TextCell,
					state = { text = source.state.label, dot = VIEW_TONE[source.state.level] } :: TextCell,
					read = { ui.span(if since ~= nil then T.ago(since) else T.tile.none, "muted") },
					next = { ui.span(next or "", "muted") },
				},
			})
		end
		local cols: { Col } = {
			{ id = "item", head = T.details.item, grow = 1, priority = 9 },
			{ id = "state", head = T.details.state, priority = 8 },
			{ id = "read", head = T.details.read, align = "end", mono = true, priority = 6 },
			{ id = "next", head = T.details.next, align = "end", mono = true, priority = 3 },
		}
		return ui.node("row", { key = "view", gap = "lg", align = "start", wrap = true }, {
			ui.node("col", { key = "list", gap = "sm", grow = 1, basis = 0, min = { w = "44ch" } }, {
				note("subtitle", T.details.subtitle),
				ui.node("table", {
					key = "sources",
					cols = cols,
					rows = rows,
					selectable = true,
					selected = if selected ~= nil then selected.id else nil,
					empty = { ui.span(T.details.empty, "muted") },
				}),
			}),
			detail(selected, f, intervals),
		})
	end

	local function legend(tab: string): Node
		local spans: { Span } = {}
		local entries: { { string } } = if tab == "details" then DETAILS_LEGEND else LEGEND
		for _, entry in entries do
			table.insert(spans, ui.span(entry[1], "key"))
			if entry[2] ~= "" then
				table.insert(spans, ui.span(" " .. entry[2] .. "  ", "muted"))
			end
		end
		return ui.node("text", { key = "keys", spans = spans })
	end

	local function render(payload: Payload, state: PanelState, f: F, opts: RenderOpts): BlockView
		local balances = balances_of(payload, opts.openrouter)
		local listed = sources(payload, balances)
		local current: Node
		if payload.updated_at == nil and opts.refreshing then
			current = ui.node("shimmer", { key = "view", text = T.loading })
		elseif state.tab == "details" then
			current = details(listed, state, f, opts.intervals)
		else
			current = overview(payload, balances, f, opts.history)
		end
		local page: { Node } = { head(payload, f, opts.refreshing) }
		local strip = stats(payload, balances, f)
		if strip ~= nil then
			table.insert(page, strip)
		end
		table.insert(page, tabs(state, listed))
		table.insert(page, current)
		return {
			main = ui.col({ ui.node("col", { key = "page", gap = "lg", role = PAGE_ROLE }, page) }),
			dock = ui.col({ ui.node("col", { key = "page", role = PAGE_ROLE }, { legend(state.tab) }) }),
		}
	end

	return { render = render }
end

return M
