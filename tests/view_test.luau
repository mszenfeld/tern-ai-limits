-- lib/view.luau and lib/widgets.luau on the golden status payload, with a stub
-- of tern.ui whose builders return the documented node shapes and reject
-- what Tern rejects (a child that is no node, duplicate sibling keys,
-- unknown tones).

local fs = require("@lune/fs")
local serde = require("@lune/serde")
local t = require("./support/t")
local format = require("../lib/format")
local history = require("../lib/history")
local util = require("../lib/util")
local view_module = require("../lib/view")
local widgets = require("../lib/widgets")

local TONES = {
	neutral = true,
	accent = true,
	info = true,
	success = true,
	warning = true,
	error = true,
	pending = true,
	muted = true,
	user = true,
}

local function node(kind: string, props: any, children: any): any
	local p = if props ~= nil then table.clone(props) else {}
	if p.tone ~= nil then
		assert(TONES[p.tone], kind .. ": unknown tone " .. tostring(p.tone))
	end
	local n: any = { k = kind, p = p }
	if children ~= nil then
		assert(type(children) == "table" and children.k == nil, kind .. ": children must be a list of nodes")
		local keys = {}
		for i, child in children do
			assert(type(child) == "table" and type(child.k) == "string", kind .. ": child " .. i .. " is not a node")
			local key = child.p and child.p.key
			if key ~= nil then
				assert(not keys[key], kind .. ": duplicate child key " .. tostring(key))
				keys[key] = true
			end
		end
		n.c = children
	end
	return n
end

