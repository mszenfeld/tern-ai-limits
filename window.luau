--!strict
-- AI Limits, window half: palette commands. ⌥⇧⌘U toggles the panel as a
-- glimpse; the others edit config.json, store an API key in the Keychain and
-- put the widgets in the widget bar.

local config = require("./lib/config")
local deps = require("./lib/deps").real()
local format = require("./lib/format")
local types = require("./lib/types")

local PANEL = "ai-limits.panel"
local DATA = tern.plugin.data
local KEY_NAME = "^[A-Z][A-Z0-9_]+$"
-- The toggle's default chord. Tern leaves out a plugin chord its own keymap
-- binds: since 0.9.54 ⇧⌘U is Peek next waiting and Ctrl+Alt+Shift+U Reopen
-- closed tab, so these are chords Tern leaves free.
local TOGGLE_KEYS = { if tern.runtime.os == "macos" then "cmd+alt+shift+u" else "ctrl+alt+shift+m" }

-- Panels this window opened, by pane id; a glimpse may report no tab, so
-- these are the only tabless panels the toggle closes.
local opened: { [number]: boolean } = {}

-- Tern 1.0 renamed this payload's type, so name only the field it carries.
tern.on("pane_closed", function(ev: { pane: number }, _cx: WindowCx)
	opened[ev.pane] = nil
end)

local function is_panel(p: PaneInfo): boolean
	return p.block == PANEL and not p.parked
end

local function close(cx: WindowCx, pane: number)
	opened[pane] = nil
	cx.layout:close(pane)
end

-- Closes the focused panel, else the panels of the focused tab and the
-- tabless panels this window opened; opens a glimpse when there are none.
local function toggle(cx: WindowCx)
	local panes = cx.session:panes()
	local focused_id = cx.session:focused()
	local focused: PaneInfo? = nil
	for _, p in panes do
		if p.pane == focused_id then
			focused = p
		end
	end
	if focused ~= nil and is_panel(focused) then
		close(cx, focused.pane)
		return
	end
	local tab = if focused ~= nil then focused.tab else nil
	local targets: { number } = {}
	for _, p in panes do
		if is_panel(p) and ((tab ~= nil and p.tab == tab) or (p.tab == nil and opened[p.pane])) then
			table.insert(targets, p.pane)
		end
	end
	if #targets > 0 then
		for _, pane in targets do
			close(cx, pane)
		end
		return
	end
	local pane = cx:new_block(PANEL, { "refresh" }, "glimpse")
	if pane == nil then
		cx:toast(
			"error",
			"AI Limits isn't available in this session",
			"It runs on the Mac where it is linked; switch to a local session."
		)
		return
	end
	opened[pane] = true
	-- A glimpse opens without keyboard focus; give it focus so Escape, Tab
	-- and r reach the panel at once.
	cx.layout:focus(pane)
end

tern.command({
	id = "toggle",
	title = "AI Limits: Show limits",
	icon = "gauge",
	keys = TOGGLE_KEYS,
	run = toggle,
})

tern.command({
	id = "settings",
	title = "AI Limits: Edit settings",
	icon = "gear",
	run = function(cx)
		if config.ensure(deps, DATA) ~= nil then
			cx:toast("error", "Could not create config.json", "AI Limits could not write its data folder.")
		end
		cx:open(config.path(DATA), "tab")
	end,
})

-- The current settings, or nil after telling the user that config.json is
-- broken (it then lists no accounts, which would read as "nothing to do").
local function usable_settings(cx: WindowCx): types.Settings?
	local settings = config.load(deps, DATA)
	if settings.failed then
		cx:toast("error", "Could not load config.json", format.issue_hint(settings.issues[1]))
		return nil
	end
	return settings
end

