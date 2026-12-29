--!strict
-- The AI Limits panel (block `ai-limits.panel`). Overview shows limits,
-- balances and history together. Details lists the sources behind the
-- readings. The page and key legend share a centered column.
-- `new(ui)` takes `tern.ui`, so tests can render the view with a stub.

local due = require("./due")
local format = require("./format")
local freshness = require("./freshness")
local history = require("./history")
local pace = require("./pace")
local types = require("./types")
local util = require("./util")

type UI = typeof(tern.ui)
type F = format.F
type Level = format.Level
type Payload = { [string]: any }

-- What an account's two charts share, by UTC day counted from the Unix
-- epoch: its API spend and how much of its main window's limit went, with
-- that window's label. `first` is the day the window opened, for a window
-- short enough to link the charts.
type Days = {
	daily: format.DailySpend?,
	spend: { [number]: format.SpendDay },
	use: { [number]: number },
	window: string?,
	first: number?,
}

-- The windows of a model group an account's card folds, with the least left
-- in any of them and whether one is low or runs out before its reset.
type Fold = { model: string, gauges: { Node }, least: number?, warns: boolean }

export type PanelState = {
	tab: string,
	selected: string?,
	card: string?,
	preview: boolean?,
	show_reset_details: boolean?,
}

-- The active refresh and which accounts' limits it reads, plus layout and
-- history that are not part of the status payload.
export type RenderOpts = {
	refreshing: boolean,
	refreshing_limits: { [string]: boolean }?,
	pane_cols: number?,
	columns: number?, -- the most cards side by side, from the settings
	openrouter: boolean?,
	history: history.History?,
	intervals: types.Intervals?,
}

export type View = {
	render: (payload: Payload, state: PanelState, f: F, opts: RenderOpts) -> BlockView,
}

local T = format.text
local TAB_LABELS: { [string]: string } = T.tabs
local VIEW_TONE = format.VIEW_TONE

-- The span token of a value at a level: only what needs attention is colored.
local VALUE_TOKEN: { [string]: string } = { bad = "error", warn = "warning", muted = "muted" }

-- Key legends: a key, then what it does ("" when the next key shares it).
local OVERVIEW_LEGEND: { { string } } =
	{ { "tab", "views" }, { "p", "reset details" }, { "r", "refresh" }, { "esc", "close" } }
local CARD_LEGEND: { { string } } = {
	{ "tab", "views" },
	{ "left", "" }, { "right", "" }, { "up", "" }, { "down", "select" },
	{ "enter", "preview" }, { "p", "reset details" }, { "r", "refresh" }, { "esc", "close" },
}
local PREVIEW_LEGEND: { { string } } = {
	{ "left", "" }, { "right", "" }, { "up", "" }, { "down", "switch card" }, { "r", "refresh" },
}
local DETAILS_LEGEND: { { string } } =
	{ { "tab", "views" }, { "up", "" }, { "down", "select" }, { "r", "refresh" }, { "esc", "close" } }

-- Roles panel.css styles: the centered page, the stats strip, the card grid,
-- the Details split, and the timing facts, charts and balance readout. The
-- page's role ends in the column setting, which sets the panel's width; the
-- grid's in the columns that fit, after "-tall" with more than a row of cards.
local PAGE_ROLE = "ai-limits.page"
local STATS_ROLE = "ai-limits.stats"
local CARDS_ROLE = "ai-limits.cards"
local DEFAULT_COLUMNS = 2
local MIN_CARD_COLS = 44
local PREVIEW_ROLE = "ai-limits.preview"
local DETAILS_ROLE = "ai-limits.details"
local GAUGE_ROLE = "ai-limits.gauge"
local RESET_ROLE = "ai-limits.reset"
local RESET_CAPTION_ROLE = "ai-limits.reset-caption"
local DUE_ROLE = "ai-limits.due"
local DAILY_ROLE = "ai-limits.daily"
local FIGURE_ROLE = "ai-limits.figure"

-- Classes of the columns over an account's charts, one per UTC day.
-- panel.css draws the line under the pointer and marks the same day, by its
-- `data-day`, on every chart of the card. A JOINED_CLASS plot has a second
-- section under its lines, with the day's spend at the foot of its column.
local PLOT_CLASS = "ai-limits-plot"
local DAYS_CLASS = "ai-limits-days"
local DAY_CLASS = "ai-limits-day"
local POINT_CLASS = "ai-limits-point"
local JOINED_CLASS = "ai-limits-joined"
local SPENT_CLASS = "ai-limits-spent"
local DAY_SECONDS = 86400
-- panel.css links as many days as a week can touch.
local LINKED_SECONDS = 7 * DAY_SECONDS
local VIEW_ID = "main.page.view"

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

type Card = { key: string, record: any, balance: boolean? }

-- Reading order and node keys are shared by rendering and keyboard navigation.
local function cards_of(accounts: { any }, balances: { any }): { Card }
	local cards: { Card } = {}
	local used: { [string]: boolean } = {}
	for i, account in accounts do
		local id = if type(account.id) == "string" then account.id else "account-" .. tostring(i)
		table.insert(cards, { key = node_key(used, id), record = account })
	end
	for i, balance in balances do
		local id = if type(balance.id) == "string" then balance.id else "balance-" .. tostring(i)
		table.insert(cards, { key = node_key(used, id), record = balance, balance = true })
	end
	return cards
