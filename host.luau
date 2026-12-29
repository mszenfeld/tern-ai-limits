--!strict
-- AI Limits, host half (one VM per machine): the engine that polls the
-- vendors, the `panel` block opened as a glimpse, and the widget-bar widgets.

local cache = require("./lib/cache")
local config = require("./lib/config")
local deps_module = require("./lib/deps")
local engine_module = require("./lib/engine")
local format = require("./lib/format")
local history_module = require("./lib/history")
local types = require("./lib/types")
local view_module = require("./lib/view")
local view = view_module.new(tern.ui)
local widgets = require("./lib/widgets")

local deps = deps_module.real()
local DATA = tern.plugin.data
local TICK_MS = 60000
local TABS = view_module.TABS

tern.on("unload", function()
	deps_module.stop_children()
end)

-- The engine's persistence in tern.kv, whitelisted on the way in and out.
-- Failures log a fixed line and return a fixed code, never exception text.
local store: types.Store = {
	load_settings = function(): types.Settings
		return config.load(deps, DATA)
	end,
	load_cache = function(): (types.Cache?, string?)
		local ok, value = pcall(tern.kv.get, "cache")
		if not ok then
			tern.log.warn("ai-limits: cache not read")
			return nil, "kv-read-failed"
		end
		if value == nil then
			return cache.empty(), nil
		end
		return cache.safe(value), nil
	end,
	save_cache = function(c: types.Cache): string?
		if not pcall(tern.kv.set, "cache", cache.safe(c)) then
			tern.log.warn("ai-limits: cache not saved")
			return "kv-write-failed"
		end
		return nil
	end,
}

local engine = engine_module.Engine.new(deps, store)

-- The readings the trend charts draw, kept in tern.kv beside the cache and
-- checked on the way in; a failure logs a fixed line and starts empty.
local history = history_module.empty()
do
	local ok, value = pcall(tern.kv.get, "history")
	if not ok then
		tern.log.warn("ai-limits: history not read")
	elseif value ~= nil then
		history = history_module.safe(value)
	end
end

local function record_history()
	local invalidated = not engine.settings.failed and history_module.reconcile(history, engine_module.history_bindings(engine))
	-- The refresh saves the cache before publishing its final readings.
	local recorded = not engine.refreshing and history_module.record(history, engine.payload, deps.now())
	if (invalidated or recorded) and not pcall(tern.kv.set, "history", history) then
		tern.log.warn("ai-limits: history not saved")
	end
end

record_history()

-- Open panels by pane id. A block has no close hook, so a panel whose pane
-- is no longer listed is dropped on the next change.
type Panel = view_module.PanelState & { cx: BlockCx }
local panels: { [number]: Panel } = {}

local function render_panels()
	local ok, panes = pcall(tern.pane.list)
	local live: { [number]: boolean } = {}
	if ok then
		for _, pane in panes do
			live[pane.pane] = true
		end
	end
	local gone: { number } = {}
	for pane, panel in panels do
		if not ok or live[pane] then
			if panel.preview then
				panel.preview = view_module.card_target(engine.payload, engine.settings.openrouter, panel.card) == panel.card
			end
			panel.cx:render()
		else
			table.insert(gone, pane)
		end
	end
	for _, pane in gone do
		panels[pane] = nil
	end
end

engine:on_change(function()
	widgets.sync(engine, deps)
	record_history()
	pcall(tern.chrome.refresh)
	render_panels()
end)

local function refresh(mode: types.RefreshMode, account_id: string?)
	if not pcall(function()
		engine:refresh(mode, account_id)
	end) then
		tern.log.warn("ai-limits: refresh failed")
	end
end

widgets.sync(engine, deps)
deps.after(1000, function()
	refresh("due")
end)
local function tick()
	deps.after(TICK_MS, tick)
	refresh("due")
end
deps.after(TICK_MS, tick)

-- The Refresh button of a widget's hover card.
tern.on("widget_action", function(ev: WidgetActionEvent, _cx: EffectCx): boolean
	if ev.act == "refresh" then
		refresh("usage", ev.widget)
		return true
	end
	return false
end)

