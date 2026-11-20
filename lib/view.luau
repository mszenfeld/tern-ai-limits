--!strict
-- The AI Limits panel (block `ai-limits.panel`): the K4 payload as a page of
-- Tern nodes. Head row, stats strip, Overview/Details tabs, the active view,
-- and the key legend in the dock. `new(ui)` takes `tern.ui`, so tests can
-- render the view with a stub.

local format = require("./format")
local util = require("./util")

type UI = typeof(tern.ui)
type F = format.F
type Payload = { [string]: any }

-- The panel's own state: which tab shows.
export type PanelState = { tab: string }

export type View = {
	render: (payload: Payload, state: PanelState, f: F, refreshing: boolean) -> BlockView,
}

local T = format.text
local VIEW_TONE = format.VIEW_TONE

local LEGEND = { { "tab", "views" }, { "r", "refresh" }, { "esc", "close" } }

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

-- A node key from an account or balance id: node ids join keys with ".",
-- so characters outside [A-Za-z0-9_:-] become "_".
local function node_key(used: { [string]: boolean }, id: string): string
	return unique(used, (string.gsub(id, "[^%w_:%-]", "_")))
end

local M = {}

function M.new(ui: UI): View
	local function note(key: string, text: string, token: string?): Node
		return ui.node("text", { key = key, spans = { ui.span(text, token or "muted") } })
	end

	-- A labeled meter row: a fixed-width label, then the bar with its value
	-- and an optional dimmer total.
	local function meter_row(key: string, label: Node, value: number?, text: string, total: string?, level: format.Level): Node
		return ui.node("row", { key = key, gap = "md" }, {
			with(label, { key = "label", truncate = "end", min = { w = "20ch" }, max = { w = "20ch" } }),
			ui.node("meter", { key = "meter", value = value, label = text, total = total, tone = VIEW_TONE[level] }),
		})
	end

	local function head(payload: Payload, f: F, refreshing: boolean): Node
		local since = f.since(payload.updated_at)
		local meta = "   " .. (if since ~= nil then T.updated(since) else T.not_read)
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
		return ui.node("row", { key = "head", justify = "between", align = "center" }, {
			ui.node("text", { key = "title", spans = { ui.span(T.title, "title"), ui.span(meta, "muted") } }),
			ui.node("row", { key = "end", gap = "sm", align = "center" }, controls),
		})
	end

	-- The four tiles of Hermes' OverviewPanel.
	local function stats(payload: Payload, f: F): Node
		local summary = if type(payload.summary) == "table" then payload.summary else {}
		local items: { { [string]: any } } = {}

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
			table.insert(items, {
				label = T.tile.credits,
				value = {
					ui.span(T.credits.approximate(f.money(credits.remaining_usd))),
					ui.span(" " .. T.of(f.money(credits.grant_usd)), "muted"),
				},
				sub = if #parts > 0 then table.concat(parts, " · ") else T.credits.tile_none,
				title = T.credits.tip,
			})
		else
			table.insert(items, {
				label = T.tile.credits,
				value = T.tile.none,
				sub = T.credits.tile_none,
				title = T.credits.tip,
			})
		end

		local balance = util.finite(summary.openrouter_usd)
		table.insert(items, {
			label = format.vendor_name("openrouter"),
			value = if balance ~= nil then f.money(balance) else T.tile.none,
			sub = T.balance.account,
		})

		local reset = summary.next_reset
		if type(reset) == "table" then
			table.insert(items, {
				label = T.tile.next_reset,
				value = f.reset(reset.reset_at) or T.tile.none,
				sub = format.vendor_name(reset.vendor, true)
					.. " · "
					.. format.window_label(reset)
					.. " · "
					.. f.countdown(reset.reset_at),
			})
		else
			table.insert(items, { label = T.tile.next_reset, value = T.tile.none })
		end

		return ui.node("stats", { key = "stats", items = items })
	end

	local function tabs(state: PanelState): Node
		return ui.node("tabs", {
			key = "tabs",
			active = state.tab,
			items = {
				{ id = "overview", label = T.tabs.overview },
				{ id = "details", label = T.tabs.details },
			},
		})
	end

	-- The credits rows of an account card (Hermes creditsRow).
	local function credits_rows(children: { Node }, account: any, f: F)
		local credits = account.credits
		local state = format.state_text(credits, "credits", account.vendor)
		local remaining, grant = util.finite(credits.remaining_usd), util.finite(credits.grant_usd)
		local ratio: number? = nil
		local text = T.credits.not_connected
		if remaining ~= nil and grant ~= nil then
			text = T.credits.value(f.money(remaining), f.money(grant))
			if grant > 0 then
				ratio = math.min(1, remaining / grant)
			end
		end
		local level: format.Level = if ratio ~= nil then format.level(ratio * 100) else "muted"
		local cycle = f.cycle(credits.cycle_end)
		local label = ui.node("text", { spans = { ui.span(T.credits.row, "muted") }, title = T.credits.tip })
		table.insert(
			children,
			meter_row("credits", label, ratio, text, if cycle ~= nil then T.credits.expires(cycle) else nil, level)
		)
		if remaining == 0 and grant ~= nil then
			table.insert(children, note("zero", T.credits.zero))
		end
		if state.hint ~= nil then
			table.insert(children, note("credits-hint", state.hint))
		end
	end

	-- One account as a card (Hermes accountGroup).
	local function account_card(account: any, key: string, f: F): Node
		local limits = if type(account.limits) == "table" then account.limits else {}
		local windows = list(limits.windows)
		local children: { Node } = {}
		if limits.state == "no-session" then
			local label = ui.node("text", { spans = { ui.span(T.window.session) } })
			table.insert(children, meter_row("session", label, nil, T.no_session, nil, "muted"))
		end
		for i, window in windows do
			local pct = util.finite(window.remaining_pct)
			local name = format.window_label(window)
			local label = ui.node("text", { spans = { ui.span(name) }, title = name })
			table.insert(
				children,
				meter_row(
					"w" .. tostring(i),
					label,
					if pct ~= nil then pct / 100 else nil,
					if pct ~= nil then T.pct_left(pct) else T.no_session,
					f.resets_suffix(window.reset_at),
					format.level(pct)
				)
			)
		end
		if limits.state == "ok" and #windows == 0 then
			table.insert(children, note("no-windows", T.limits.no_windows))
		end
		if type(account.credits) == "table" then
			credits_rows(children, account, f)
		end
		local extra = limits.extra_usage
		if type(extra) == "table" then
			local used = f.currency(extra.used, extra.currency)
			table.insert(children, note("extra", T.extra_usage(used, f.currency(extra.limit, extra.currency))))
		end
		local codex = limits.codex_credits
		if type(codex) == "table" then
			local value = if codex.unlimited == true
				then T.unlimited
				elseif util.finite(codex.balance) == nil then T.tile.none
				else f.number(codex.balance)
			table.insert(children, note("codex-credits", T.codex_credits(value)))
		end
		local banked = util.finite(limits.banked_resets)
		if account.vendor == "codex" and banked ~= nil then
			table.insert(children, note("banked", T.banked(banked), "success"))
		end
		local ignored = list(limits.ignored_fields)
		if #ignored > 0 then
			local names: { string } = {}
			for _, name in ignored do
				table.insert(names, tostring(name))
			end
			table.insert(children, note("ignored", T.limits.also_had(table.concat(names, ", "))))
		end
		if limits.state ~= "ok" and limits.state ~= "no-session" then
			local state = format.state_text(limits, "limits", account.vendor)
			table.insert(children, note("status", state.hint or state.label, VIEW_TONE[state.level]))
		end
		local icon = if account.credits == nil
			then "warn"
			elseif account.vendor == "claude" then "provider-anthropic"
			else "provider-openai"
		return ui.card(format.account_name(account), children, {
			key = key,
			icon = icon,
			meta = if type(account.plan) == "string" then account.plan else nil,
		})
	end

	local function balance_card(balance: any, key: string, f: F): Node
		local state = format.state_text(balance, "balance", balance.vendor)
		local amount = util.finite(balance.balance_usd)
		local value = if amount ~= nil
			then ui.span(f.money(amount), "title mono")
			else ui.span(state.label, VIEW_TONE[state.level])
		local children: { Node } = { ui.node("text", { key = "value", spans = { value } }) }
		if state.hint ~= nil then
			table.insert(children, note("hint", state.hint))
		end
		return ui.card(format.vendor_name(balance.vendor), children, {
			key = key,
			icon = "provider:openrouter",
			meta = T.balance.account,
		})
	end

	local function edit_settings(): Node
		return ui.button(T.empty.edit, { key = "edit", icon = "gear", actions = { click = "settings" } })
	end

	local function overview(payload: Payload, f: F): Node
		local accounts = list(payload.accounts)
		local balances = list(payload.balances)
		if #accounts == 0 and #balances == 0 then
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

		local children: { Node } = {}
		if #accounts > 0 then
			local summary = if type(payload.summary) == "table" then payload.summary else {}
			local counts = T.counts(util.finite(summary.accounts) or 0, util.finite(summary.providers) or 0)
			local used: { [string]: boolean } = {}
			local cards: { Node } = {}
			for i, account in accounts do
				local key = node_key(used, if type(account.id) == "string" then account.id else "account-" .. tostring(i))
				table.insert(cards, account_card(account, key, f))
			end
			local head = { ui.span(T.section.subscriptions, "strong"), ui.span("  " .. counts, "muted") }
			table.insert(children, with(ui.section(head, cards), { key = "subscriptions" }))
		end
		if #balances > 0 then
			local used: { [string]: boolean } = {}
			local cards: { Node } = {}
			for i, balance in balances do
				local key = node_key(used, if type(balance.id) == "string" then balance.id else "balance-" .. tostring(i))
				table.insert(cards, balance_card(balance, key, f))
			end
			local head = { ui.span(T.section.balance, "strong"), ui.span("  " .. T.payg, "muted") }
			table.insert(children, with(ui.section(head, cards), { key = "balance" }))
		end
		return ui.node("col", { key = "view", gap = "md" }, children)
	end

	-- Every source with its state, one table row each (Hermes DetailsPanel),
	-- then the hints of the rows that have one.
	local function details(payload: Payload, f: F): Node
		local rows: { TableRow } = {}
		local hints: { Node } = {}
		local used: { [string]: boolean } = {}
		local function add(id: string, item: string, source: string, state: format.StateText, read: any)
			local row_id = unique(used, id)
			local cell: TextCell = { text = state.label, dot = VIEW_TONE[state.level], title = state.hint }
			table.insert(rows, { id = row_id, cells = { item, source, cell, f.reset(read) or "" } })
			if state.hint ~= nil then
				local spans = { ui.span(item .. ": ", "strong"), ui.span(state.hint, "muted") }
				table.insert(hints, ui.node("text", { key = "h" .. tostring(#hints + 1), spans = spans }))
			end
		end

		for i, account in list(payload.accounts) do
			local id = if type(account.id) == "string" then account.id else "account-" .. tostring(i)
			local who = format.account_name(account)
			local limits = if type(account.limits) == "table" then account.limits else {}
			add(
				id .. ":limits",
				T.details.limits_item(who),
				format.source_description(account, "limits"),
				format.state_text(limits, "limits", account.vendor),
				limits.fetched_at
			)
			local credits = if type(account.credits) == "table" then account.credits else limits
			add(
				id .. ":credits",
				T.details.credits_item(who),
				format.source_description(account, "credits"),
				format.state_text(credits, "credits", account.vendor),
				credits.fetched_at
			)
		end
		for _, balance in list(payload.balances) do
			add(
				if type(balance.id) == "string" then balance.id else "openrouter",
				format.vendor_name("openrouter"),
				T.source.openrouter(balance.key_name),
				format.state_text(balance, "balance", balance.vendor),
				balance.fetched_at
			)
		end
		for _, issue in list(payload.config_issues) do
			local field = if type(issue.field) == "string" then issue.field else T.hint.unknown_field
			local storage = issue.reason == "storage-error"
			add(
				"config:" .. field,
				if storage then T.details.storage_item(field) else T.details.config_item(field),
				if storage then T.source.storage else T.source.config,
				{ label = T.state.error, level = "bad", hint = format.issue_hint(issue) },
				nil
			)
		end

		local cols: { Col } = {
			{ id = "item", head = T.details.item, grow = 1, priority = 3 },
			{ id = "source", head = T.details.source, grow = 2, priority = 1 },
			{ id = "state", head = T.details.state, priority = 2 },
			{ id = "read", head = T.details.read, align = "end", mono = true, priority = 0 },
		}
		local children: { Node } = {
			note("subtitle", T.details.subtitle),
			with(ui.table(cols, rows, { empty = { ui.span(T.details.empty, "muted") } }), { key = "sources" }),
		}
		if #hints > 0 then
			table.insert(children, with(ui.lines(hints), { key = "hints" }))
		end
		return ui.node("col", { key = "view", gap = "md" }, children)
	end

	local function legend(): Node
		local spans: { Span } = {}
		for _, entry in LEGEND do
			table.insert(spans, ui.span(entry[1], "key"))
			table.insert(spans, ui.span(" " .. entry[2] .. "  ", "muted"))
		end
		return ui.node("text", { key = "keys", spans = spans })
	end

	local function render(payload: Payload, state: PanelState, f: F, refreshing: boolean): BlockView
		local current: Node
		if payload.updated_at == nil and refreshing then
			current = ui.node("shimmer", { key = "view", text = T.loading })
		elseif state.tab == "details" then
			current = details(payload, f)
		else
			current = overview(payload, f)
		end
		return {
			main = ui.node("col", { gap = "md" }, { head(payload, f, refreshing), stats(payload, f), tabs(state), current }),
			dock = ui.col({ legend() }),
		}
	end

	return { render = render }
end

return M