end

local function card_index(cards: { Card }, wanted: string?): number
	for i, card in cards do
		if card.key == wanted then
			return i
		end
	end
	return 1
end

-- One row of the Details tab: a source of numbers or a setting that needs
-- fixing. `record` holds its state and read times, `job` the refresh kind
-- whose interval it follows (nil for a setting).
type Source = {
	id: string,
	item: string,
	icon: string,
	description: string,
	state: format.StateText,
	record: { [string]: any },
	job: string?,
	account: any,
	setting: boolean,
	stale: boolean?,
}

-- Every source in payload order: each account's limits, then its API spend
-- (an invalid account has its settings error alone, a vendor without a spend
-- report its limits alone), the balances, then the settings that need
-- fixing. Row ids are unique.
local function sources(payload: Payload, balances: { any }, now: number?): { Source }
	local out: { Source } = {}
	local used: { [string]: boolean } = {}
	for i, account in list(payload.accounts) do
		local id = if type(account.id) == "string" then account.id else "account-" .. tostring(i)
		local who = format.account_name(account, true)
		local valid = type(account.credits) == "table"
		local icon = if valid then format.vendor_icon(account.vendor) else "warn"
		local limits = if type(account.limits) == "table" then account.limits else {}
		local stale = now ~= nil and freshness.stale_claude(account.vendor, limits.fetched_at, now)
		table.insert(out, {
			id = unique(used, id .. ":limits"),
			item = T.details.limits_item(who),
			icon = icon,
			description = format.source_description(account, "limits"),
			state = format.limit_state_text(limits, account.vendor, stale),
			record = limits,
			stale = stale,
			job = if valid then "windows" else nil,
			account = account,
			setting = not valid,
		})
		if valid and account.credits.provider ~= nil then
			local credits = account.credits
			local bad_settings = credits.reason == "invalid-config" or credits.reason == "key-conflict"
			table.insert(out, {
				id = unique(used, id .. ":credits"),
				item = T.details.spend_item(who),
				icon = icon,
				description = format.source_description(account, "credits"),
				state = format.state_text(credits, "credits", account.vendor),
				record = credits,
				job = "costs",
				account = account,
				setting = bad_settings,
			})
		end
	end
	for _, balance in balances do
		table.insert(out, {
			id = unique(used, if type(balance.id) == "string" then balance.id else "openrouter"),
			item = T.details.balance_item,
			icon = format.vendor_icon("openrouter"),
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

M.TABS = table.freeze({ "overview", "details" })

-- The node id of the tab strip, for the block's `select` events.
M.TABS_ID = "main.page.tabs"
-- The node id of the Details table, for its `select` events.
M.SOURCES_ID = VIEW_ID .. ".list.sources"

function M.card_node_id(key: string): string
	return VIEW_ID .. "." .. key
end

-- The renderer and keyboard navigation select the same layout: as many of
-- the wanted `columns` as the pane has room for.
local function card_columns(pane_cols: number?, columns: number?): number
	return math.clamp((pane_cols or 0) // MIN_CARD_COLS, 1, columns or DEFAULT_COLUMNS)
end

-- Whether the cards need the taller popup: more than one row of them, or
-- more than two in the single column of a narrow pane.
local function is_tall(cards: { Card }, opts: RenderOpts): boolean
	return #cards > math.max(2, card_columns(opts.pane_cols, opts.columns))
end

-- No direction resolves the current card. A preview has no grid width, so
-- all arrows move in reading order there.
function M.card_target(
	payload: Payload,
	openrouter: boolean?,
	wanted: string?,
	direction: string?,
	pane_cols: number?,
	max_columns: number?
): string?
	local cards = cards_of(list(payload.accounts), balances_of(payload, openrouter))
	if #cards == 0 then
		return nil
	end
	local index = card_index(cards, wanted)
	local columns = card_columns(pane_cols, max_columns)
	local column = (index - 1) % columns
	local target = index
	if direction == "up" then
		target -= columns
	elseif direction == "down" then
		target += columns
	elseif direction == "left" and (pane_cols == nil or column > 0) then
		target -= 1
	elseif direction == "right" and (pane_cols == nil or column < columns - 1) then
		target += 1
	end
	return (cards[target] or cards[index]).key
end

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

function M.new(ui: UI): View
	local function note(key: string, text: string, token: string?): Node
		return ui.node("text", { key = key, spans = { ui.span(text, token or "muted") } })
	end

	local function activity(key: string, text: string): Node
		return ui.node("spinner", { key = key, style = "dots", label = { ui.span(text, "muted") } })
	end

	-- A value in mono, colored by its level ("12% left").
	local function value_spans(text: string, level: Level): { Span }
		local token = VALUE_TOKEN[level]
		return { ui.span(text, if token ~= nil then "mono " .. token else "mono") }
	end

	-- A label and value on one line, then a meter and timing facts when known.
	-- The value keeps its width; the label gives way on a narrow card.
	local function gauge(
		key: string,
		label: Node,
		value: number?,
		spans: { Span },
		level: Level,
		footer: Node?,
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
		if footer ~= nil then
			table.insert(children, footer)
		end
		return ui.node("col", { key = key, role = GAUGE_ROLE, gap = "xs" }, children)
	end

	-- The tick on a bar of what is left where even use would have it by now:
	-- at the share of the window still to come.
	local function pace_mark(elapsed: number?): { [string]: any }?
		if elapsed == nil then
			return nil
		end
		local left = 1 - elapsed
		return { at = left, title = T.pace.mark(math.round(left * 100)) }
	end

	local function reset_fact(key: string, caption: string, value: string, alignment: string): Node
		local description = caption .. ": " .. value
		return ui.node("col", { key = key, gap = "none", align = alignment, basis = "content" }, {
			with(note("caption", caption), { role = RESET_CAPTION_ROLE }),
			ui.node("text", {
				key = "value",
				spans = { ui.span(value, "strong") },
				title = description,
				aria = description,
				wrap = "none",
			}),
		})
	end

	-- Keep the reset time even for a last reading. Only current windows get
	-- a countdown or a forecast that runs out before reset.
	local function window_reset(reset: number?, current: boolean, p: pace.Pace?, f: F): Node?
		if reset == nil then
			return nil
		end
		local facts: { Node } = { reset_fact("reset-at", T.reset.at, f.reset_date(reset), "start") }
		if current then
			table.insert(facts, reset_fact("countdown", T.reset.countdown, f.within(reset - f.now), "end"))
		end
		local children: { Node } = {
			ui.node("row", { key = "facts", wrap = true, gap = "xs", justify = "between", align = "start" }, facts),
		}
		if p ~= nil and p.runs_out ~= nil then
			table.insert(children, ui.node("row", { key = "warning" }, {
				with(ui.badge(T.pace.runs_out(f.approx(p.runs_out - f.now)), "warning"), { key = "runout" }),
			}))
		end
		return ui.node("col", { key = "reset", role = RESET_ROLE, gap = "xs" }, children)
	end

	-- The x labels of a trend: the day (or, for a span under two days, the
	-- hour) at each point where it changes, blank elsewhere. Past a week, the
	-- date of each Monday.
	local function axis(s: history.Series, f: F): { string }
		local by_day = s.duration >= 2 * DAY_SECONDS
		local by_week = s.duration > LINKED_SECONDS
		local labels: { string } = {}
		local previous: string? = nil
		for i = 0, history.SLOTS do
			local t = s.start + i * s.step
			local tick = if by_day then f.weekday(t) else f.hour(t)
			local label = if previous == nil or tick == previous then "" elseif not by_week then tick elseif tick == "Mon" then f.date(t) else ""
			table.insert(labels, label)
			previous = tick
		end
		return labels
	end

	-- A moment on a trend, with its date where a weekday comes more than once.
	local function trend_stamp(s: history.Series, t: number, f: F): string
		return if s.duration > LINKED_SECONDS then f.reset_date(t) else f.stamp(t)
	end

	-- What a UTC day went on, for the tooltips of both charts: the API spend
	-- and how much of the main window's limit, each when the account has it.
	local function day_title(day: number, days: Days): string
		local facts: { string } = {}
		local spent = days.spend[day]
		if spent ~= nil then
			table.insert(facts, spent.text)
		end
		if days.window ~= nil then
			table.insert(facts, T.trend.used(days.window, days.use[day]))
		end
		return format.day_title(day, facts)
	end

	-- A chart under a row of day columns, which take the pointer from it.
	-- panel.css finds room for the days of spend by their role.
	local function plot(key: string, kind: string, chart: Node, columns: { Node }, role: string?): Node
		return ui.node("el", { key = key, class = PLOT_CLASS .. " " .. kind, role = role }, {
			with(chart, { key = "chart" }),
			ui.node("el", { key = "days", class = DAYS_CLASS }, columns),
		})
	end

	-- A refund warns; a day the cycle's total leaves out steps back.
	local function spend_tone(day: format.SpendDay): string?
		return if day.amount < 0 then "warning" elseif day.earlier then "muted" else nil
	end

	-- The spend section of a day's column: a bar as high as the day's share of
	-- `most`, the window's largest charge or refund.
	local function spent_bar(day: format.SpendDay, most: number): Node
		return ui.node("el", { key = "spent", class = SPENT_CLASS }, {
			ui.node("el", { tone = spend_tone(day), min = { h = if most > 0 then math.abs(day.amount) / most else 0 } }),
		})
	end

	-- Whether the usage chart has the days of spend under its lines.
	local function has_spend_section(days: Days): boolean
		return days.window ~= nil and days.daily ~= nil
	end

	-- A UTC day's column, numbered from the day the window opened.
	local function day_column(day: number, days: Days, props: { [string]: any }, children: { Node }?): Node
		props.class = DAY_CLASS
		if days.first ~= nil and day >= days.first then
			props.attrs = { ["data-day"] = day - days.first }
		end
		return ui.node("el", props, children)
	end

	-- How the account's main window went since it opened: what was left at
	-- each point beside even pace, from 100% at the start to 0 at the reset.
	-- The x axis spans the whole window, so the line ends at now and the rest
	-- of the window lies ahead of it. Nil without a reading of that window.
	-- Tern's own tooltip of two lines leaves out when a point is, so points
	-- have columns of their own, grouped by UTC day. API spend shares those
	-- columns, and so the time axis, in a section under the lines.
	local function trend(account: any, windows: { any }, f: F, h: history.History?, days: Days): Node?
		if h == nil or type(account.id) ~= "string" then
			return nil
		end
		local window = history.primary(windows)
		if window == nil or util.has_elapsed(window.reset_at, f.now) then
			return nil
		end
		local s = history.series(h, account.id, window, f.now)
		if s == nil then
			return nil
		end
		local left: { { [string]: any } } = {}
		local even: { { [string]: any } } = {}
		local columns: { Node } = {}
		local points: { Node } = {}
		local width = 0
		local today = f.now // DAY_SECONDS
		local joined = has_spend_section(days)
		local most = 0
		for day, spent in days.spend do
			if day >= s.start // DAY_SECONDS then
				most = math.max(most, math.abs(spent.amount))
			end
		end
		for i = 0, history.SLOTS do
			local t = s.start + i * s.step
			local paced = 100 * (1 - i / history.SLOTS)
			local value = s.values[i + 1]
			local stamp = trend_stamp(s, t, f)
			local title = if value ~= nil
				then T.trend.point(stamp, math.round(value), math.round(paced))
				else T.trend.ahead(stamp, math.round(paced))
			local day = t // DAY_SECONDS
			if days.window ~= nil and day <= today then
				title ..= "\n\n" .. day_title(day, days)
			end
			table.insert(left, { value = value })
			table.insert(even, { value = paced })
			-- The first and last points sit on the plot's edges.
			local grow = if i == 0 or i == history.SLOTS then 0.5 else 1
			table.insert(points, ui.node("el", { class = POINT_CLASS, title = title, grow = grow }))
			width += grow
			if i == history.SLOTS or (t + s.step) // DAY_SECONDS ~= day then
				local spent = days.spend[day]
				if joined and spent ~= nil then
					table.insert(points, spent_bar(spent, most))
				end
				table.insert(columns, day_column(day, days, { grow = width }, points))
				points, width = {}, 0
			end
		end
		local name = format.window_label(window)
		local series: { { [string]: any } } = {
			{ label = T.trend.left, token = VIEW_TONE[format.level(window.remaining_pct)], values = left },
			{ label = T.trend.even, token = "muted", values = even },
		}
		if joined then
			-- Only its legend chip: the columns draw the bars.
			table.insert(series, { label = T.spend.row, token = "info", values = { { title = "" } } })
		end
		local chart = ui.node("chart", {
			key = "chart",
			kind = "line",
			size = "md",
			min = 0,
			max = 100,
			unit = "%",
			labels = axis(s, f),
			series = series,
			aria = T.trend.aria(name),
		})
		return ui.node("col", { key = "trend", gap = "xs" }, {
			note("since", T.trend.since(name, trend_stamp(s, s.start, f))),
			if joined
				then plot("plot", "ai-limits-trend " .. JOINED_CLASS, chart, columns, DAILY_ROLE)
				else plot("plot", "ai-limits-trend", chart, columns),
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
				kind = "area",
				size = "md",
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
		local meta = "   " .. table.concat(facts, " · ")
		return ui.node("row", { key = "head", justify = "between", align = "center", wrap = true, gap = "sm" }, {
			ui.node("text", { key = "title", spans = { ui.span(T.title, "title"), ui.span(meta, "muted") } }),
			ui.button(if refreshing then T.refreshing else T.refresh, {
				key = "refresh",
				icon = "repeat",
				keys = { "r" },
				busy = refreshing,
				actions = { click = "refresh" },
			}),
		})
	end

	-- The cached summary is rebuilt on a tick, but its source may age out
	-- before then. Do not present that candidate as current.
	local function summary_window_is_current(accounts: { any }, window: any, now: number): boolean
		if type(window) ~= "table" or util.has_elapsed(window.reset_at, now) then
			return false
		end
		if window.vendor == "claude" then
			for _, account in accounts do
				if account.id == window.account_id then
					return not freshness.stale_claude(account.vendor, account.limits.fetched_at, now)
				end
			end
		end
		return true
	end

	-- At most three tiles, each only when the payload has something for it.
	-- API spend has none: accounts can share an organization, so their
	-- amounts do not add up.
	local function stats(payload: Payload, balances: { any }, f: F): Node?
		local summary = if type(payload.summary) == "table" then payload.summary else {}
		local items: { { [string]: any } } = {}

		local accounts = list(payload.accounts)
		if #accounts > 0 then
			local tightest = summary.tightest
			local pct = if summary_window_is_current(accounts, tightest, f.now)
				then util.finite(tightest.remaining_pct)
				else nil
			if pct ~= nil then
				table.insert(items, {
					label = T.tile.tightest,
					value = { ui.span(tostring(math.round(pct)) .. "%"), ui.span(" " .. T.left, "muted") },
					title = format.account_name(tightest, true) .. " · " .. format.window_label(tightest),
					tone = VIEW_TONE[format.level(pct)],
				})
			else
				table.insert(items, { label = T.tile.tightest, value = T.tile.none, tone = VIEW_TONE.muted })
			end

			local reset = summary.next_reset
			local countdown = if summary_window_is_current(accounts, reset, f.now) then f.countdown(reset.reset_at) else nil
			if countdown ~= nil then
				table.insert(items, {
					label = T.tile.next_reset,
					value = countdown,
					title = (f.reset(reset.reset_at) or T.tile.none)
						.. " · "
						.. format.vendor_name(reset.vendor, true)
						.. " · "
						.. format.window_label(reset),
				})
			else
				table.insert(items, { label = T.tile.next_reset, value = T.tile.none, tone = VIEW_TONE.muted })
			end
		end

		local balance = balances[1]
		if balance ~= nil then
			local amount = util.finite(balance.balance_usd)
			if balance.state == "ok" and amount ~= nil then
				table.insert(items, { label = format.vendor_name("openrouter"), value = f.money(amount), title = T.balance.account })
			else
				local state = format.state_text(balance, "balance", balance.vendor)
				table.insert(items, {
					label = format.vendor_name("openrouter"),
					value = T.tile.none,
					tone = VIEW_TONE.muted,
					title = if state.hint ~= nil then state.label .. "\n" .. state.hint else state.label,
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
		local items: { { id: string, label: Spans } } = {}
		for _, id in M.TABS do
			local name = TAB_LABELS[id]
			local label: Spans = if id == "details" and count > 0
				then { ui.span(name .. " "), ui.span(tostring(count), "warning") }
				else name
			table.insert(items, { id = id, label = label })
		end
		return ui.node("tabs", { key = "tabs", active = state.tab, items = items })
	end

	-- The days of a current API spend reading. A last reading keeps its amount
	-- alone, as a balance does.
	local function current_days(credits: any, reading: format.Spend?): format.DailySpend?
		return if reading ~= nil and reading.current then format.daily_spend(credits) else nil
	end

	-- Limit use needs a main window of at least two days, the link between the
	-- charts one that panel.css has days for.
	local function account_days(account: any, windows: { any }, f: F, h: history.History?): Days
		local credits = account.credits
		local daily = if type(credits) == "table" then current_days(credits, f.spend(credits)) else nil
		local days: Days = { daily = daily, spend = {}, use = {} }
		if daily ~= nil then
			for _, day in daily.days do
				days.spend[day.day] = day
			end
		end
		local window = history.primary(windows)
		local duration = if window ~= nil then pace.duration(window) else nil
		if h == nil or type(account.id) ~= "string" or duration == nil or duration < 2 * DAY_SECONDS then
			return days
		end
		days.use = history.daily_use(h, account.id)
		days.window = format.window_label(window)
		local reset = if type(window.reset_at) == "string" then util.parse_iso(window.reset_at) else nil
		if reset ~= nil and duration <= LINKED_SECONDS then
			days.first = (reset - duration) // DAY_SECONDS
		end
		return days
	end

	-- The bar height is the size of the charge or refund; Tern draws negative
	-- values as stubs. The title keeps the sign. A bar can be a pixel high, so
	-- its day's column over the whole chart takes the pointer.
	local function spend_chart(daily: format.DailySpend, days: Days, size: string): Node
		local bars: { { [string]: any } } = table.create(#daily.days)
		local columns: { Node } = table.create(#daily.days)
		for index, day in daily.days do
			bars[index] = { value = math.abs(day.amount), tone = spend_tone(day) }
			columns[index] = day_column(day.day, days, { title = day_title(day.day, days), grow = 1 })
		end
		return plot("daily", "ai-limits-spend", ui.node("chart", {
			kind = "bars",
			token = "info",
			size = size,
			series = bars,
			aria = T.spend.daily_aria,
		}), columns, DAILY_ROLE)
	end

	-- An account's API block, kept apart from its subscription limits and
	-- credits: the spend its provider reports for the organization in the
	-- current reporting cycle, an amount with no meter or forecast (a reading
	-- kept from a failed refresh or an ended cycle says so), or the source's
	-- state. A current amount has its last 31 days under it, in bars of
	-- `chart_size`, unless that is nil. The provider's balance link stays even
	-- without spend set up.
	local function api_section(account: any, f: F, days: Days, chart_size: string?): Node?
		local children: { Node } = {}
		local credits = account.credits
		if credits.state ~= "not-configured" then
			local state = format.state_text(credits, "credits", account.vendor)
			local reading = f.spend(credits)
			local daily = if chart_size ~= nil then days.daily else nil
			local spans: { Span }
			local footer: Node? = nil
			if reading ~= nil then
				local level: Level = if reading.current then "good" else "muted"
				spans = value_spans(reading.amount, level)
				local period = if reading.period ~= nil then with(note("period", reading.period), { role = DUE_ROLE }) else nil
				if daily ~= nil then
					local range = with(note("days", daily.period), { role = DUE_ROLE })
					footer = if period ~= nil
						then ui.node("row", { key = "captions", wrap = true, gap = "xs", justify = "between" }, { period, range })
						else range
				else
					footer = period
				end
			else
				spans = { ui.span(state.label, VALUE_TOKEN[state.level]) }
			end
			table.insert(children, gauge("spend", label(T.spend.row, T.spend.tip), nil, spans, "muted", footer))
			if daily ~= nil and chart_size ~= nil then
				table.insert(children, spend_chart(daily, days, chart_size))
			end
			if reading ~= nil and credits.state ~= "ok" then
				table.insert(children, note("spend-status", state.label, VALUE_TOKEN[state.level]))
			end
			if state.hint ~= nil then
				table.insert(children, note("spend-hint", state.hint))
			end
		end
		local link = format.api_balance(account.vendor)
		if link ~= nil then
			table.insert(children, ui.node("text", {
				key = "balance-link",
				spans = { ui.link(T.spend.balance, link.url) },
				title = T.spend.opens(link.site),
			}))
		end
		return if #children > 0 then ui.node("col", { key = "api", gap = "xs" }, children) else nil
	end

	local function account_header(account: any, key: string): CardProps
		return {
			key = key,
			icon = if account.credits == nil then "warn" else format.vendor_icon(account.vendor),
		}
	end

	local function balance_header(balance: any, key: string): CardProps
		return { key = key, icon = format.vendor_icon(balance.vendor), meta = T.payg }
	end

	-- A folded model group: its name and the least left in its windows, which
	-- the fold holds. The preview has room for them, so it opens there.
	local function model_fold(fold: Fold, index: number, open: boolean): Node
		local head: { Span } = { ui.span(fold.model) }
		local least = fold.least
		if least ~= nil then
			local token = if format.level(least) == "bad" then "error" elseif fold.warns then "warning" else "muted"
			table.insert(head, ui.span(" · ", "muted"))
			table.insert(head, ui.span(T.pct_left(least), token))
		end
		return with(ui.section(head, fold.gauges), {
			key = "models-" .. tostring(index), collapsible = true, collapsed = not open,
		})
	end

	-- Usage windows and their reset forecasts, the trend and the Codex
	-- credits, then the API block. Failed reads get a badge in the header
	-- and a hint below it.
	local function account_card(
		account: any,
		key: string,
		f: F,
		h: history.History?,
		show_reset_details: boolean,
		reading: boolean,
		preview: boolean
	): Node
		local limits = if type(account.limits) == "table" then account.limits else {}
		local windows = list(limits.windows)
		local body: { Node } = {}
		local claude = account.vendor == "claude"
		local stale = freshness.stale_claude(account.vendor, limits.fetched_at, f.now)
		local current_limits = freshness.current(limits.state, stale)
		local stale_reading = stale and freshness.current(limits.state, false)

		local status: Node? = nil
		if not current_limits and not stale_reading and (limits.state ~= nil or not reading) then
			local state = format.state_text(limits, "limits", account.vendor)
			status = with(ui.badge(state.label, VIEW_TONE[state.level]), { key = "status" })
			if state.hint ~= nil then
				table.insert(body, note("status-hint", state.hint))
			end
		end

		if limits.state == "no-session"
			and not freshness.needs_claude_reading(limits.state, util.parse_iso(limits.fetched_at), windows, f.now) then
			table.insert(body, gauge("session", label(T.window.session), nil, { ui.span(T.no_session, "muted") }, "muted"))
		end
		-- Antigravity meters two groups of models. Its card shows the first,
		-- Gemini, and folds the rest unless the settings show them all. The
		-- month is no group but the allowance for other agents: it always shows.
		local folds: { Fold } = {}
		local shown_model = if account.vendor == "antigravity" and account.fold_models ~= false and windows[1] ~= nil
			then windows[1].model
			else nil
		local forecasts: { { Spans } }? = nil
		local all_elapsed = #windows > 0
		local any_elapsed = false
		for i, window in windows do
			local reset = util.parse_iso(window.reset_at)
			local elapsed = reset ~= nil and reset <= f.now
			all_elapsed = all_elapsed and elapsed
			any_elapsed = any_elapsed or elapsed
			local current = current_limits and not elapsed
			if claude and not current then
				continue
			end
			local pct = util.finite(window.remaining_pct)
			local level: Level = if current then format.level(pct) else "muted"
			local text = if pct ~= nil then T.pct_left(pct) else T.no_session
			local name = format.window_label(window)
			local p = if current then pace.window(window, f.now) else nil
			local into, short = body, name
			if shown_model ~= nil and window.kind ~= "window" and type(window.model) == "string" and window.model ~= shown_model then
				local fold = folds[#folds]
				if fold == nil or fold.model ~= window.model then
					fold = { model = window.model, gauges = {}, warns = false }
					table.insert(folds, fold)
				end
				into, short = fold.gauges, format.window_label({ kind = window.kind, seconds = window.seconds })
				if current and pct ~= nil then
					fold.least = math.min(pct, fold.least or pct)
					fold.warns = fold.warns or level == "warn" or level == "bad" or (p ~= nil and p.runs_out ~= nil)
				end
			end
			table.insert(
				into,
				gauge(
					"w" .. tostring(i),
					label(short, name),
					if current and pct ~= nil then pct / 100 else nil,
					value_spans(if current then text else T.last_reading(text), level),
					level,
					window_reset(reset, current, p, f),
					pace_mark(if p ~= nil then p.elapsed else nil)
				)
			)
			local read = if current then f.since(window.read_at) else nil
			if read ~= nil then
				table.insert(into, note("allowance-read", T.limits.allowance_read(read)))
			end
			if p ~= nil and p.at_reset ~= nil then
				local items: { { Spans } } = forecasts or {}
				items[#items + 1] = { name, T.pace.at_reset(math.round((1 - p.at_reset) * 100)) }
				forecasts = items
			end
		end
		for i, fold in folds do
			table.insert(body, model_fold(fold, i, preview))
		end
		if reading and (not current_limits or any_elapsed or #windows == 0) then
			table.insert(body, activity("reading", T.limits.reading))
		elseif stale_reading or (current_limits and all_elapsed) then
			table.insert(body, note("awaiting", T.limits.awaiting_reading))
		elseif limits.state == "ok" and #windows == 0 then
			table.insert(body, note("no-windows", T.limits.no_windows))
		end
		if forecasts ~= nil then
			table.insert(body, with(ui.section(T.reset.details, {
				with(ui.kv(forecasts), { key = "forecast" }),
			}), { key = "reset-details", collapsible = true, collapsed = not show_reset_details }))
		end
		local days = account_days(account, windows, f, h)
		local chart = if current_limits and not all_elapsed then trend(account, windows, f, h, days) else nil
		if chart ~= nil then
			table.insert(body, chart)
		end

		local codex = limits.codex_credits
		if type(codex) == "table" then
			local value = if codex.unlimited == true
				then T.unlimited
				elseif util.finite(codex.balance) == nil then T.tile.none
				else f.number(codex.balance)
			local text = T.codex_credits(value)
			table.insert(body, note("codex-credits", if current_limits then text else T.last_reading(text)))
		end
		local banked = util.finite(limits.banked_resets)
		if account.vendor == "codex" and banked ~= nil then
			local text = T.banked(banked)
			table.insert(body, if current_limits then note("banked", text, "success") else note("banked", T.last_reading(text)))
		end

		-- In the grid a day's spend shows once: under the usage lines, else in
		-- the last 31 days ("sm", two lines high). The preview has both.
		local spend_size = if preview then "md" elseif chart ~= nil and has_spend_section(days) then nil else "sm"
		local api = if type(account.credits) == "table" then api_section(account, f, days, spend_size) else nil
		if api ~= nil then
			table.insert(body, api)
		end

		local props = account_header(account, key)
		if type(account.plan) == "string" then
			local badge = with(ui.badge(account.plan, "muted"), { key = "plan" })
			table.insert(body, if status ~= nil then with(ui.row({ badge, status }), { key = "badges" }) else badge)
			props["end"] = M.card_node_id(key) .. (if status ~= nil then ".badges" else ".plan")
		elseif status ~= nil then
			table.insert(body, status)
			props["end"] = M.card_node_id(key) .. ".status"
		end
		return ui.card(format.account_name(account), body, props)
	end

	-- The OpenRouter balance, spend rate and trend, or its state and hint.
	local function balance_card(balance: any, key: string, f: F, h: history.History?): Node
		local state = format.state_text(balance, "balance", balance.vendor)
		local amount = util.finite(balance.balance_usd)
		local body: { Node }
		if amount ~= nil then
			local current = balance.state == "ok"
			local text = f.money(amount)
			body = {
				ui.node("col", { key = "balance", gap = "none" }, {
					ui.node("text", {
						key = "amount", role = FIGURE_ROLE, wrap = "none",
						spans = { if current then ui.span(text) else ui.span(T.last_reading(text), "muted") },
					}),
					note("sub", T.balance.account),
				}),
			}
			if current then
				local spend = balance_spend(balance, amount, f, h)
				if spend ~= nil then
					table.insert(body, spend)
				end
				local chart = balance_trend(balance, f, h)
				if chart ~= nil then
					table.insert(body, chart)
				end
			else
				table.insert(body, note("balance-status", state.label, VALUE_TOKEN[state.level]))
			end
		else
			body = { gauge("balance", label(T.balance.row), nil, { ui.span(state.label, VALUE_TOKEN[state.level]) }, "muted") }
		end
		if state.hint ~= nil then
			table.insert(body, note("hint", state.hint))
		end
		return ui.card(format.vendor_name(balance.vendor), body, balance_header(balance, key))
	end

	-- The preview keeps the height the Overview has when any card has bars.
	local function has_days(cards: { Card }, f: F): boolean
		for _, card in cards do
			local credits = card.record.credits
			if not card.balance and type(credits) == "table" and f.has_daily_spend(credits) then
				return true
			end
		end
		return false
	end

	local function edit_settings(): Node
		return ui.button(T.empty.edit, { key = "edit", icon = "gear", actions = { click = "settings" } })
	end

	local function render_card(card: Card, f: F, opts: RenderOpts, show_reset_details: boolean, preview: boolean): Node
		if card.balance then
			return balance_card(card.record, card.key, f, opts.history)
		end
		local reading = opts.refreshing_limits ~= nil and opts.refreshing_limits[card.record.id] == true
		return account_card(card.record, card.key, f, opts.history, show_reset_details, reading, preview)
	end

	local function grid(cards: { Card }, selected: number, f: F, opts: RenderOpts, show_reset_details: boolean): Node
		local nodes: { Node } = {}
		for i, card in cards do
			local node = render_card(card, f, opts, show_reset_details, false)
			nodes[i] = if i == selected then with(node, { selected = true }) else node
		end
		local role = if is_tall(cards, opts) then CARDS_ROLE .. "-tall" else CARDS_ROLE
		local columns = math.min(#cards, card_columns(opts.pane_cols, opts.columns))
		if columns > 1 then
			role ..= "-" .. tostring(columns)
		end
		return ui.node("col", { key = "view", role = role }, nodes)
	end

	local function empty_overview(payload: Payload): Node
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
		return if due.attempt_is_due(attempted, f.now, interval) or left < 60 then T.details.soon else f.within(left), interval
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
		local props: { [string]: any } = { key = "detail" }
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
		local freshness: string? = nil
		if record.fetched_at ~= nil and record.state ~= "ok" and record.state ~= "no-session" and record.state ~= "not-configured" then
			freshness = T.details.carried
		end
		if source.job == "windows" then
			if type(source.account.plan) == "string" then
				fact(T.details.fact.plan, source.account.plan)
			end
			if freshness == nil and not source.stale then
				local elapsed, live = false, false
				for _, window in list(record.windows) do
					if util.has_elapsed(window.reset_at, f.now) then
						elapsed = true
					else
						live = true
					end
				end
				if elapsed then
					freshness = if live then T.limits.some_elapsed else T.limits.awaiting_reading
				end
			end
		elseif source.job == "costs" then
			local from, to = f.cycle(record.cycle_start), f.cycle(record.cycle_end)
			local ended = util.has_elapsed(record.cycle_end, f.now)
			if from ~= nil and to ~= nil then
				fact(T.details.fact.cycle, T.details.cycle(from, to))
			end
			if ended and to ~= nil then
				freshness = T.spend.cycle_ended(to)
			end
			local reading = f.spend(record)
			if reading ~= nil then
				fact(T.details.fact.spent, { ui.span(reading.amount, "mono") })
			end
			if type(record.data_as_of) == "string" then
				fact(T.details.fact.costs, moment(record.data_as_of, f))
			end
			local link = format.api_balance(source.account.vendor)
			if link ~= nil then
				fact(T.details.fact.balance, { ui.link(T.spend.balance, link.url), ui.span(" · " .. link.site, "muted") })
			end
		end
		local children: { Node } = {
			with(ui.badge(source.state.label, VIEW_TONE[source.state.level]), { key = "status" }),
			with(ui.kv(facts), { key = "facts" }),
		}
		if freshness ~= nil then
			table.insert(children, note("freshness", freshness))
		end
		local hint = source.state.hint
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
		return ui.node("row", { key = "view", role = DETAILS_ROLE, gap = "md", align = "start", wrap = true }, {
			ui.node("col", { key = "list", gap = "sm" }, {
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

	local function legend(entries: { { string } }): Node
		local spans: { Span } = {}
		for _, entry in entries do
			table.insert(spans, ui.span(entry[1], "key"))
			if entry[2] ~= "" then
				table.insert(spans, ui.span(" " .. entry[2] .. "  ", "muted"))
			end
		end
		return ui.node("text", { key = "keys", spans = spans })
	end

	local function layout(page: { Node }, dock: Node, columns: number?): BlockView
		local role = PAGE_ROLE .. "-" .. tostring(columns or DEFAULT_COLUMNS)
		return {
			main = ui.col({ ui.node("col", { key = "page", gap = "md", role = role }, page) }),
			dock = ui.col({ ui.node("col", { key = "page", role = role }, { dock }) }),
		}
	end

	local function render(payload: Payload, state: PanelState, f: F, opts: RenderOpts): BlockView
		local balances = balances_of(payload, opts.openrouter)
		local page: { Node } = { head(payload, f, opts.refreshing) }
		local loading = payload.attempted_at == nil and opts.refreshing
		local cards = if state.tab == "overview" and not loading then cards_of(list(payload.accounts), balances) else nil
		local show_reset_details = state.show_reset_details == true

		if state.preview and cards ~= nil and #cards > 0 then
			local role = PREVIEW_ROLE
			if is_tall(cards, opts) then
				role ..= if has_days(cards, f) then "-tall-daily" else "-tall"
			end
			table.insert(page, ui.node("col", { key = "view", role = role }, {
				render_card(cards[card_index(cards, state.card)], f, opts, show_reset_details, true),
			}))
			return layout(page, ui.node("row", { key = "preview-nav", justify = "between", align = "center", wrap = true }, {
				legend(PREVIEW_LEGEND),
				ui.button("Back to Overview", { key = "back", size = "sm", keys = { "esc" }, actions = { click = "back" } }),
			}), opts.columns)
		end

		local listed = sources(payload, balances, f.now)
		table.insert(page, tabs(state, listed))
		if state.tab == "overview" then
			local strip = stats(payload, balances, f)
			if strip ~= nil then
				table.insert(page, strip)
			end
		end
		local entries = if state.tab == "details" then DETAILS_LEGEND else OVERVIEW_LEGEND
		if loading then
			table.insert(page, activity("view", T.loading))
		elseif state.tab == "details" then
			table.insert(page, details(listed, state, f, opts.intervals))
		elseif cards ~= nil and #cards > 0 then
			table.insert(page, grid(cards, card_index(cards, state.card), f, opts, show_reset_details))
			entries = CARD_LEGEND
		else
			table.insert(page, empty_overview(payload))
		end
		return layout(page, legend(entries), opts.columns)
	end

	return { render = render }
end

return M