local function step_tab(panel: Panel, step: number)
	local at = table.find(TABS, panel.tab) or 1
	panel.tab = TABS[(at - 1 + step) % #TABS + 1]
end

-- Moves the Details selection one row up or down, stopping at either end.
local function step_source(panel: Panel, step: number)
	local ids, current = view_module.source_ids(engine.payload, engine.settings.openrouter, panel.selected)
	local at = if current ~= nil then table.find(ids, current) else nil
	if at ~= nil then
		panel.selected = ids[math.clamp(at + step, 1, #ids)]
	end
end

local function reveal_card(panel: Panel, cx: BlockCx)
	if panel.preview then
		cx:frame({ { "reveal", "main.page", "start" } })
	elseif panel.card ~= nil then
		cx:frame({ { "reveal", view_module.card_node_id(panel.card), "nearest" } })
	end
end

local function back_to_overview(panel: Panel, cx: BlockCx)
	panel.preview = false
	reveal_card(panel, cx)
end

local function edit_settings(cx: BlockCx)
	if config.ensure(deps, DATA) ~= nil then
		cx:toast("error", "Could not create config.json", "AI Limits could not write its data folder.")
	end
	cx:open(config.path(DATA))
end

local panel_block: BlockDef<Panel> = {
	font = "sans",
	init = function(cx, args, saved)
		local saved_tab = if type(saved) == "table" then saved.tab else nil
		local tab = if type(saved_tab) == "string" and table.find(TABS, saved_tab) then saved_tab else "overview"
		local selected = if type(saved) == "table" and type(saved.selected) == "string" then saved.selected else nil
		local panel: Panel = { cx = cx, tab = tab, selected = selected }
		if args[1] == "refresh" and saved == nil then
			refresh("panel")
		end
		panels[cx.pane] = panel
		return panel
	end,
	title = function(_panel)
		return format.text.title
	end,
	view = function(panel, cx)
		local opts = {
			refreshing = engine.refreshing,
			refreshing_limits = engine.refreshing_limits,
			pane_cols = cx.cols,
			columns = engine.settings.columns,
			openrouter = engine.settings.openrouter,
			history = history,
			intervals = engine.settings.intervals,
		}
		return view.render(engine.payload, panel, format.new(deps.now(), deps.localtime), opts)
	end,
	key = function(panel, key, cx)
		if key.ctrl or key.alt or key.meta then
			return false
		end
		if key.name == "escape" and panel.preview then
			back_to_overview(panel, cx)
			return true
		end
		if key.name == "escape" or key.text == "q" then
			panels[cx.pane] = nil
			cx:exit(0)
			return false
		end
		if not panel.preview and (key.name == "tab" or key.name == "[" or key.name == "]") then
			step_tab(panel, if key.shift or key.name == "[" then -1 else 1)
			return true
		end
		if key.name == "r" and not key.shift then
			refresh("usage")
			return true
		end
		if panel.tab == "overview" and not key.shift then
			if not panel.preview and key.name == "p" then
				panel.show_reset_details = not panel.show_reset_details
				return true
			end
			local name = key.name
			local preview = name == "enter" and not panel.preview
			local arrow = name == "left" or name == "right" or name == "up" or name == "down"
			if (arrow or preview) and (engine.payload.attempted_at ~= nil or not engine.refreshing) then
				local target = view_module.card_target(
					engine.payload, engine.settings.openrouter, panel.card, if arrow then name else nil,
					if panel.preview then nil else cx.cols, engine.settings.columns
				)
				if target ~= nil and (target ~= panel.card or preview) then
					panel.card = target
					if preview then
						panel.preview = true
					end
					reveal_card(panel, cx)
					return true
				end
			end
		end
		if panel.tab == "details" and (key.name == "up" or key.name == "down") then
			step_source(panel, if key.name == "up" then -1 else 1)
			return true
		end
		return false
	end,
	event = function(panel, ev, cx)
		if ev.ev == "select" and ev.id == view_module.TABS_ID then
			local item = ev.item
			if item ~= nil and table.find(TABS, item) then
				panel.tab = item
			end
		elseif ev.ev == "select" and ev.id == view_module.SOURCES_ID then
			panel.selected = ev.item
		elseif ev.ev == "action" and ev.act == "back" then
			back_to_overview(panel, cx)
		elseif ev.ev == "action" and ev.act == "refresh" then
			refresh("usage")
		elseif ev.ev == "action" and ev.act == "settings" then
			edit_settings(cx)
		end
	end,
	save = function(panel)
		return { tab = panel.tab, selected = panel.selected }
	end,
}

tern.block.define("panel", panel_block)
