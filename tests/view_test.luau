-- lib/view.luau and lib/widgets.luau on Hermes' golden payload, with a stub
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

local function utc(ts: number): { [string]: any }
	return os.date("!*t", ts) :: any
end

local function golden(): any
	return serde.decode("json", fs.readFile("tests/fixtures/payload_full.json"))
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
		"updated 0 s ago",
		"Tightest limit",
		"11%",
		"Claude · Main · Week",
		"≈ $142.00",
		"of $400.00",
		"Claude $142.00 · Codex $0.00",
		"$9.60",
		"Next reset",
		"in 2 d 4 h",
		"Wed 17:59 · Claude · Week",
		"5 accounts · 2 providers",
		"no session",
		"11% left",
		"resets Wed 17:59 · in 2 d 4 h",
		"runs out in ~14 h",
		"~99% left at reset",
		"runs out in ~3 d 20 h",
		"≈ $142.00 of $200.00",
		"expires Nov 10 · in 7 d 10 h",
		"$0 left, further spend uses purchased credits",
		"No usage windows reported for this login.",
		"2 resets banked",
		"Extra usage: 0 EUR of 10 EUR",
		"Invalid account entry (vendor).",
	} do
		t.truthy(contains(out.main, text), text)
	end
	t.falsy(contains(out, "/Users/"), "no paths")
	t.falsy(contains(out, "/home/"), "no paths")
	local tabs = find_key(out.main, "tabs")
	t.eq(tabs.k, "tabs")
	t.eq(tabs.p.active, "overview")
	local stats = find_key(out.main, "stats")
	t.eq(stats.k, "stats")
	t.eq(stats.p.role, "ai-limits.stats")
	t.eq(#stats.p.items, 4)
	t.eq(stats.p.items[2], { label = "Next reset", value = "in 2 d 4 h", sub = "Wed 17:59 · Claude · Week" })
	t.eq(stats.p.items[4].label, "OpenRouter")
	t.eq(stats.p.items[4].value, "$9.60")
	t.eq(find_key(out.main, "view").k, "col")
	t.eq(out.dock.k, "col", "dock root is a container")
	t.truthy(contains(out.dock, "views") and contains(out.dock, "refresh") and contains(out.dock, "close"), "legend")
	local broken = find_key(out.main, "broken")
	t.eq(broken.p.icon, "warn")
	t.eq(find_key(out.main, "claude").p.icon, "provider-anthropic")
	t.eq(find_key(out.main, "claude").p.meta, "Max 20x")
	t.eq(find_key(out.main, "codex").p.icon, "provider-openai")
	local balance = find_key(out.main, "openrouter")
	t.eq(balance.k, "card", "the balance is a card among the accounts")
	t.eq(balance.p.icon, "provider:openrouter")
	t.eq(balance.p.meta, "pay-as-you-go")
	t.truthy(contains(balance, "$9.60"), "the amount")
	t.falsy(contains(find_key(out.main, "claude-ent"), "API credits"), "credits that are not configured stay off the card")
	t.falsy(contains(out.main, "Response also had"), "response extras are a Details hint")
	t.eq(tabs.p.items[2].label, { { t = "Details " }, { t = "5", s = "warning" } }, "attention count")
	local refresh = find_key(out.main, "refresh")
	t.eq(refresh.p.actions, { click = "refresh" })
	t.eq(refresh.p.keys, { "r" })
	t.falsy(refresh.p.busy, "not busy")
	t.eq(find_key(out.main, "trend"), nil, "no history: no trend chart")
end)