-- The key names the current settings use, each with what it is for. Keys
-- that config.json's `keys` maps to another Keychain item are left out: they
-- are stored there.
local function key_items(settings: types.Settings): { PickItem }
	local items: { PickItem } = {}
	local seen: { [string]: boolean } = {}
	local mapped: { [string]: types.KeyRef } = settings.keys or {}
	for _, entry in settings.entries do
		if entry.kind == "account" then
			local credits = entry.credits
			if credits ~= nil and not seen[credits.key_name] then
				seen[credits.key_name] = true
				if mapped[credits.key_name] == nil then
					local detail = if entry.vendor == "claude" then "Anthropic Admin key" else "OpenAI Admin key"
					table.insert(items, { label = credits.key_name, detail = detail })
				end
			end
		end
	end
	if settings.openrouter ~= false and not seen.AI_LIMITS_OPENROUTER_KEY and mapped.AI_LIMITS_OPENROUTER_KEY == nil then
		table.insert(items, { label = "AI_LIMITS_OPENROUTER_KEY", detail = "OpenRouter Management key" })
	end
	return items
end

tern.command({
	id = "store-key",
	title = "AI Limits: Store API key…",
	icon = "key",
	available = function(_cx)
		return tern.runtime.os == "macos"
	end,
	run = function(cx)
		local settings = usable_settings(cx)
		if settings == nil then
			return
		end
		local items = key_items(settings)
		if #items == 0 then
			cx:toast("info", "No API keys to store", "The settings need none, or read them from Keychain items named in keys.")
			return
		end
		local local_host: ManagedHost? = nil
		for _, host in cx.hosts:list() do
			if host.kind == "local" then
				local_host = host
				break
			end
		end
		if local_host == nil then
			cx:toast("error", "No local host found")
			return
		end
		local host_id = local_host.id
		cx:pick({ items = items, placeholder = "Store which key?", icon = "key", action = "store" })
			:next(function(item: PickItem?, _err: string?, cx2: WindowCx?)
				if item == nil or cx2 == nil or not string.match(item.label, KEY_NAME) then
					return
				end
				-- Key names match KEY_NAME, so the command needs no quoting; `-w` last
				-- makes security ask for the value, which never enters argv.
				cx2.hosts:terminal(host_id, {
					command = "/usr/bin/security add-generic-password -U -s tern-ai-limits -a " .. item.label .. " -w",
				})
				cx2:toast("info", "Type the key twice in the new tab", "AI Limits reads it at the next refresh (r in the panel).")
			end)
	end,
})

tern.command({
	id = "place-widgets",
	title = "AI Limits: Add widgets to the widget bar",
	icon = "gauge",
	run = function(cx)
		local settings = usable_settings(cx)
		if settings == nil then
			return
		end
		local current = cx.settings:get("widgets")
		if current == nil then
			-- Unset means Tern's default bar: start from it, not from an empty one.
			local ok, described = pcall(function()
				return cx.settings:describe("widgets")
			end)
			current = if ok then described.default else nil
		end
		-- Settings come back as tagged JSON arrays with a protected metatable,
		-- which table.clone refuses; copy the entries instead.
		local widgets: { any } = {}
		if type(current) == "table" then
			for _, widget in current do
				table.insert(widgets, widget)
			end
		end
		local present: { [string]: boolean } = {}
		for _, widget in widgets do
			if type(widget) == "table" and type(widget.id) == "string" then
				present[widget.id] = true
			end
		end
		local added = 0
		for _, entry in settings.entries do
			local id = "ai-limits/" .. entry.id
			if entry.kind == "account" and not present[id] then
				present[id] = true
				table.insert(widgets, { id = id })
				added += 1
			end
		end
		if added == 0 then
			cx:toast("info", "AI Limits widgets are already in the widget bar")
			return
		end
		local ok = pcall(function()
			cx.settings:set("widgets", widgets)
		end)
		if ok then
			cx:toast("success", "Added " .. tostring(added) .. " AI Limits " .. (if added == 1 then "widget" else "widgets"))
		else
			tern.log.warn("ai-limits: widget bar not updated")
			cx:toast("error", "Could not update the widget bar", 'Try adding the widgets from "Edit widgets…" instead.')
		end
	end,
})