local ui = {
	span = function(text: string, style: string?)
		assert(type(text) == "string", "span: text must be a string")
		return { t = text, s = style }
	end,
	link = function(text: string, href: string, style: string?)
		assert(type(text) == "string", "link: text must be a string")
		assert(string.match(href, "^https://[%w.-]+/") ~= nil, "link: href must be an https URL with a host")
		return { t = text, s = style, href = href }
	end,
	text = function(spans)
		return node("text", { spans = spans })
	end,
	col = function(children)
		return node("col", { gap = "sm" }, children)
	end,
	lines = function(children)
		return node("col", { gap = "none" }, children)
	end,
	row = function(children)
		return node("row", { gap = "sm" }, children)
	end,
	card = function(head, children, props)
		local p = if props ~= nil then table.clone(props) else {}
		p.head = head
		return node("card", p, children)
	end,
	section = function(head, children)
		return node("section", { head = head }, children)
	end,
	badge = function(text: string, tone: string)
		return node("badge", { text = text, tone = tone })
	end,
	button = function(text: string?, props)
		local p = if props ~= nil then table.clone(props) else {}
		p.text = text
		return node("button", p)
	end,
	kv = function(items)
		for i, item in items do
			assert(#item == 2, "kv: item " .. i .. " is not a key and a value")
		end
		return node("kv", { items = items })
	end,
	table = function(cols, rows, opts)
		local p = if opts ~= nil then table.clone(opts) else {}
		local ids = {}
		for _, row in rows do
			assert(type(row.id) == "string", "table: row without id")
			assert(not ids[row.id], "table: duplicate row id " .. row.id)
			ids[row.id] = true
			assert(#row.cells == #cols, "table: row " .. row.id .. " has " .. #row.cells .. " cells")
			if type(row.cells[3]) == "table" and row.cells[3].dot ~= nil then
				assert(TONES[row.cells[3].dot], "table: unknown dot tone " .. tostring(row.cells[3].dot))
			end
		end
		p.cols, p.rows = cols, rows
		return node("table", p)
	end,
	node = node,
}

local view = view_module.new(ui :: any)

-- Every string in a node tree, prop and span values included.
local function strings(value: any, out: { string }?): { string }
	local found = out or {}
	if type(value) == "string" then
		table.insert(found, value)
	elseif type(value) == "table" then
		for _, v in value do
			strings(v, found)
		end
	end
	return found
end

local function contains(tree: any, text: string): boolean
	for _, s in strings(tree) do
		if string.find(s, text, 1, true) then
			return true
		end
	end
	return false
end

local function find_key(tree: any, key: string): any
	if type(tree) ~= "table" then
		return nil
	end
	if tree.p and tree.p.key == key then
		return tree
	end
	for _, child in tree.c or {} do
		local found = find_key(child, key)
		if found then
			return found
		end
	end
	return nil
end

-- The node id Tern gives the node keyed `key`: its parents' keys joined by
-- ".", under the region root `root`.
local function id_of(tree: any, key: string, root: string?): string?
	local here = root or "main"
	for _, child in tree.c or {} do
		local id = here .. "." .. tostring(child.p and child.p.key)
		if child.p and child.p.key == key then
			return id
		end
		local found = id_of(child, key, id)
		if found then
			return found
		end
	end
	return nil
end

local CLAUDE_BILLING = "https://platform.claude.com/spending/billing"
local OPENAI_BILLING = "https://platform.openai.com/settings/organization/billing/credit-grants"

-- Every link target in a node tree or widget card, in no set order.
local function hrefs(value: any, out: { string }?): { string }
	local found = out or {}
	if type(value) == "table" then
		for k, v in value do
			if k == "href" then
				table.insert(found, v)
			else
				hrefs(v, found)
			end
		end
	end
	return found
end

local function utc(ts: number): { [string]: any }
	return os.date("!*t", ts) :: any
end

local function golden(): any
	return serde.decode("json", fs.readFile("tests/fixtures/payload_full.json"))
end

-- Exercise the renderer's multi-window behavior independently of the source.
local function with_scoped_week(): any
	local payload = golden()
	local windows = payload.accounts[1].limits.windows
	windows[2] = { kind = "week", model = "Model A", used_pct = 1, remaining_pct = 99, reset_at = windows[1].reset_at }
	return payload
end

local function fmt(payload: any)
	return format.new(util.parse_iso(payload.generated_at) :: number, utc)
end

local function render(payload: any, tab: string, refreshing: boolean?, openrouter: boolean?, h: any?): any
	return view.render(
		payload,
		{ tab = tab },
		fmt(payload),
		{ refreshing = refreshing == true, openrouter = openrouter, history = h }
	)
end

local function deep_copy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in value do
		copy[k] = deep_copy(v)
	end
	return copy
end

t.test("view: overview of the golden payload", function()
	local payload = golden()
	local out = render(payload, "overview")
	for _, text in {
		"AI Limits",
		"last successful read 0 s ago",
		"Tightest limit",
		"11%",
		"Claude · Main · Week",
		"$9.60",
		"Next reset",
		"in 2 d 4 h",
		"Wed 17:59 · Claude · Week",
		"5 accounts · 2 providers",
		"no session",
		"11% left",
		"Wed, Nov 4 · 17:59",
		"Runs out in ~14 h",
		"Runs out in ~3 d 20 h",
		"API spend",
		"$58.00",
		"organization total since Oct 10",
		"$237.00",
		"organization total since Oct 28",
		"View API balance",
		"No usage windows reported for this login.",
		"2 resets banked",
		"Invalid account entry (vendor).",
	} do
		t.truthy(contains(out.main, text), text)
	end
	t.falsy(contains(out, "/Users/"), "no paths")
	t.falsy(contains(out, "/home/"), "no paths")
	t.falsy(contains(out, "≈"), "no estimates")
	t.falsy(contains(out, "API credits"), "spend is not called credits")
	local tabs = find_key(out.main, "tabs")
	t.eq(tabs.k, "tabs")
	t.eq(tabs.p.active, "overview")
	local stats = find_key(out.main, "stats")
	t.eq(stats.k, "stats")
	t.eq(stats.p.role, "ai-limits.stats")
	t.eq(#stats.p.items, 3)
	t.eq(stats.p.items[2], { label = "Next reset", value = "in 2 d 4 h", title = "Wed 17:59 · Claude · Week" })
	t.eq(stats.p.items[3].label, "OpenRouter")
	t.eq(stats.p.items[3].value, "$9.60")
	t.eq(find_key(out.main, "view").k, "col")
	t.eq(out.dock.k, "col", "dock root is a container")
	t.truthy(contains(out.dock, "views") and contains(out.dock, "refresh") and contains(out.dock, "close"), "legend")
	local broken = find_key(out.main, "broken")
	t.eq(broken.p.icon, "warn")
	t.eq(find_key(out.main, "claude").p.icon, "provider-anthropic")
	t.eq(find_key(find_key(out.main, "claude"), "plan"), nil, "unknown plans do not get a badge")
	local codex = find_key(out.main, "codex")
	t.eq(codex.p.icon, "provider-openai")
	t.eq(codex.p["end"], (id_of(out.main, "codex") :: string) .. ".plan")
	t.eq(find_key(codex, "plan").p.text, "Pro 200")
	local balance = find_key(out.main, "openrouter")
	t.eq(balance.k, "card", "the balance is a card among the accounts")
	t.eq(balance.p.icon, "provider:openrouter")
	t.eq(balance.p.meta, "pay-as-you-go")
	t.truthy(contains(balance, "$9.60"), "the amount")
	local ent = find_key(out.main, "claude-ent")
	t.eq(find_key(ent, "spend"), nil, "spend that is not set up stays off the card")
	t.eq(find_key(ent, "balance-link").p.spans, { { t = "View API balance", href = CLAUDE_BILLING } }, "its link stays")
	t.eq(#tabs.p.items, 2, "the charts and limits share Overview")
	t.eq(tabs.p.items[2].label, { { t = "Details " }, { t = "5", s = "warning" } }, "attention count")
	local refresh = find_key(out.main, "refresh")
	t.eq(refresh.p.actions, { click = "refresh" })
	t.eq(refresh.p.keys, { "r" })
	t.falsy(refresh.p.busy, "not busy")
end)

t.test("view: meters mark even pace and show reset facts and warnings without unfolding", function()
	local payload = with_scoped_week()
	local out = render(payload, "overview")
	local claude = find_key(out.main, "claude")
	local week = find_key(claude, "w1")
	local bar = find_key(week, "bar")
	t.eq(bar.p.value, 0.11)
	t.eq(bar.p.tone, "error")
	t.eq(#bar.p.marks, 1)
	-- 4 d 19 h 50 min of the week gone: even use leaves 31% by now.
	t.truthy(math.abs(bar.p.marks[1].at - (1 - 417000 / 604800)) < 1e-9, "the tick at the time still to come")
	t.eq(bar.p.marks[1].title, "Even pace: 31% left by now")
	local at = find_key(week, "reset-at")
	t.truthy(contains(at, "Reset at") and contains(at, "Wed, Nov 4 · 17:59"))
	local countdown = find_key(week, "countdown")
	t.truthy(contains(countdown, "Time to reset") and contains(countdown, "in 2 d 4 h"))
	local warning = find_key(week, "runout")
	t.eq(warning.k, "badge")
	t.eq(warning.p.tone, "warning")
	t.eq(warning.p.text, "Runs out in ~14 h")

	local scoped = find_key(claude, "w2")
	t.truthy(contains(find_key(scoped, "reset-at"), "Wed, Nov 4 · 17:59"))
	t.falsy(contains(scoped, "left at reset"), "the regular forecast is not in the window row")
	t.eq(find_key(scoped, "runout"), nil, "a window on pace does not get a warning")
	local details = find_key(claude, "reset-details")
	t.eq(details.p.collapsed, true)
	t.eq(find_key(details, "forecast").p.items, { { "Week · Model A", "~99% left at reset" } })
	t.eq(find_key(find_key(out.main, "codex"), "reset-details"), nil, "warnings alone don't add a section")

	local expanded = view.render(payload, { tab = "overview", show_reset_details = true }, fmt(payload), { refreshing = false })
	t.eq(find_key(find_key(expanded.main, "claude"), "reset-details").p.collapsed, false)

	t.eq(find_key(find_key(claude, "spend"), "bar"), nil, "API spend has no meter and no pace tick")
	local session = find_key(claude, "session")
	t.eq(find_key(session, "bar"), nil, "no session: no bar and no tick")
	t.eq(find_key(session, "reset"), nil, "no session: no reset facts")
end)

t.test("view: an Antigravity card folds every model group but the first", function()
	local payload = golden()
	local now = util.parse_iso(payload.generated_at) :: number
	local soon, week = util.iso_utc(now + 3600), util.iso_utc(now + 2 * 86400)
	local account = payload.accounts[5]
	account.vendor, account.credits = "antigravity", { state = "not-configured" }
	local function windows(session: number, weekly: number): { any }
		return {
			{ kind = "session", model = "Gemini", remaining_pct = 61, reset_at = soon },
			{ kind = "week", model = "Gemini", remaining_pct = 45, reset_at = week },
			{ kind = "session", model = "Claude and GPT", remaining_pct = session, reset_at = soon },
			{ kind = "week", model = "Claude and GPT", remaining_pct = weekly, reset_at = week },
		}
	end
	local function card(state: any?): any
		return find_key(view.render(payload, state or { tab = "overview" }, fmt(payload), { refreshing = false }).main, "codex")
	end
	local function keys(tree: any): { string }
		local found = {}
		for _, child in tree.c do
			table.insert(found, child.p.key)
		end
		return found
	end
	local function least(tree: any): any
		return find_key(tree, "models-1").p.head[3]
	end

	account.limits.windows = windows(100, 96)
	local folded = card()
	t.truthy(find_key(folded, "w1") ~= nil and find_key(folded, "w2") ~= nil)
	t.falsy(table.find(keys(folded), "w3") or table.find(keys(folded), "w4"), "not beside Gemini's windows")
	local fold = find_key(folded, "models-1")
	t.eq({ fold.p.head[1].t, fold.p.collapsible, fold.p.collapsed }, { "Claude and GPT", true, true } :: { any })
	t.eq(keys(fold), { "w3", "w4" })
	t.eq(find_key(find_key(fold, "w4"), "label").p.spans, { { t = "Week" } }, "the fold already names the models")
	t.eq(find_key(find_key(fold, "w4"), "label").p.title, "Week · Claude and GPT")
	t.eq(least(folded), { t = "96% left", s = "muted" }, "the tightest of its windows")

	t.eq(find_key(card({ tab = "overview", card = "codex", preview = true }), "models-1").p.collapsed, false)

	account.limits.windows = windows(3, 96)
	t.eq(least(card()), { t = "3% left", s = "error" }, "a low limit shows on the closed fold")
	account.limits.windows = windows(100, 25)
	t.eq(least(card()), { t = "25% left", s = "warning" })
	account.limits.windows = windows(100, 60)
	account.limits.windows[4].used_pct = 40
	account.limits.windows[4].reset_at = util.iso_utc(now + 6 * 86400)
	t.eq(least(card()), { t = "60% left", s = "warning" }, "40% in a day runs out before the reset")

	account.limits.state = "timeout"
	t.eq(#find_key(card(), "models-1").p.head, 1, "a last reading is not current")
	account.limits.state = "ok"

	account.fold_models = false
	local flat = card()
	t.eq(find_key(flat, "models-1"), nil)
	t.truthy(table.find(keys(flat), "w3") and table.find(keys(flat), "w4"))
	t.eq(find_key(find_key(flat, "w4"), "label").p.spans, { { t = "Week · Claude and GPT" } })

	account.fold_models = nil
	account.limits.windows = windows(100, 96)
	table.insert(account.limits.windows, {
		kind = "window", model = "Third-party agents", seconds = 31 * 86400, used_pct = 29.1, remaining_pct = 70.9,
		reset_at = week, read_at = util.iso_utc(now - 720),
	})
	local allowed = card()
	t.eq(keys(find_key(allowed, "models-1")), { "w3", "w4" }, "the allowance is no model group")
	t.truthy(table.find(keys(allowed), "w5"), "it stays in view")
	t.eq(find_key(find_key(allowed, "w5"), "label").p.spans, { { t = "Month · Third-party agents" } })
	t.truthy(contains(find_key(allowed, "w5"), "71% left"))
	t.truthy(contains(find_key(allowed, "allowance-read"), "omp read this allowance 12 min ago"))
	account.limits.state = "timeout"
	t.eq(find_key(card(), "allowance-read"), nil, "a last reading already says it is old")
	account.limits.state = "ok"

	account.fold_models = nil
	account.limits.windows = { account.limits.windows[4] }
	t.eq(find_key(card(), "models-1"), nil, "the only group is never folded")
	account.vendor = "codex"
	account.limits.windows = windows(100, 96)
	t.eq(find_key(card(), "models-1"), nil, "other vendors show every window")
end)

t.test("view: a same-day reset stays dated even when there is no pace estimate", function()
	local payload = with_scoped_week()
	local windows = payload.accounts[1].limits.windows
	windows[1].reset_at = "2026-11-02T18:59:00Z"
	windows[1].used_pct = nil
	windows[2].reset_at = "invalid"
	local claude = find_key(render(payload, "overview").main, "claude")
	local week = find_key(claude, "w1")
	t.truthy(contains(find_key(week, "reset-at"), "Mon, Nov 2 · 18:59"))
	t.truthy(contains(find_key(week, "countdown"), "in 5 h 10 min"))
	t.eq(find_key(week, "runout"), nil)
	t.eq(find_key(find_key(claude, "w2"), "reset"), nil, "an invalid time does not render a countdown")
	t.eq(find_key(claude, "reset-details"), nil, "no forecasts: no disclosure")
end)

t.test("view: a month's trend is dated, not named by weekdays that repeat", function()
	local payload = golden()
	local now = util.parse_iso(payload.generated_at) :: number
	local limits = payload.accounts[5].limits
	limits.windows = {
		{ kind = "window", seconds = 2592000, used_pct = 40, remaining_pct = 60, reset_at = "2026-11-20T12:00:00Z" },
	}
	local h = history.empty()
	t.truthy(history.record(h, payload, now))
	local trend = find_key(find_key(render(payload, "overview", false, nil, h).main, "codex"), "trend")
	t.eq(find_key(trend, "since").p.spans, { { t = "Month since Wed, Oct 21 · 12:00", s = "muted" } })
	local dates = {}
	for _, label in find_key(trend, "chart").p.labels do
		if label ~= "" then
			table.insert(dates, label)
		end
	end
	t.eq(dates, { "Oct 26", "Nov 2", "Nov 9", "Nov 16" }, "a label where each week starts")
	local first = find_key(trend, "days").c[1].c[1].p.title
	t.eq(string.match(first, "^[^\n]+"), "Wed, Oct 21 · 12:00 · even pace 100%")
end)

t.test("view: the trend of each account's main window", function()
	local payload = with_scoped_week()
	local now = util.parse_iso(payload.generated_at) :: number
	local h = history.empty()
	t.truthy(history.record(h, payload, now), "the golden readings")
	local out = render(payload, "overview", false, nil, h)
	local claude = find_key(out.main, "claude")
	t.truthy(contains(claude, "11% left"), "the same card still shows its limit")
	t.truthy(contains(claude, "Wed, Nov 4 · 17:59"), "the same card still shows its reset")
	local trend = find_key(claude, "trend")
	local reset_index = table.find(claude.c, find_key(claude, "reset-details"))
	t.truthy(reset_index ~= nil and claude.c[reset_index + 1] == trend, "the trend follows Reset details")
	t.eq(trend.k, "col")
	t.eq(find_key(trend, "since").p.spans, { { t = "Week since Wed 17:59", s = "muted" } })
	local chart = find_key(trend, "chart")
	t.eq(chart.k, "chart")
	t.eq(chart.p.kind, "line")
	t.eq(chart.p.min, 0)
	t.eq(chart.p.max, 100)
	t.eq(#chart.p.labels, history.SLOTS + 1)
	local days = {}
	for _, label in chart.p.labels do
		if label ~= "" then
			table.insert(days, label)
		end
	end
	t.eq(days, { "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" }, "a label where each day starts")
	local left, even = chart.p.series[1], chart.p.series[2]
	t.eq(left.label, "Left")
	t.eq(left.token, "error", "the line takes the window's level")
	t.eq(even.label, "Even pace")
	t.eq(#left.values, history.SLOTS + 1)
	t.eq(even.values[1].value, 100)
	t.eq(even.values[history.SLOTS + 1].value, 0)
	-- Now is 57.9 slots into the week: the one reading sits at point 59.
	t.eq(left.values[59].value, 11)
	t.eq(left.values[58].value, nil, "before the first reading")
	t.eq(left.values[60].value, nil, "ahead of now")
	local titles = {}
	for _, column in find_key(trend, "days").c do
		for _, point in column.c do
			table.insert(titles, point.p.title)
		end
	end
	t.truthy(string.find(titles[59], "Mon 13:59 · 11% left · even pace 31%\n\nMon, Nov 2 (UTC)\n", 1, true) == 1)
	t.truthy(string.find(titles[60], "Mon 15:59 · even pace 30%\n\nMon, Nov 2 (UTC)\n", 1, true) == 1)
	t.truthy(find_key(find_key(out.main, "codex"), "trend") ~= nil, "codex has its week")
	t.eq(find_key(find_key(out.main, "claude-ent"), "trend"), nil, "no window, no trend")
	t.eq(find_key(find_key(out.main, "claude-work"), "trend"), nil, "a missing snapshot has no reading")
	local no_history = find_key(render(payload, "overview").main, "claude")
	t.eq(find_key(no_history, "trend"), nil, "no plot before the first reading")
end)

t.test("view: the OpenRouter balance over the last week", function()
	local payload = golden()
	local now = util.parse_iso(payload.generated_at) :: number
	local h = history.empty()
	history.record(h, payload, now)
	local card = find_key(render(payload, "overview", false, nil, h).main, "openrouter")
	t.eq(find_key(card, "spend"), nil, "one reading: nothing spent yet")
	local chart = find_key(find_key(card, "trend"), "chart")
	t.eq(chart.p.kind, "area")
	t.eq(chart.p.unit, "$")
	t.eq(chart.p.last, "$9.60")
	t.eq(#chart.p.series, history.SLOTS + 1)
	t.eq(chart.p.series[history.SLOTS + 1], { value = 9.6, title = "Mon 13:49 · $9.60" })
	t.eq(chart.p.series[history.SLOTS], { title = "Mon 11:49" }, "before the first reading")
	t.eq(find_key(find_key(card, "trend"), "since").p.spans, { { t = "Last 7 days", s = "muted" } })

	h.balances.openrouter = { { t = now - 2 * 86400, v = 12 }, { t = now, v = 9.6 } }
	card = find_key(render(payload, "overview", false, nil, h).main, "openrouter")
	local spend = find_key(card, "spend")
	t.eq(spend.p.spans, { { t = "$2.40 spent in 2 d · lasts ~8 d at this rate", s = "muted" } })
	local spend_index = table.find(card.c, spend)
	local balance_plot = find_key(card, "trend")
	t.truthy(balance_plot ~= nil and spend_index ~= nil and card.c[spend_index + 1] == balance_plot, "the balance chart follows the spend")
	h.balances.openrouter = { { t = now - 7200, v = 12 }, { t = now, v = 9.6 } }
	card = find_key(render(payload, "overview", false, nil, h).main, "openrouter")
	t.eq(find_key(card, "spend").p.spans, { { t = "$2.40 spent in 2 h", s = "muted" } }, "under a day: no projection")
	t.eq(find_key(render(payload, "overview").main, "openrouter").c[2], nil, "no history: the figure alone")
end)

local INTERVALS = { windows = 300, costs = 1800, balance = 300 }

local function details(payload: any, selected: string?, f: format.F?): any
	return view.render(
		payload,
		{ tab = "details", selected = selected },
		f or fmt(payload),
		{ refreshing = false, intervals = INTERVALS }
	)
end

t.test("view: details lists every source in a table beside the selected one's card", function()
	local payload = golden()
	local out = details(payload)
	local tbl = find_key(out.main, "sources")
	t.eq(tbl.k, "table")
	t.eq(tbl.p.selectable, true)
	t.eq(id_of(out.main, "sources"), view_module.SOURCES_ID, "the block's select handler matches the table's id")
	t.eq(#tbl.p.rows, 13, "5 accounts × 2, an invalid account's one row, a balance and a config issue")
	t.eq(tbl.p.rows[1], {
		id = "claude:limits",
		cells = {
			item = { text = "Claude · Main · Limits", icon = "provider-anthropic" },
			state = { text = "no session", dot = "muted" },
			read = { { t = "0 s ago", s = "muted" } },
			next = { { t = "in 5 min", s = "muted" } },
		},
	})
	t.eq(tbl.p.rows[2].id, "claude:credits")
	t.eq(tbl.p.rows[2].cells.item, { text = "Claude · Main · API spend", icon = "provider-anthropic" })
	t.eq(tbl.p.rows[2].cells.next, { { t = "in 30 min", s = "muted" } }, "spend follows the costs interval")
	t.eq(tbl.p.rows[11].id, "broken:limits")
	t.eq(tbl.p.rows[11].cells.item, { text = "Invalid account · broken · Limits", icon = "warn" })
	t.eq(tbl.p.rows[11].cells.next, { { t = "", s = "muted" } }, "an invalid account is never read")
	t.eq(tbl.p.rows[12].cells.item, { text = "OpenRouter · Balance", icon = "provider:openrouter" })
	t.eq(tbl.p.rows[13].id, "config:intervals.costs")
	t.eq(tbl.p.rows[13].cells.state, { text = "error", dot = "error" })
	t.eq(find_key(out.main, "tabs").p.active, "details")
	t.truthy(contains(out.main, "Where each number comes from"), "the description")
	t.truthy(contains(out.dock, "select"), "the legend names ↑ and ↓")
	t.falsy(contains(out, "/Users/"), "no paths")

	-- Nothing chosen yet: the first source that needs attention.
	t.eq(tbl.p.selected, "claude-work:limits")
	local card = find_key(out.main, "detail")
	t.eq(card.k, "card")
	t.eq(card.p.head, "Claude · Work · Limits")
	t.eq(card.p.icon, "provider-anthropic")
	t.eq(card.p["end"], (id_of(out.main, "detail") :: string) .. ".status", "the head's end names the badge")
	t.eq(find_key(card, "status").p, { key = "status", text = "not configured", tone = "warning" })
	t.eq(find_key(card, "facts").p.items, {
		{ "Reads", "Claude Code status line snapshot" },
		{ "Last successful read", { { t = "not yet", s = "muted" } } },
		{ "Last try", { { t = "13:49", s = "mono" }, { t = " · 0 s ago", s = "muted" } } },
		{ "Checks", "every 5 min · next in 5 min" },
	})
	t.eq(find_key(card, "hint").p.spans, { { t = format.text.hint.claude_statusline_missing, s = "warning" } })
	t.eq(find_key(card, "edit"), nil, "a source has no Edit settings")
end)

t.test("view: the card of each kind of source", function()
	local payload = golden()
	local credits = find_key(details(payload, "claude:credits").main, "detail")
	t.eq(credits.p.head, "Claude · Main · API spend")
	t.eq(find_key(credits, "facts").p.items, {
		{
			"Reads",
			"Anthropic Usage and Cost Analytics API (Admin key AI_LIMITS_ANTHROPIC_ADMIN_KEY) · organization spend per day, last 31 days",
		},
		{ "Last successful read", { { t = "13:49", s = "mono" }, { t = " · 0 s ago", s = "muted" } } },
		{ "Checks", "every 30 min · next in 30 min" },
		{ "Reporting cycle", "Oct 10 – Nov 10" },
		{ "Spent", { { t = "$58.00", s = "mono" } } },
		{ "Costs up to", { { t = "10:00", s = "mono" }, { t = " · 3 h ago", s = "muted" } } },
		{ "API balance", { { t = "View API balance", href = CLAUDE_BILLING }, { t = " · Claude Console", s = "muted" } } },
	})
	t.eq(find_key(credits, "hint"), nil, "a working source has no hint")
	t.eq(find_key(credits, "freshness"), nil, "a current reading needs no note")

	local openai = find_key(find_key(details(payload, "codex:credits").main, "detail"), "facts").p.items
	t.eq(openai[1], { "Reads", "OpenAI Costs API (Admin key AI_LIMITS_OPENAI_ADMIN_KEY) · organization spend per day, last 31 days" })
	t.eq(openai[4], { "Reporting cycle", "Oct 28 – Nov 28" })
	t.eq(openai[5], { "Spent", { { t = "$237.00", s = "mono" } } })
	t.eq(openai[6], { "API balance", { { t = "View API balance", href = OPENAI_BILLING }, { t = " · OpenAI Platform", s = "muted" } } })
	t.eq(#openai, 6, "no upstream data time reported, none shown")

	local unset = find_key(details(payload, "claude-ent:credits").main, "detail")
	t.eq(unset.p.head, "Claude · Enterprise · API spend")
	t.eq(find_key(unset, "facts").p.items, {
		{ "Reads", "Anthropic Usage and Cost Analytics API · organization spend per day, last 31 days" },
		{ "Last successful read", { { t = "not yet", s = "muted" } } },
		{ "Last try", { { t = "13:49", s = "mono" }, { t = " · 0 s ago", s = "muted" } } },
		{ "Checks", "every 30 min · next in 30 min" },
		{ "API balance", { { t = "View API balance", href = CLAUDE_BILLING }, { t = " · Claude Console", s = "muted" } } },
	}, "the balance link does not need spend set up")
	t.eq(
		find_key(unset, "hint").p.spans,
		{ { t = "Add a credits block to this account to show its organization's API spend.", s = "muted" } }
	)
	t.eq(hrefs(find_key(details(payload, "claude:limits").main, "detail")), {}, "limits sources have no balance link")

	local limits = find_key(details(payload, "claude:limits").main, "detail")
	local codex = find_key(details(payload, "codex:limits").main, "detail")
	t.eq(find_key(codex, "facts").p.items[1], { "Reads", "Codex App Server · account/rateLimits/read" })
	t.eq(find_key(codex, "facts").p.items[4], { "Plan", "Pro 200" })
	t.eq(
		find_key(limits, "hint").p.spans,
		{ { t = format.text.hint.no_session, s = "muted" } },
		"a hint that needs nothing stays muted"
	)

	local malformed = find_key(details(payload, "claude-alt:limits").main, "detail")
	t.eq(find_key(malformed, "hint").p.spans, { { t = format.text.hint.bad_response, s = "warning" } })

	local setting = find_key(details(payload, "config:intervals.costs").main, "detail")
	t.eq(find_key(setting, "facts").p.items, { { "Reads", "Plugin settings (config.json)" } })
	t.eq(find_key(setting, "edit").p.actions, { click = "settings" })
	t.truthy(contains(setting, "Invalid setting value (intervals.costs); the default is used."), "its hint")

	payload.accounts[4].limits.reason = "keychain-denied"
	payload.accounts[1].limits.attempted_at = "2026-11-02T13:47:00Z"
	local out = details(payload, "claude-alt:limits")
	t.eq(find_key(out.main, "sources").p.rows[1].cells.next, { { t = "in 3 min", s = "muted" } })
	t.eq(find_key(out.main, "sources").p.rows[7].cells.next, { { t = "paused", s = "muted" } })
	t.eq(
		find_key(find_key(out.main, "detail"), "facts").p.items[4],
		{ "Checks", { { t = "paused until you press Refresh", s = "warning" } } }
	)
	payload.accounts[1].limits.attempted_at = "2026-11-02T13:44:30Z"
	t.eq(
		find_key(details(payload).main, "sources").p.rows[1].cells.next,
		{ { t = "within a minute", s = "muted" } },
		"overdue: the next tick reads it"
	)
end)

t.test("view: the Details selection the block's keys move through", function()
	local payload = golden()
	local ids, selected = view_module.source_ids(payload, nil, nil)
	t.eq(#ids, 13)
	t.eq(ids[1], "claude:limits")
	t.eq(ids[13], "config:intervals.costs")
	t.eq(selected, "claude-work:limits", "nothing chosen: the first that needs attention")
	t.eq(select(2, view_module.source_ids(payload, nil, "codex:limits")), "codex:limits")
	t.eq(select(2, view_module.source_ids(payload, nil, "gone")), "claude-work:limits", "a source no longer listed")
	t.eq(find_key(details(payload, "gone").main, "sources").p.selected, "claude-work:limits")

	payload.accounts = { payload.accounts[1] }
	payload.config_issues = {}
	t.eq(select(2, view_module.source_ids(payload, false, nil)), "claude:limits", "nothing needs attention: the first")
	payload.accounts, payload.balances = {}, {}
	local ids_none, none = view_module.source_ids(payload, false, nil)
	t.eq(ids_none, {})
	t.eq(none, nil)
	t.eq(find_key(details(payload).main, "detail").p.head, "No source selected")
end)

t.test("view: loading, empty and settings states", function()
	local payload = golden()
	payload.updated_at, payload.attempted_at = nil, nil
	local loading = render(payload, "overview", true)
	local indicator = find_key(loading.main, "view")
	t.eq(indicator.k, "spinner")
	t.eq(indicator.p.style, "dots")
	t.truthy(contains(indicator, "Reading AI limits…"))
	t.eq(find_key(loading.main, "refresh").p.text, "Refreshing…")
	t.eq(find_key(loading.main, "refresh").p.busy, true)
	t.eq(find_key(render(payload, "details", true).main, "view").k, "spinner")
	t.eq(find_key(render(payload, "overview").main, "refresh").p.text, "Refresh")

	payload.accounts, payload.balances = { payload.accounts[2] }, {}
	payload.attempted_at = payload.generated_at
	local retry = render(payload, "overview", true, false)
	t.truthy(contains(find_key(retry.main, "claude-work"), "not configured"), "retrying a failed first read keeps its card visible")
	t.truthy(contains(find_key(retry.main, "title"), "not read yet"), "an attempt has not changed the last successful read")

	local empty = golden()
	empty.accounts, empty.balances, empty.config_issues = {}, {}, {}
	local none = find_key(render(empty, "overview").main, "view")
	t.eq(none.k, "empty")
	t.eq(none.p.title, "No accounts yet")
	t.eq(none.p.icon, "gauge")
	t.eq(none.p.tone, nil)
	t.eq(none.c[1].p.actions, { click = "settings" })
	t.eq(find_key(render(empty, "overview").main, "stats"), nil, "nothing to sum up: no stats strip")

	empty.config_issues = { { field = "config.json", reason = "invalid-json" } }
	local bad = find_key(render(empty, "overview").main, "view")
	t.eq(bad.k, "empty")
	t.eq(bad.p.tone, "error")
	t.eq(bad.p.title, "Settings need attention")
	t.eq(bad.p.text, format.text.hint.config_invalid_json)

	local settings = render(empty, "details")
	t.eq(find_key(settings.main, "view").k, "row", "details always renders")
	t.truthy(contains(settings.main, "Settings · config.json"), "config row")

	empty.config_issues = { { field = "kv.json", reason = "storage-error" } }
	local storage = render(empty, "details")
	t.truthy(contains(storage.main, "Storage · kv.json"), "storage row")
	t.truthy(contains(storage.main, "Plugin storage (kv.json)"), "storage source")
	t.truthy(contains(storage.main, format.text.hint.storage_error), "storage hint")
end)

t.test("view: duplicate ids, zero spend and odd values render", function()
	local payload = golden()
	local twin = deep_copy(payload.accounts[1])
	twin.label = "Twin"
	table.insert(payload.accounts, twin)
	payload.accounts[1].credits.spent_usd = 0
	payload.accounts[1].limits.windows[1].remaining_pct = 26.5
	local out = render(payload, "overview")
	t.truthy(find_key(out.main, "claude_2") ~= nil, "second claude card keyed apart")
	t.truthy(contains(out.main, "27% left"), "R11 whole percent")
	local spend = find_key(find_key(out.main, "claude"), "spend")
	t.eq(find_key(spend, "value").p.spans, { { t = "$0.00", s = "mono" } }, "zero spend is an amount, shown as current")
	t.eq(find_key(spend, "period").p.spans, { { t = "organization total since Oct 10", s = "muted" } })
	t.eq(find_key(spend, "bar"), nil)
	t.truthy(contains(find_key(find_key(out.main, "claude_2"), "spend"), "$58.00"), "the twin keeps its own amount")
	t.eq(find_key(find_key(details(payload, "claude:credits").main, "detail"), "facts").p.items[5], {
		"Spent",
		{ { t = "$0.00", s = "mono" } },
	})
	t.eq(widgets.view(payload, "claude", fmt(payload)).card[3], {
		label = "API spend",
		text = "$0.00 · organization total since Oct 10",
	})
end)

t.test("view: Overview lists the accounts in order, then the balance", function()
	local out = render(golden(), "overview")
	t.eq(find_key(out.main, "page").p.role, "ai-limits.page-2")
	t.eq(find_key(out.dock, "page").p.role, "ai-limits.page-2", "the legend lines up with the page")
	local grid = find_key(out.main, "view")
	t.eq(grid.p.role, "ai-limits.cards-tall")
	local keys = {}
	for _, card in grid.c do
		table.insert(keys, card.p.key)
	end
	t.eq(keys, { "claude", "claude-work", "claude-ent", "claude-alt", "codex", "broken", "openrouter" })
	t.eq(id_of(out.main, "tabs"), view_module.TABS_ID, "the block's select handler matches the tab strip's id")
	local work = find_key(out.main, "claude-work")
	t.eq(work.p["end"], (id_of(out.main, "claude-work") :: string) .. ".status", "the head's end names the badge")
	t.eq(find_key(work, "status").k, "badge")
	t.eq(find_key(work, "status").p.text, "not configured")
	t.eq(find_key(out.main, "claude").p["end"], nil, "an unread plan has no badge")
end)

t.test("view: card navigation follows reading order when IDs collide", function()
	local payload = golden()
	payload.accounts = { payload.accounts[1], payload.accounts[2] }
	payload.accounts[1].id = "claude.account"
	payload.accounts[2].id = "claude_account"
	payload.balances = {}
	local opts = { refreshing = false }
	local f = fmt(payload)
	local first = view_module.card_target(payload, nil, nil, "up")
	t.eq(first, "claude_account")
	local next_card = view_module.card_target(payload, nil, first, "down")
	local out = view.render(payload, { tab = "overview", card = next_card }, f, opts)
	t.eq(find_key(out.main, "claude_account").p.selected, nil)
	t.eq(find_key(out.main, "claude_account_2").p.selected, true)
	t.eq(id_of(out.main, "claude_account_2"), view_module.card_node_id("claude_account_2"))
	local balance = view_module.card_target(payload, nil, next_card, "down")
	t.eq(balance, "openrouter", "the unconfigured balance is reachable")
	t.eq(view_module.card_target(payload, nil, balance, "down"), balance)
	t.eq(view_module.card_target(payload, false, next_card, "down"), next_card, "hidden balance is skipped")
	t.eq(view_module.card_target({ accounts = {} }, nil, nil), nil)
end)

t.test("view: arrows follow the grid across a resize and stay inside partial rows", function()
	local payload = golden()
	payload.accounts = { payload.accounts[1], payload.accounts[2], payload.accounts[3] }
	payload.balances = {}
	local function move(from: string?, direction: string, width: number?): string?
		return view_module.card_target(payload, false, from, direction, width)
	end

	local wide = view.render(payload, { tab = "overview" }, fmt(payload), { refreshing = false, pane_cols = 88, openrouter = false })
	t.eq(find_key(wide.main, "view").p.role, "ai-limits.cards-tall-2")
	t.eq(move(nil, "down", 88), "claude-ent", "down from top left goes to the next row")
	t.eq(move("claude-ent", "up", 88), "claude")
	t.eq(move("claude", "right", 88), "claude-work")
	t.eq(move("claude-work", "left", 88), "claude")
	t.eq(move("claude-work", "down", 88), "claude-work", "no lower-right card")
	t.eq(move("claude-work", "right", 88), "claude-work", "no wrap to the next row")
	t.eq(move("claude-ent", "left", 88), "claude-ent", "no wrap to the previous row")

	local narrow = view.render(payload, { tab = "overview" }, fmt(payload), { refreshing = false, pane_cols = 87, openrouter = false })
	t.eq(find_key(narrow.main, "view").p.role, "ai-limits.cards-tall")
	t.eq(move(nil, "down", 87), "claude-work", "down follows the single column")
	t.eq(move("claude-work", "up", 87), "claude")
	t.eq(move("claude-work", "right", 87), "claude-work")
	t.eq(move("claude-ent", "down", 87), "claude-ent")

	t.eq(move("claude", "down", nil), "claude-work", "preview keeps reading order")
	t.eq(move("claude-work", "left", nil), "claude")
end)

t.test("view: the columns setting widens the panel and fits as many cards a row as it has room for", function()
	local payload = golden()
	payload.accounts[6] = nil -- five accounts and the balance
	local f = fmt(payload)
	local function show(columns: number?, width: number, state: any?): any
		return view.render(payload, state or { tab = "overview" }, f, { refreshing = false, pane_cols = width, columns = columns })
	end
	local function move(from: string, direction: string, width: number): string?
		return view_module.card_target(payload, nil, from, direction, width, 3)
	end

	for _, case in {
		{ nil :: any, 400, "ai-limits.cards-tall-2" },
		{ 3, 132, "ai-limits.cards-tall-3" },
		{ 3, 131, "ai-limits.cards-tall-2" },
		{ 3, 87, "ai-limits.cards-tall" },
		{ 4, 400, "ai-limits.cards-tall-4" },
	} do
		t.eq(find_key(show(case[1], case[2]).main, "view").p.role, case[3], case[3])
	end
	t.eq({ move("claude", "right", 132), move("claude-work", "right", 132) }, { "claude-work", "claude-ent" })
	t.eq(move("claude-ent", "right", 132), "claude-ent", "no wrap to the next row")
	t.eq(move("claude-work", "down", 132), "codex")
	t.eq(move("openrouter", "up", 132), "claude-ent")
	t.eq(move("claude-work", "down", 131), "claude-alt", "arrows follow the columns that fit")

	-- The width can't depend on the columns that fit: they depend on it.
	for _, state in { { tab = "overview" }, { tab = "details" }, { tab = "overview", preview = true } } :: { any } do
		for _, region in { "main", "dock" } do
			t.eq(find_key(show(3, 87, state)[region], "page").p.role, "ai-limits.page-3")
			t.eq(find_key(show(nil, 87, state)[region], "page").p.role, "ai-limits.page-2")
		end
	end

	payload.accounts = { payload.accounts[1], payload.accounts[2] }
	local preview = { tab = "overview", preview = true }
	t.eq(find_key(show(3, 132).main, "view").p.role, "ai-limits.cards-3", "one row needs no taller popup")
	t.eq(find_key(show(3, 132, preview).main, "view").p.role, "ai-limits.preview")
	t.eq(find_key(show(3, 131).main, "view").p.role, "ai-limits.cards-tall-2", "two rows do")
	t.eq(find_key(show(3, 131, preview).main, "view").p.role, "ai-limits.preview-tall-daily")
	payload.accounts[2] = nil
	t.eq(find_key(show(3, 132).main, "view").p.role, "ai-limits.cards-2", "two cards share the width")
end)

t.test("view: preview shows only the selected account or balance with its chart", function()
	local payload = golden()
	local f = fmt(payload)
	local h = history.empty()
	history.record(h, payload, f.now)
	local opts = { refreshing = false, history = h }
	for _, key in { "claude", "openrouter" } do
		local out = view.render(payload, { tab = "overview", card = key, preview = true }, f, opts)
		t.eq(find_key(out.main, "stats"), nil)
		t.eq(find_key(out.main, "tabs"), nil)
		local cards = find_key(out.main, "view").c
		t.eq(#cards, 1)
		t.eq(cards[1].p.key, key)
		t.truthy(find_key(cards[1], "chart") ~= nil)
		t.truthy(contains(out.dock, "Back to Overview"))
	end
end)

t.test("view: a current API spend has a bar for each day under it", function()
	local payload = golden()
	local function localtime(ts: number): { [string]: any }
		return utc(ts - 7 * 3600)
	end
	local west_of_utc = format.new(fmt(payload).now, localtime)
	local out = view.render(payload, { tab = "overview" }, west_of_utc, { refreshing = false })
	local api = find_key(find_key(out.main, "claude"), "api")
	local spend, daily = find_key(api, "spend"), find_key(api, "daily")
	local at = table.find(api.c, spend)
	t.truthy(at ~= nil and api.c[at + 1] == daily, "the bars follow the amount")
	t.eq(find_key(spend, "period").p.spans, { { t = "organization total since Oct 10", s = "muted" } })
	t.eq(find_key(spend, "days").p.spans, { { t = "by day (UTC), Oct 3 – Nov 2", s = "muted" } })
	local chart, columns = find_key(daily, "chart").p, find_key(daily, "days").c
	t.eq(daily.p.role, "ai-limits.daily")
	t.eq(chart.kind, "bars")
	t.eq(chart.size, "sm")
	t.eq({ #chart.series, #columns }, { 31, 31 }, "a column takes the pointer over each bar")
	t.eq(chart.series[3], { value = 12, tone = "muted" })
	t.eq(columns[3].p.title, "Mon, Oct 5 (UTC)\nAPI spend: $12.00 · before this cycle")
	t.eq(columns[7].p.title, "Fri, Oct 9 (UTC)\nAPI spend: $0.00 · before this cycle")
	t.eq(columns[8].p.title, "Sat, Oct 10 (UTC)\nAPI spend: $0.00", "the cycle's first day matches the caption")
	t.eq(chart.series[31], { value = 10 })
	t.eq(columns[31].p.title, "Mon, Nov 2 (UTC)\nAPI spend: $10.00", "today so far")
	local credit_details = find_key(details(payload, "claude:credits", west_of_utc).main, "detail")
	t.eq(find_key(credit_details, "facts").p.items[4], { "Reporting cycle", "Oct 10 – Nov 10" })
	local cycle_end = util.parse_iso(payload.accounts[1].credits.cycle_end) :: number
	local ended_details = find_key(details(payload, "claude:credits", format.new(cycle_end, localtime)).main, "detail")
	t.eq(find_key(ended_details, "freshness").p.spans, {
		{ t = "This reading is from the reporting cycle that ended Nov 10.", s = "muted" },
	})
	t.truthy(contains(widgets.view(payload, "claude", west_of_utc).card, "$58.00 · organization total since Oct 10"))
	t.truthy(find_key(find_key(out.main, "codex"), "daily") ~= nil, "OpenAI has its own")
	for _, key in { "claude-work", "claude-ent", "openrouter" } do
		t.eq(find_key(find_key(out.main, key), "daily"), nil, key .. ": no spend reading")
	end

	local function preview(card: string): any
		local state = { tab = "overview", card = card, preview = true }
		return find_key(view.render(payload, state, fmt(payload), { refreshing = false }).main, "view")
	end
	t.eq(find_key(find_key(preview("claude"), "daily"), "chart").p.size, "md", "taller in the preview")
	t.eq(preview("openrouter").p.role, "ai-limits.preview-tall-daily", "a card without bars keeps the popup's height")

	local credits = payload.accounts[1].credits
	for _, case in {
		{ name = "zero only", total = 0, last = 0, amount = "$0.00", day = "$0.00" },
		{ name = "refund only", total = -2.5, last = -2.5, amount = "-$2.50", day = "-$2.50" },
		{ name = "sub-cent only", total = 0.01, last = 0, amount = "$0.01", day = "$0.00" },
	} do
		credits.spent_usd = case.total
		credits.daily_usd = table.create(31, 0)
		credits.daily_usd[31] = case.last
		local card = find_key(render(payload, "overview").main, "claude")
		local spend_row = find_key(card, "spend")
		t.eq(find_key(spend_row, "value").p.spans, { { t = case.amount, s = "mono" } }, case.name)
		t.eq(find_key(spend_row, "days").p.spans, { { t = "by day (UTC), Oct 3 – Nov 2", s = "muted" } }, case.name)
		local daily_card = find_key(card, "daily")
		local series = find_key(daily_card, "chart").p.series
		t.eq(#series, 31, case.name)
		t.eq(series[31], { value = math.abs(case.last), tone = if case.last < 0 then "warning" else nil }, case.name)
		t.eq(find_key(daily_card, "days").c[31].p.title, "Mon, Nov 2 (UTC)\nAPI spend: " .. case.day, case.name)
	end

	credits.state = "timeout"
	payload.accounts[5].credits.cycle_end = payload.generated_at
	local kept = render(payload, "overview")
	for _, key in { "claude", "codex" } do
		local card = find_key(kept.main, key)
		t.eq(find_key(card, "daily"), nil, key .. ": a last reading keeps its amount alone")
		t.eq(find_key(card, "days"), nil, key)
	end
	t.eq(preview("claude").p.role, "ai-limits.preview-tall", "no bars, no room for them")
end)

t.test("view: a refund before the reporting cycle keeps its warning tone", function()
	local payload = golden()
	payload.accounts[1].credits.daily_usd[7] = -2.5
	local card = find_key(render(payload, "overview").main, "claude")
	local daily = find_key(card, "daily")
	t.eq(find_key(daily, "chart").p.series[7], { value = 2.5, tone = "warning" })
	t.eq(find_key(daily, "days").c[7].p.title, "Fri, Oct 9 (UTC)\nAPI spend: -$2.50 · before this cycle")
end)

t.test("view: both charts of an account mark the same UTC day and say what it went on", function()
	local payload = golden()
	local now = util.parse_iso(payload.generated_at) :: number
	local h = history.empty()
	local reset = util.parse_iso(payload.accounts[1].limits.windows[1].reset_at) :: number
	local midnight = util.parse_iso("2026-11-01T00:00:00Z") :: number
	h.tracks.claude = {
		kind = "week",
		reset = reset,
		duration = 604800,
		points = { { t = midnight, v = 40 }, { t = midnight + 86400, v = 64 }, { t = now, v = 89 } },
	}
	local state = { tab = "overview", card = "claude", preview = true }
	local claude = find_key(view.render(payload, state, fmt(payload), { refreshing = false, history = h }).main, "claude")
	local trend, spend = find_key(find_key(claude, "trend"), "days").c, find_key(find_key(claude, "daily"), "days").c

	-- The week opened Wed, Oct 28 at 17:59, the 26th of the 31 spend days.
	t.eq(#trend, 8, "a week from 17:59 touches eight days")
	local points, width = 0, 0
	for index, column in trend do
		t.eq(column.p.attrs, { ["data-day"] = index - 1 })
		for _, child in column.c do
			points += if child.p.key == "spent" then 0 else 1
		end
		width += column.p.grow
	end
	t.eq({ points, width }, { history.SLOTS + 1, history.SLOTS }, "every point, with half a step at each edge")
	t.eq(spend[25].p.attrs, nil, "a day before the week has no counterpart")
	t.eq(spend[26].p.attrs, { ["data-day"] = 0 })
	t.eq(spend[31].p.attrs, { ["data-day"] = 5 }, "today")

	local sunday = "Sun, Nov 1 (UTC)\nAPI spend: $18.00\nWeek limit used: 24%"
	t.eq(spend[30].p.title, sunday)
	t.eq(trend[5].c[1].p.title, "Sun 01:59 · 58% left · even pace 52%\n\n" .. sunday)
	t.eq(spend[29].p.title, "Sat, Oct 31 (UTC)\nAPI spend: $0.00\nWeek limit used: no readings")
	t.eq(trend[7].c[1].p.title, "Tue 01:59 · even pace 24%", "nothing to say about a day ahead")

	payload.accounts[1].credits = { state = "not-configured", provider = "anthropic" }
	local alone = find_key(find_key(render(payload, "overview", false, nil, h).main, "claude"), "trend")
	t.eq(
		find_key(alone, "days").c[5].c[1].p.title,
		"Sun 01:59 · 58% left · even pace 52%\n\nSun, Nov 1 (UTC)\nWeek limit used: 24%",
		"without API spend a day still has its limit use"
	)

	local session = payload.accounts[1].limits.windows[1]
	session.kind, session.reset_at = "session", util.iso_utc(now + 3600)
	h.tracks.claude = { kind = "session", reset = now + 3600, duration = 18000, points = { { t = now, v = 89 } } }
	local hours = find_key(find_key(render(payload, "overview", false, nil, h).main, "claude"), "trend")
	local column = find_key(hours, "days").c[1]
	t.eq(column.p.attrs, nil, "a window of hours has no days to link")
	t.eq(column.c[68].p.title, "Mon 13:48 · 11% left · even pace 20%")
end)

t.test("view: the week's API spend shares the usage chart's columns, in place of the 31 days", function()
	local payload = golden()
	local credits = payload.accounts[1].credits
	-- The week opened Oct 28. The 31 days end today, Nov 2.
	credits.daily_usd[25], credits.daily_usd[26], credits.daily_usd[28] = 90, 9, -4.5
	credits.cycle_start = "2026-10-29T00:00:00Z"
	local h = history.empty()
	t.truthy(history.record(h, payload, util.parse_iso(payload.generated_at) :: number))
	local claude = find_key(render(payload, "overview", false, nil, h).main, "claude")
	t.eq({ find_key(claude, "daily"), find_key(find_key(claude, "spend"), "days") }, {}, "a day's spend shows once")
	local plot = find_key(find_key(claude, "trend"), "plot")
	t.eq(plot.p.role, "ai-limits.daily")
	t.eq(find_key(plot, "chart").p.series[3].label, "API spend", "its chip in the legend")
	local bars = {}
	for index, column in find_key(plot, "days").c do
		local spent = find_key(column, "spent")
		bars[index] = if spent ~= nil then { spent.c[1].p.min.h, spent.c[1].p.tone or "" } else {}
	end
	t.eq(bars, {
		{ 0.5, "muted" }, -- $9, before the cycle
		{ 0, "" },
		{ 0.25, "warning" }, -- a $4.50 refund
		{ 0, "" },
		{ 1, "" }, -- $18, the week's most; $90 was before the week
		{ 10 / 18, "" },
		{},
		{},
	}, "none for the days ahead")

	credits.daily_usd = table.create(31, 0)
	local idle = find_key(render(payload, "overview", false, nil, h).main, "claude")
	t.eq(find_key(find_key(idle, "days"), "spent").c[1].p.min.h, 0, "a week without costs keeps its days")

	credits.state = "timeout"
	local kept = find_key(render(payload, "overview", false, nil, h).main, "claude")
	t.eq(#find_key(find_key(kept, "trend"), "chart").p.series, 2, "a last reading has no days")
end)

t.test("view: API spend stays per account, never summed", function()
	local payload = golden()
	-- Two accounts with keys of one organization report the same total.
	payload.accounts[2].credits = deep_copy(payload.accounts[1].credits)
	local out = render(payload, "overview")
	local stats = find_key(out.main, "stats")
	local labels = {}
	for _, item in stats.p.items do
		table.insert(labels, item.label)
	end
	t.eq(labels, { "Tightest limit", "Next reset", "OpenRouter" }, "no spend tile")
	t.falsy(contains(stats, "$58.00") or contains(stats, "spend"), "the strip names no spend")
	t.eq(hrefs(stats), {}, "and links no balance")
	for _, key in { "claude", "claude-work" } do
		local spend = find_key(find_key(out.main, key), "spend")
		t.eq(find_key(spend, "value").p.spans, { { t = "$58.00", s = "mono" } }, key)
	end
	for _, total in { "$116.00", "$295.00", "$353.00" } do
		t.falsy(contains(out, total), "no sum across accounts: " .. total)
	end
	for _, account in payload.accounts do
		if type(account.credits) == "table" then
			account.credits = { state = "not-configured", provider = account.credits.provider }
		end
	end
	t.eq(#find_key(render(payload, "overview").main, "stats").p.items, 3, "the strip is the same without spend")
end)

t.test("view: OpenRouter shows before its key is stored, unless turned off", function()
	local payload = golden()
	payload.balances = {}
	local out = render(payload, "overview")
	local tile = find_key(out.main, "stats").p.items[3]
	t.eq(tile.label, "OpenRouter")
	t.eq(tile.value, "—")
	t.eq(tile.title, "not configured\n" .. format.text.hint.openrouter_key_missing)
	local card = find_key(out.main, "openrouter")
	t.eq(card.k, "card")
	t.truthy(contains(card, format.text.hint.openrouter_key_missing), "the card says how to store the key")
	local tabs = find_key(out.main, "tabs")
	t.eq(tabs.p.items[2].label[2].t, "5", "a key not stored yet needs no attention")
	local rows = find_key(render(payload, "details").main, "sources").p.rows
	t.eq(rows[12].id, "openrouter")
	t.eq(rows[12].cells.state.text, "not configured")

	local off = render(payload, "overview", false, false)
	t.eq(find_key(off.main, "openrouter"), nil, "openrouter = false hides the card")
	t.eq(#find_key(off.main, "stats").p.items, 2, "and the tile")
	t.eq(#find_key(render(payload, "details", false, false).main, "sources").p.rows, 12, "and the Details row")

	local h = history.empty()
	h.balances.openrouter = { { t = fmt(payload).now, v = 9.6 } }
	local unconfigured = find_key(render(payload, "overview", false, nil, h).main, "openrouter")
	t.eq(find_key(unconfigured, "chart"), nil, "past readings alone don't show a chart for an unconfigured balance")
end)

t.test("subscription labels: the plan remains visible alongside a limits warning", function()
	local payload = golden()
	payload.accounts[2].plan = "Ultra (20×)"
	local out = render(payload, "overview")
	local work = find_key(out.main, "claude-work")
	t.eq(work.p["end"], (id_of(out.main, "claude-work") :: string) .. ".badges")
	t.eq(find_key(work, "plan").p.text, "Ultra (20×)")
	t.eq(find_key(work, "status").p.text, "not configured")
	local details_card = find_key(details(payload, "claude-work:limits").main, "detail")
	t.truthy(contains(details_card, "Ultra (20×)"))
	local widget = widgets.view(payload, "claude-work", fmt(payload))
	t.eq(widget.card[1], { label = "Plan", text = "Ultra (20×)" })
	t.eq(widget.text, "Work · not configured")
end)

t.test("widgets: ring view of each golden account", function()
	local payload = golden()
	local f = fmt(payload)
	local main = widgets.view(payload, "claude", f)
	t.eq(main.text, "Main 11%")
	t.eq(main.value, 0.11)
	t.eq(main.tone, "error")
	t.eq(main.command, "plugin.ai-limits.toggle")
	t.eq(main.title, "Anthropic · Main: Week, 11% left, resets Wed 17:59")
	local codex = widgets.view(payload, "codex", f)
	t.eq(codex.text, "Main 78%")
	t.eq(codex.tone, "accent")
	local work = widgets.view(payload, "claude-work", f)
	t.eq(work.text, "Work · not configured")
	t.eq(work.tone, "warn")
	t.eq(work.value, nil)
	local ent = widgets.view(payload, "claude-ent", f)
	t.eq(ent.text, "Enterprise · working")
	local alt = widgets.view(payload, "claude-alt", f)
	t.eq(alt.text, "Alt · error")
	t.eq(alt.tone, "error", "malformed snapshot")
	t.eq(widgets.view(payload, "broken", f), nil, "invalid accounts get no widget")
	t.eq(widgets.view(payload, "missing", f), nil)
	payload.accounts[1].limits = { windows = {} }
	local unread = widgets.view(payload, "claude", f)
	t.eq(unread.text, "Main —")
	t.eq(unread.tone, "muted")
	payload.accounts[1].limits = { state = "ok", windows = { { kind = "week", remaining_pct = 26.5 } } }
	t.eq(widgets.view(payload, "claude", f).text, "Main 27%", "R11")
end)

t.test("widgets: hover card rows", function()
	local payload = with_scoped_week()
	local f = fmt(payload)
	local card = widgets.view(payload, "claude", f).card
	t.eq(card[1], { label = "5-hour session", text = "no session", tone = "muted" })
	t.eq(card[2], { label = "Week", text = "11% left · resets Wed 17:59", tone = "error" })
	t.eq(card[3], { label = "Week · Model A", text = "99% left · resets Wed 17:59" }, "a healthy window is not colored")
	t.eq(card[4], { label = "API spend", text = "$58.00 · organization total since Oct 10" }, "an amount, not a share")
	t.eq(card[5], { label = "Claude Console", text = "View API balance", href = CLAUDE_BILLING })
	t.eq(card[6], {
		id = "refresh",
		label = "Updated",
		text = "0 s ago",
		actions = { { id = "refresh", label = "Refresh" } },
	})
	t.eq(#card, 6)
	local work = widgets.view(payload, "claude-work", f).card
	t.eq(work[1], { label = "API spend", text = "no credentials", tone = "warn" }, "the state, short enough to fit")
	t.eq(work[2], { label = "Claude Console", text = "View API balance", href = CLAUDE_BILLING })
	t.eq(work[3], { label = "Status", text = "not configured", tone = "warn" })
	t.eq(work[4].id, "refresh")
	local ent = widgets.view(payload, "claude-ent", f).card
	t.eq(#ent, 2, "spend that is not set up and ok limits add no rows")
	t.eq(ent[1], { label = "Claude Console", text = "View API balance", href = CLAUDE_BILLING }, "the link stays")
	local codex = widgets.view(payload, "codex", f).card
	t.eq(codex[#codex - 2], { label = "API spend", text = "$237.00 · organization total since Oct 28" })
	t.eq(codex[#codex - 1], { label = "OpenAI Platform", text = "View API balance", href = OPENAI_BILLING })
end)

t.test("widgets: Updated follows this account's limits, not the latest attempt or another source", function()
	local payload = golden()
	local f = fmt(payload)
	local limits = payload.accounts[1].limits
	limits.fetched_at = "2026-11-02T13:42:00Z"
	payload.refreshing = true
	local main = widgets.view(payload, "claude", f).card
	t.eq(main[#main].text, "7 min ago")
	local codex = widgets.view(payload, "codex", f).card
	t.eq(codex[#codex].text, "0 s ago")
	local work = widgets.view(payload, "claude-work", f).card
	t.eq(work[#work].text, "not read yet", "an attempt alone is not a reading")
end)

t.test("freshness: Claude five-hour status on the panel, Details and widget", function()
	for _, reading in { "ok", "error" } do
		for _, age in { 299, 300 } do
			for _, until_reset in { 1800, 0 } do
				local payload = golden()
				local now = fmt(payload).now
				local account = payload.accounts[1]
				local limits = account.limits
				account.label = "Synergy"
				limits.state = reading
				limits.reason = if reading == "error" then "network" else nil
				limits.fetched_at = util.iso_utc(now - age)
				limits.attempted_at = util.iso_utc(now)
				local reset_at = util.iso_utc(now + until_reset)
				limits.windows = { { kind = "session", used_pct = 78, remaining_pct = 22, reset_at = reset_at } }
				if reading == "ok" then
					payload.summary.tightest = {
						account_id = account.id, vendor = "claude", label = account.label,
						kind = "session", remaining_pct = 22, reset_at = reset_at,
					}
					payload.summary.next_reset = payload.summary.tightest
				else
					payload.summary.tightest, payload.summary.next_reset = nil, nil
				end

				local case = reading .. " age=" .. tostring(age) .. " reset in " .. tostring(until_reset)
				local live = reading == "ok" and age == 299 and until_reset > 0
				local old = reading == "ok" and age == 300
				local f = fmt(payload)
				local out = render(payload, "overview")
				local card = find_key(out.main, "claude")
				local gauge = find_key(card, "w1")
				t.eq(gauge ~= nil, live, case)
				t.falsy(contains(card, "Last reading: 22% left"), case)
				t.falsy(contains(card, "stale reading"), case)
				t.eq(contains(card, "Waiting for a fresh usage reading"), reading == "ok" and not live, case)
				local tiles = find_key(out.main, "stats").p.items
				t.eq(contains(tiles[1].value, "22%"), live, case)
				t.eq(tiles[2].value ~= "—", live, case)
				local detail = find_key(details(payload, "claude:limits").main, "detail")
				t.eq(contains(detail, "stale reading"), old, case)
				t.eq(contains(detail, "Values are from the last successful read."), reading == "error", case)

				local widget = widgets.view(payload, "claude", f)
				t.eq(widget.value, if live then 0.22 else nil, case)
				t.eq(contains(widget.card[1], "Last reading: 22% left"), not live, case)
				local text = if live then "Synergy 22%"
					elseif old then "Synergy · stale reading"
					elseif reading == "error" then "Synergy · error"
					else "Synergy · Waiting for a fresh usage reading"
				t.eq(widget.text, text, case)
			end
		end
	end
end)

t.test("freshness: a new Claude snapshot can report zero left after an old reading", function()
	local payload = golden()
	local now = fmt(payload).now
	local limits = payload.accounts[1].limits
	limits.fetched_at = util.iso_utc(now - 300)
	local old = widgets.view(payload, "claude", fmt(payload))
	t.eq(old.card[1].text, "Last reading: no session")
	t.eq(old.value, nil)

	limits.state = "ok"
	limits.fetched_at = payload.generated_at
	limits.windows = {
		{ kind = "session", used_pct = 100, remaining_pct = 0, reset_at = util.iso_utc(now + 600) },
		limits.windows[1],
	}
	local fresh = widgets.view(payload, "claude", fmt(payload))
	t.eq(fresh.value, 0)
	t.eq(fresh.text, "Main 0%")
	t.truthy(contains(fresh.card[1], "0% left · resets"))
	local gauge = find_key(find_key(render(payload, "overview").main, "claude"), "w1")
	t.eq(find_key(gauge, "bar").p.value, 0)
end)

t.test("view: only a limits refresh animates a missing window, keeping the other window live", function()
	for _, case in {
		{ reading = false, expired = false },
		{ reading = false, expired = true },
		{ reading = true, expired = false },
		{ reading = true, expired = true },
	} do
		local payload = with_scoped_week()
		local now = fmt(payload).now
		payload.accounts[1].limits.windows[1].reset_at = util.iso_utc(now + (if case.expired then 0 else 600))
		for _, preview in { false, true } do
			local out = view.render(payload, { tab = "overview", card = "claude", preview = preview }, fmt(payload), {
				refreshing = true, -- A different account or its API spend can also be refreshing.
				refreshing_limits = if case.reading then { claude = true } else { codex = true },
			})
			local card = find_key(out.main, "claude")
			local indicator = find_key(card, "reading")
			t.eq(find_key(card, "w1") ~= nil, not case.expired, "an expired Claude window is never shown as current")
			t.eq(find_key(find_key(card, "w2"), "bar").p.value, 0.99, "the current window stays visible")
			t.eq(indicator ~= nil, case.expired and case.reading)
			if indicator ~= nil then
				t.eq(indicator.k, "spinner")
				t.eq(indicator.p.style, "dots")
				t.truthy(contains(indicator, "Reading usage limits…"))
			end
		end
	end
end)

t.test("view: a card whose limits all reset animates while reading and stops afterward", function()
	local payload = golden()
	payload.accounts[1].limits.windows[1].reset_at = payload.generated_at
	local state = { tab = "overview" }
	local refreshing = view.render(payload, state, fmt(payload), { refreshing = true, refreshing_limits = { claude = true } })
	local busy_card = find_key(refreshing.main, "claude")
	t.eq(find_key(busy_card, "reading").k, "spinner")
	t.falsy(contains(busy_card, "Waiting for a fresh usage reading"))
	local idle = view.render(payload, state, fmt(payload), { refreshing = false })
	local idle_card = find_key(idle.main, "claude")
	t.eq(find_key(idle_card, "reading"), nil)
	t.truthy(contains(idle_card, "Waiting for a fresh usage reading"))
	t.eq(find_key(idle.main, "refresh").p.busy, false)
end)

t.test("freshness: a reset at render time leaves the remaining live window usable", function()
	local payload = with_scoped_week()
	local limits = payload.accounts[1].limits
	limits.windows[1].reset_at = "2026-11-02T13:50:00Z"
	payload.summary.tightest.reset_at = limits.windows[1].reset_at
	payload.summary.next_reset.reset_at = limits.windows[1].reset_at
	local built_at = fmt(payload).now
	local h = history.empty()
	history.record(h, payload, built_at)
	local f = format.new(built_at + 60, utc)

	local out = view.render(payload, { tab = "overview" }, f, { refreshing = false, history = h })
	local account = find_key(out.main, "claude")
	t.eq(find_key(account, "w1"), nil, "only show Claude windows that haven't reset")
	t.eq(find_key(account, "trend"), nil, "do not extend the expired primary window's history")
	t.eq(find_key(find_key(account, "w2"), "bar").p.value, 0.99)
	t.falsy(contains(account, "Waiting for a fresh usage reading"))
	local stats = find_key(out.main, "stats").p.items
	t.eq(stats[1].value, "—", "a cached summary cannot make an expired limit live")
	t.eq(stats[2].value, "—", "a cached reset cannot become a zero countdown")

	local widget = widgets.view(payload, "claude", f)
	t.eq(widget.value, 0.99)
	t.eq(widget.text, "Main 99%")
	t.eq(widget.card[2], { label = "Week", text = "Last reading: 11% left · Reset at: 13:50", tone = "muted" })
	t.eq(widget.card[3].text, "99% left · resets Wed 17:59")
end)

t.test("freshness: elapsed windows and credit cycles are historical only", function()
	local payload = with_scoped_week()
	local account = payload.accounts[1]
	account.limits.windows[1].reset_at = payload.generated_at
	account.limits.windows[2].reset_at = "2026-11-02T13:48:00Z"
	account.credits.cycle_end = payload.generated_at

	local f = fmt(payload)
	local out = render(payload, "overview")
	local card = find_key(out.main, "claude")
	t.truthy(contains(card, "Waiting for a fresh usage reading"))
	t.eq(find_key(find_key(card, "w2"), "bar"), nil)
	local spend = find_key(card, "spend")
	t.eq(find_key(spend, "value").p.spans, { { t = "Last reading: $58.00", s = "mono muted" } })
	t.eq(find_key(spend, "period").p.spans, { { t = "organization total Oct 10 – Nov 2 · cycle ended", s = "muted" } })
	t.eq(find_key(spend, "bar"), nil)
	t.falsy(contains(card, "in 0 min"))

	local widget = widgets.view(payload, "claude", f)
	t.eq(widget.value, nil)
	t.eq(widget.tone, "muted")
	t.truthy(contains(widget.text, "Waiting for a fresh usage reading"))
	t.eq(widget.card[4], {
		label = "API spend",
		text = "Last reading: $58.00 · organization total Oct 10 – Nov 2 · cycle ended",
		tone = "muted",
	})
	local credit_details = find_key(details(payload, "claude:credits").main, "detail")
	t.eq(find_key(credit_details, "facts").p.items[5], { "Spent", { { t = "Last reading: $58.00", s = "mono" } } })
	t.eq(
		find_key(credit_details, "freshness").p.spans,
		{ { t = "This reading is from the reporting cycle that ended Nov 2.", s = "muted" } }
	)
end)

t.test("freshness: failed reads keep historical numbers without meters or projections", function()
	local payload = with_scoped_week()
	local f = fmt(payload)
	local h = history.empty()
	history.record(h, payload, f.now)
	h.balances.openrouter = { { t = f.now - 2 * 86400, v = 12 }, { t = f.now, v = 9.6 } }
	local account = payload.accounts[1]
	account.limits.state, account.limits.reason = "error", "network"
	account.limits.fetched_at = "2026-11-02T13:42:00Z"
	account.credits.state = "timeout"
	account.credits.spent_usd = 0
	payload.balances[1].state, payload.balances[1].reason = "error", "network"

	local out = render(payload, "overview", false, nil, h)
	local card = find_key(out.main, "claude")
	t.falsy(contains(card, "Last reading: 11% left"))
	t.truthy(contains(card, "network error"))
	t.eq(find_key(card, "bar"), nil)
	t.eq(find_key(card, "countdown"), nil)
	t.eq(find_key(card, "trend"), nil)
	t.eq(find_key(card, "reset-details"), nil)
	local spend = find_key(card, "spend")
	t.eq(find_key(spend, "value").p.spans, { { t = "Last reading: $0.00", s = "mono muted" } }, "a kept zero")
	t.eq(find_key(card, "spend-status").p.spans, { { t = "timed out", s = "warning" } })
	t.eq(find_key(card, "spend-hint").p.spans, { { t = format.text.hint.timeout, s = "muted" } })
	local balance = find_key(out.main, "openrouter")
	t.truthy(contains(balance, "Last reading: $9.60"))
	t.eq(find_key(balance, "trend"), nil)
	t.eq(find_key(balance, "spend"), nil)

	local widget = widgets.view(payload, "claude", f)
	t.eq(widget.text, "Main · error")
	t.eq(widget.value, nil)
	t.eq(widget.card[1], { label = "Week", text = "Last reading: 11% left · Reset at: Wed 17:59", tone = "muted" })
	t.eq(widget.card[3], {
		label = "API spend",
		text = "Last reading: $0.00 · organization total since Oct 10 · timed out",
		tone = "muted",
	})
	t.eq(widget.card[4].href, CLAUDE_BILLING, "a failed read keeps the link")
	t.eq(widget.card[#widget.card].text, "7 min ago")
	local detail = find_key(details(payload, "claude:limits").main, "detail")
	t.truthy(contains(detail, "Values are from the last successful read."))
	t.truthy(contains(detail, "Last try"))
end)

t.test("widgets: the card keeps 32 rows, Refresh last, texts cut at 200", function()
	local payload = golden()
	local f = fmt(payload)
	local windows = {}
	for i = 1, 40 do
		table.insert(windows, { kind = "window", seconds = 3600 * i, model = string.rep("é", 300), remaining_pct = 50 })
	end
	payload.accounts[1].limits.windows = windows
	local card = widgets.view(payload, "claude", f).card
	t.eq(#card, 32)
	t.eq(card[32].id, "refresh")
	t.eq(card[31].href, CLAUDE_BILLING, "the balance link keeps its row")
	t.eq(card[30].label, "API spend")
	t.eq(card[29].text, "… 13 more windows: open the panel")
	t.eq(card[1].label, "5-hour session")
	for i, row in card do
		t.truthy((utf8.len(row.text) or 0) <= 200, "text " .. i)
		t.truthy(row.label == nil or (utf8.len(row.label) or 0) <= 200, "label " .. i)
	end
	payload.accounts[1].limits.windows = { table.unpack(windows, 1, 28) }
	card = widgets.view(payload, "claude", f).card
	t.eq(#card, 32, "28 windows fit exactly")
	t.eq(card[29].label ~= nil and string.sub(card[29].label, 1, 11), "28 h window", "the 28th window takes the last slot")
end)

t.test("view: every valid account links its own provider's API balance page", function()
	local payload = golden()
	local f = fmt(payload)
	local expected = {
		claude = CLAUDE_BILLING,
		["claude-work"] = CLAUDE_BILLING,
		["claude-ent"] = CLAUDE_BILLING,
		["claude-alt"] = CLAUDE_BILLING,
		codex = OPENAI_BILLING,
	}
	local out = render(payload, "overview")
	for key, url in expected do
		local site = if url == CLAUDE_BILLING then "Claude Console" else "OpenAI Platform"
		local card = find_key(out.main, key)
		local link = find_key(card, "balance-link")
		t.eq(link.p.spans, { { t = "View API balance", href = url } }, key)
		t.eq(link.p.title, "Opens " .. site .. " billing", key)
		t.eq(hrefs(card), { url }, key .. ": one link, its own")
		local rows = {}
		for _, row in widgets.view(payload, key, f).card do
			if row.href ~= nil then
				table.insert(rows, row)
			end
		end
		t.eq(rows, { { label = site, text = "View API balance", href = url } }, key .. " widget")
	end
	t.eq(hrefs(find_key(out.main, "broken")), {}, "an invalid account has no provider to link")
	t.eq(hrefs(find_key(out.main, "openrouter")), {}, "OpenRouter shows its balance itself")
	t.eq(#hrefs(out), 5, "one link per valid account, accounts of one provider included")

	-- Labels, key names and Keychain items never reach a link.
	local surfaces = {}
	for _, account in payload.accounts do
		if type(account.credits) == "table" then
			account.label = "org-0123"
			account.credits.key_name = "AI_LIMITS_PRIVATE_KEY"
			account.credits.key_service = "api/private-item"
			table.insert(surfaces, widgets.view(payload, account.id, f))
			table.insert(surfaces, details(payload, account.id .. ":credits"))
		end
	end
	table.insert(surfaces, render(payload, "overview"))
	local targets = hrefs(surfaces)
	t.eq(#targets, 15, "panel, widget and Details of each valid account")
	for _, url in targets do
		t.truthy(url == CLAUDE_BILLING or url == OPENAI_BILLING, url)
	end
end)

t.test("view: failed API spend reads say so, keep the link and have no meter", function()
	local payload = golden()
	local f = fmt(payload)
	local work = find_key(find_key(render(payload, "overview").main, "claude-work"), "api")
	t.eq(find_key(work, "value").p.spans, { { t = "no credentials", s = "warning" } })
	t.eq(find_key(work, "period"), nil, "no reading, no cycle")
	t.eq(find_key(work, "spend-hint").p.spans, {
		{ t = 'Store AI_LIMITS_WORK_ADMIN_KEY: run "AI Limits: Store API key…" in the palette.', s = "muted" },
	})
	t.eq(hrefs(work), { CLAUDE_BILLING })

	payload.accounts[1].credits = {
		state = "error",
		reason = "key-rejected",
		http_status = 401,
		attempted_at = payload.generated_at,
		provider = "anthropic",
		key_name = "AI_LIMITS_ANTHROPIC_ADMIN_KEY",
		cycle_start = "2026-10-10T00:00:00Z",
		cycle_end = "2026-11-10T00:00:00Z",
	}
	local rejected = find_key(find_key(render(payload, "overview").main, "claude"), "api")
	t.eq(find_key(rejected, "value").p.spans, { { t = "error", s = "error" } })
	t.falsy(contains(rejected, "$"), "no amount before a reading")
	t.eq(find_key(rejected, "spend-status"), nil, "the value already names the state")
	t.eq(find_key(rejected, "spend-hint").p.spans, {
		{ t = "Key rejected (HTTP 401). Store an Anthropic Admin API key; a regular API key can't read costs.", s = "muted" },
	})
	t.eq(find_key(rejected, "bar"), nil)
	t.eq(hrefs(rejected), { CLAUDE_BILLING })
	t.eq(widgets.view(payload, "claude", f).card[3], { label = "API spend", text = "error", tone = "error" })

	-- A failed refresh after the cycle ended keeps the old cycle's total.
	payload.accounts[1].credits = deep_copy(golden().accounts[1].credits)
	payload.accounts[1].credits.state = "timeout"
	payload.accounts[1].credits.cycle_end = payload.generated_at
	local kept = find_key(find_key(render(payload, "overview").main, "claude"), "api")
	t.eq(find_key(kept, "value").p.spans, { { t = "Last reading: $58.00", s = "mono muted" } })
	t.eq(find_key(kept, "period").p.spans, { { t = "organization total Oct 10 – Nov 2 · cycle ended", s = "muted" } })
	t.eq(find_key(kept, "spend-status").p.spans, { { t = "timed out", s = "warning" } })
	t.eq(widgets.view(payload, "claude", f).card[3], {
		label = "API spend",
		text = "Last reading: $58.00 · organization total Oct 10 – Nov 2 · cycle ended · timed out",
		tone = "muted",
	})
end)

t.test("view: unusable spend settings keep the account's limits and say what to fix", function()
	local payload = golden()
	local f = fmt(payload)
	local old_card = find_key(render(payload, "overview").main, "claude")
	local old_widget = widgets.view(payload, "claude", f)
	t.truthy(find_key(old_card, "w1"), "the card has a limits gauge to keep")
	local hints = {
		["invalid-config"] = 'Invalid spend setting (credits.cycle_day). Fix it with "AI Limits: Edit settings".',
		["key-conflict"] = format.text.hint.key_conflict("this Admin key"),
	}
	for reason, hint in hints do
		payload.accounts[1].credits = {
			state = "error",
			reason = reason,
			field = if reason == "key-conflict" then "credits.admin_key" else "credits.cycle_day",
			provider = "anthropic",
		}
		local card = find_key(render(payload, "overview").main, "claude")
		local api = find_key(card, "api")
		t.eq(find_key(api, "value").p.spans, { { t = "error", s = "error" } }, reason)
		t.eq(find_key(api, "spend-hint").p.spans, { { t = hint, s = "muted" } }, reason)
		t.falsy(contains(api, "$") or contains(api, "organization total"), reason .. ": no reading, no cycle")
		t.eq(hrefs(api), { CLAUDE_BILLING }, reason)
		t.eq(card.p.icon, old_card.p.icon, reason .. ": still a valid account")
		t.eq(find_key(card, "w1"), find_key(old_card, "w1"), reason .. ": the limits are unchanged")

		local widget = widgets.view(payload, "claude", f)
		t.eq(widget.card[3], { label = "API spend", text = "error", tone = "error" }, reason)
		widget.card[3], old_widget.card[3] = nil, nil
		t.eq(widget, old_widget, reason .. ": the widget keeps the limits")

		local detail = find_key(details(payload, "claude:credits").main, "detail")
		t.eq(find_key(detail, "status").p, { key = "status", text = "error", tone = "error" }, reason)
		t.eq(find_key(detail, "facts").p.items[1], { "Reads", "Plugin settings (config.json)" }, reason)
		t.eq(#find_key(detail, "facts").p.items, 2, reason .. ": no read or retry times")
		t.eq(hrefs(detail), { CLAUDE_BILLING }, reason)
		t.eq(find_key(detail, "edit").p.actions, { click = "settings" }, reason)
		t.eq(find_key(detail, "hint").p.spans, { { t = hint, s = "warning" } }, reason)
		t.falsy(contains(detail, "AI_LIMITS_") or contains(detail, "$"), reason .. ": no key name, no amount")
	end
end)

t.test("view: the API block stays apart from Codex subscription credits", function()
	local payload = golden()
	payload.accounts[5].limits.codex_credits = { balance = 12, unlimited = false }
	local card = find_key(render(payload, "overview").main, "codex")
	local function index(key: string): number
		return table.find(card.c, find_key(card, key)) or 0
	end
	t.truthy(
		index("codex-credits") > 0 and index("codex-credits") < index("banked") and index("banked") < index("api"),
		"subscription facts first, then the API block"
	)
	t.eq(find_key(card, "codex-credits").p.spans, { { t = "Codex credits: 12", s = "muted" } })
	local api = find_key(card, "api")
	t.falsy(contains(api, "Codex credits") or contains(api, "banked"), "nothing of the subscription in it")
	t.eq(find_key(api, "value").p.spans, { { t = "$237.00", s = "mono" } })
	t.eq(find_key(api, "period").p.spans, { { t = "organization total since Oct 28", s = "muted" } })
	t.eq(find_key(api, "balance-link").p.spans, { { t = "View API balance", href = OPENAI_BILLING } })
	t.eq(find_key(card, "plan").p.text, "Pro 200", "the plan keeps its badge")
end)