t.test("view: a bar's tick marks even pace and its caption where the pace leads", function()
	local out = render(golden(), "overview")
	local claude = find_key(out.main, "claude")
	local week = find_key(claude, "w1")
	local bar = find_key(week, "bar")
	t.eq(bar.p.value, 0.11)
	t.eq(bar.p.tone, "error")
	t.eq(#bar.p.marks, 1)
	-- 4 d 19 h 50 min of the week gone: even use leaves 31% by now.
	t.truthy(math.abs(bar.p.marks[1].at - (1 - 417000 / 604800)) < 1e-9, "the tick at the time still to come")
	t.eq(bar.p.marks[1].title, "Even pace: 31% left by now")
	t.eq(find_key(week, "due").p.spans, {
		{ t = "resets Wed 17:59 · in 2 d 4 h", s = "muted" },
		{ t = " · ", s = "muted" },
		{ t = "runs out in ~14 h", s = "warning" },
	})
	t.eq(find_key(find_key(claude, "w2"), "due").p.spans, {
		{ t = "resets Wed 17:59 · in 2 d 4 h", s = "muted" },
		{ t = " · ~99% left at reset", s = "muted" },
	})
	local credits = find_key(find_key(claude, "credits"), "bar")
	t.eq(credits.p.marks[1].title, "Even pace: 24% left by now", "the credit cycle's tick")
	t.eq(find_key(find_key(claude, "session"), "bar"), nil, "no session: no bar and no tick")
end)

t.test("view: the trend of each account's main window", function()
	local payload = golden()
	local now = util.parse_iso(payload.generated_at) :: number
	local h = history.empty()
	t.truthy(history.record(h, payload, now), "the golden readings")
	local out = render(payload, "overview", false, nil, h)
	local claude = find_key(out.main, "claude")
	local trend = find_key(claude, "trend")
	t.eq(trend.k, "col")
	t.eq(find_key(trend, "since").p.spans, { { t = "Week since Wed 17:59", s = "muted" } })
	local chart = find_key(trend, "chart")
	t.eq(chart.k, "chart")
	t.eq(chart.p.role, "ai-limits.trend")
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
	t.eq(left.values[59].title, "Mon 13:59 · 11% left · even pace 31%")
	t.eq(left.values[58].value, nil, "before the first reading")
	t.eq(left.values[60].value, nil, "ahead of now")
	t.eq(left.values[60].title, "Mon 15:59 · even pace 30%")
	t.truthy(find_key(find_key(out.main, "codex"), "trend") ~= nil, "codex has its week")
	t.eq(find_key(find_key(out.main, "claude-ent"), "trend"), nil, "no window, no trend")
	t.eq(find_key(find_key(out.main, "claude-work"), "trend"), nil, "an expired login has no reading")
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
	t.eq(find_key(card, "spend").p.spans, { { t = "$2.40 spent in 2 d · lasts ~8 d at this rate", s = "muted" } })
	h.balances.openrouter = { { t = now - 7200, v = 12 }, { t = now, v = 9.6 } }
	card = find_key(render(payload, "overview", false, nil, h).main, "openrouter")
	t.eq(find_key(card, "spend").p.spans, { { t = "$2.40 spent in 2 h", s = "muted" } }, "under a day: no projection")
	t.eq(find_key(render(payload, "overview").main, "openrouter").c[2], nil, "no history: the figure alone")
end)

t.test("view: details lists every source with states and hints", function()
	local out = render(golden(), "details")
	local tbl = find_key(out.main, "sources")
	t.eq(tbl.k, "table")
	t.eq(#tbl.p.rows, 14, "6 accounts × 2, a balance and a config issue")
	t.eq(tbl.p.rows[1].id, "claude:limits")
	t.eq(tbl.p.rows[1].cells[1], { text = "Anthropic · Main — limits", icon = "provider-anthropic" })
	t.eq(tbl.p.rows[1].cells[3].dot, "muted")
	t.eq(tbl.p.rows[14].id, "config:intervals.costs")
	for _, text in {
		"Where each number comes from",
		"token expired",
		"HTTP 429",
		'Store AI_LIMITS_WORK_ADMIN_KEY: run "AI Limits: Store API key…" in the palette.',
		"Invalid account entry (vendor).",
		"Plugin settings (config.json)",
		"Settings — intervals.costs",
		"Claude OAuth usage endpoint · login from macOS Keychain",
		"ChatGPT backend wham/usage · login from auth.json",
		"OpenRouter /api/v1/credits (key AI_LIMITS_OPENROUTER_KEY)",
		"Response also had: seven_day_cobalt",
	} do
		t.truthy(contains(out.main, text), text)
	end
	t.eq(find_key(out.main, "tabs").p.active, "details")
	t.falsy(contains(out, "/Users/"), "no paths")
	local hints = find_key(out.main, "hints")
	t.eq(hints.k, "kv")
	t.eq(hints.p.items[1], { "Anthropic · Main — limits", format.text.hint.no_session .. " Response also had: seven_day_cobalt" })
end)

t.test("view: loading, empty and settings states", function()
	local payload = golden()
	payload.updated_at = nil
	local loading = render(payload, "overview", true)
	local shimmer = find_key(loading.main, "view")
	t.eq(shimmer.k, "shimmer")
	t.eq(shimmer.p.text, "Reading AI limits…")
	t.truthy(contains(loading.main, "Refreshing"), "busy badge")
	t.eq(find_key(loading.main, "refresh").p.busy, true)
	t.eq(find_key(render(payload, "details", true).main, "view").k, "shimmer")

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

	local details = render(empty, "details")
	t.eq(find_key(details.main, "view").k, "col", "details always renders")
	t.truthy(contains(details.main, "Settings — config.json"), "config row")

	empty.config_issues = { { field = "kv.json", reason = "storage-error" } }
	local storage = render(empty, "details")
	t.truthy(contains(storage.main, "Storage — kv.json"), "storage row")
	t.truthy(contains(storage.main, "Plugin storage (kv.json)"), "storage source")
	t.truthy(contains(storage.main, format.text.hint.storage_error), "storage hint")
end)

t.test("view: duplicate ids, a zero grant and odd values render", function()
	local payload = golden()
	local twin = deep_copy(payload.accounts[1])
	twin.label = "Twin"
	table.insert(payload.accounts, twin)
	payload.accounts[1].credits.grant_usd = 0
	payload.accounts[1].limits.windows[1].remaining_pct = 26.5
	local out = render(payload, "overview")
	t.truthy(find_key(out.main, "claude_2") ~= nil, "second claude card keyed apart")
	t.truthy(contains(out.main, "27% left"), "R11 whole percent")
	local credits = find_key(find_key(out.main, "claude"), "credits")
	t.eq(find_key(credits, "bar"), nil, "no bar without a positive grant")
	t.truthy(contains(credits, "≈ $142.00 of $0.00"), "amounts still shown")
	render(payload, "details")
end)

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

-- Each grid row as its card keys, a pair in brackets: "[a b] [c d]".
local function grid_rows(out: any): { string }
	local rows = {}
	for _, row in find_key(out.main, "view").c do
		t.eq(row.k, "row")
		t.eq(row.p.wrap, true, "rows wrap by the panel's width")
		local parts = {}
		for _, child in row.c do
			if child.k == "row" then
				t.eq(child.p.role, "ai-limits.pair")
				t.eq(child.p.wrap, true, "a pair wraps too")
				local pair = {}
				for _, card in child.c do
					table.insert(pair, card.p.key)
				end
				table.insert(parts, "[" .. table.concat(pair, " ") .. "]")
			else
				table.insert(parts, child.p.key)
			end
		end
		table.insert(rows, row.p.mark .. ": " .. table.concat(parts, " "))
	end
	return rows
end

t.test("view: the cards sit in even rows inside the centered page", function()
	local payload = golden()
	local out = render(payload, "overview")
	t.eq(find_key(out.main, "page").p.role, "ai-limits.page")
	t.eq(find_key(out.dock, "page").p.role, "ai-limits.page", "the legend lines up with the page")
	t.eq(find_key(out.main, "view").p.role, "ai-limits.cards")
	t.eq(grid_rows(out), {
		"4: [claude claude-work] [claude-ent claude-alt]",
		"3: codex broken openrouter",
	}, "seven cards: a row of four in two pairs, then three")
	t.eq(id_of(out.main, "tabs"), view_module.TABS_ID, "the block's select handler matches the tab strip's id")
	local work = find_key(out.main, "claude-work")
	t.eq(work.p["end"], (id_of(out.main, "claude-work") :: string) .. ".status", "the head's end names the badge")
	t.eq(find_key(work, "status").k, "badge")
	t.eq(find_key(work, "status").p.text, "token expired")
	t.eq(find_key(out.main, "claude").p["end"], nil, "a working account has no badge")

	payload.accounts = { payload.accounts[1], payload.accounts[2], payload.accounts[5] }
	t.eq(grid_rows(render(payload, "overview")), { "4: [claude claude-work] [codex openrouter]" }, "the user's four cards")
	for n, sizes in {
		[1] = { 1 },
		[3] = { 3 },
		[5] = { 3, 2 },
		[6] = { 3, 3 },
		[8] = { 4, 4 },
		[9] = { 3, 3, 3 },
		[10] = { 4, 3, 3 },
	} do
		t.eq(view_module.row_sizes(n), sizes, tostring(n) .. " cards")
	end
end)

t.test("view: the credits tile says why there is no estimate", function()
	local payload = golden()
	payload.summary.credits = nil
	local tile = find_key(render(payload, "overview").main, "stats").p.items[3]
	t.eq(tile.label, "API credits")
	t.eq(tile.value, "—")
	t.eq(tile.sub, { { t = "1 Admin key missing", s = "warning" } })
	for _, account in payload.accounts do
		if type(account.credits) == "table" then
			account.credits.state = "not-configured"
		end
	end
	local items = find_key(render(payload, "overview").main, "stats").p.items
	t.eq(#items, 3, "no credits configured: no credits tile")
	t.eq(items[3].label, "OpenRouter")
end)

t.test("view: OpenRouter shows before its key is stored, unless turned off", function()
	local payload = golden()
	payload.balances = {}
	local out = render(payload, "overview")
	local tile = find_key(out.main, "stats").p.items[4]
	t.eq(tile.label, "OpenRouter")
	t.eq(tile.value, "—")
	t.eq(tile.sub, { { t = "not configured", s = "muted" } })
	t.eq(tile.title, format.text.hint.openrouter_key_missing)
	local card = find_key(out.main, "openrouter")
	t.eq(card.k, "card")
	t.truthy(contains(card, format.text.hint.openrouter_key_missing), "the card says how to store the key")
	local tabs = find_key(out.main, "tabs")
	t.eq(tabs.p.items[2].label[2].t, "5", "a key not stored yet needs no attention")
	local details = render(payload, "details")
	local rows = find_key(details.main, "sources").p.rows
	t.eq(rows[13].id, "openrouter")
	t.eq(rows[13].cells[3].text, "not configured")

	local off = render(payload, "overview", false, false)
	t.eq(find_key(off.main, "openrouter"), nil, "openrouter = false hides the card")
	t.eq(#find_key(off.main, "stats").p.items, 3, "and the tile")
	t.eq(#find_key(render(payload, "details", false, false).main, "sources").p.rows, 13, "and the Details row")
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
	t.eq(work.text, "Work · token expired")
	t.eq(work.tone, "error")
	t.eq(work.value, nil)
	local ent = widgets.view(payload, "claude-ent", f)
	t.eq(ent.text, "Enterprise · working")
	local alt = widgets.view(payload, "claude-alt", f)
	t.eq(alt.text, "Alt · error")
	t.eq(alt.tone, "warn", "rate limited")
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
	local payload = golden()
	local f = fmt(payload)
	local card = widgets.view(payload, "claude", f).card
	t.eq(card[1], { label = "5-hour session", text = "no session", tone = "muted" })
	t.eq(card[2], { label = "Week", text = "11% left · resets Wed 17:59", tone = "error" })
	t.eq(card[3], { label = "Week · Fable", text = "99% left · resets Wed 17:59" }, "a healthy window is not colored")
	t.eq(card[4], { label = "API credits", text = "≈ $142.00 of $200.00 · expires Nov 10" })
	t.eq(card[5], {
		id = "refresh",
		label = "Updated",
		text = "0 s ago",
		actions = { { id = "refresh", label = "Refresh" } },
	})
	t.eq(#card, 5)
	local work = widgets.view(payload, "claude-work", f).card
	t.eq(work[1], { label = "API credits", text = "no credentials", tone = "warn" }, "the state, short enough to fit")
	t.eq(work[2], { label = "Status", text = "token expired", tone = "error" })
	t.eq(work[3].id, "refresh")
	local ent = widgets.view(payload, "claude-ent", f).card
	t.eq(#ent, 1, "not-configured credits and ok limits add no rows")
	payload.refreshing = true
	t.eq(widgets.view(payload, "codex", f).card[3].text, "refreshing…")
	payload.updated_at = nil
	payload.refreshing = false
	t.eq(widgets.view(payload, "codex", f).card[3].text, "not read yet")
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
	t.eq(card[31].label, "API credits")
	t.eq(card[30].text, "… 12 more windows: open the panel")
	t.eq(card[1].label, "5-hour session")
	for i, row in card do
		t.truthy((utf8.len(row.text) or 0) <= 200, "text " .. i)
		t.truthy(row.label == nil or (utf8.len(row.label) or 0) <= 200, "label " .. i)
	end
	payload.accounts[1].limits.windows = { table.unpack(windows, 1, 29) }
	card = widgets.view(payload, "claude", f).card
	t.eq(#card, 32, "29 windows fit exactly")
	t.eq(card[30].label ~= nil and string.sub(card[30].label, 1, 11), "29 h window", "the 29th window takes the last slot")
end)
