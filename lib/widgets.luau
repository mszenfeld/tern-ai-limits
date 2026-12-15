--!strict
-- Widget-bar widgets: one per valid account, drawn as a ring with the
-- account's tightest usage window. They are offered from the host half
-- (tern.chrome.widget) and render on the host from the engine's payload;
-- `view` is pure so tests can run it without `tern`.

local format = require("./format")
local freshness = require("./freshness")
local types = require("./types")
local util = require("./util")

type F = format.F
type Payload = types.Payload
type Deps = types.Deps

-- What `sync` needs from the engine.
export type Source = { payload: Payload }

local T = format.text
local CHROME_TONE = format.CHROME_TONE
-- Card rows color only what needs attention, as the panel's values do.
local ROW_TONE: { [string]: string } = { warn = "warn", bad = "error", muted = "muted" }

-- The hover card keeps 32 rows and 200 characters per label and text.
local MAX_ROWS = 32
local MAX_CHARS = 200
local COMMAND = "plugin.ai-limits.toggle"
local STYLES: { WidgetStyle } = { "ring", "bar", "text" }

local M = {}

local function list(value: any): { any }
	return if type(value) == "table" then value else {}
end

local function row(label: string?, text: string, level: format.Level): WidgetCardRow
	return {
		label = if label ~= nil then util.truncate(label, MAX_CHARS) else nil,
		text = util.truncate(text, MAX_CHARS),
		tone = ROW_TONE[level],
	}
end

-- The current window with the least left; ties go to the earliest reset, a
-- window without a reset time last. Also reports when every window elapsed.
local function tightest(windows: { any }, now: number): (any, number?, boolean)
	local best: any = nil
	local best_pct: number? = nil
	local best_reset: number? = nil
	local all_elapsed = #windows > 0
	for _, window in windows do
		local reset = util.parse_iso(window.reset_at)
		if reset ~= nil and reset <= now then
			continue
		end
		all_elapsed = false
		local pct = util.finite(window.remaining_pct)
		if pct ~= nil then
			local better = best_pct == nil
				or pct < best_pct
				or (pct == best_pct and reset ~= nil and (best_reset == nil or reset < best_reset))
			if better then
				best, best_pct, best_reset = window, pct, reset
			end
		end
	end
	return best, best_pct, all_elapsed
end

local function find(payload: Payload, id: string): any
	for _, account in list(payload.accounts) do
		if account.id == id then
			return account
		end
	end
	return nil
end

-- The hover card: the session and window rows, the API credits and the
-- limits status, then Updated with its Refresh button, at most 32 rows.
local function card(account: any, limits: any, f: F, stale: boolean, waiting: boolean): { WidgetCardRow }
	local windows = list(limits.windows)
	local current_limits = freshness.current(limits.state, stale)

	local session: WidgetCardRow? = nil
	if limits.state == "no-session" then
		session = row(T.window.session, if stale then T.last_reading(T.no_session) else T.no_session, "muted")
	end

	local credits_row: WidgetCardRow? = nil
	local credits = account.credits
	if type(credits) == "table" and credits.state ~= "not-configured" then
		local state = format.state_text(credits, "credits", account.vendor)
		local remaining, grant = util.finite(credits.remaining_usd), util.finite(credits.grant_usd)
		if remaining ~= nil and grant ~= nil then
			local elapsed = util.has_elapsed(credits.cycle_end, f.now)
			local current = credits.state == "ok" and not elapsed
			local text = T.credits.value(f.money(remaining), f.money(grant))
			if not current then
				text = T.last_reading(text)
			end
			if current or elapsed then
				local cycle = f.cycle(credits.cycle_end)
				if cycle ~= nil then
					text ..= " · " .. (if elapsed then T.credits.ended(cycle) else T.credits.expires(cycle))
				end
			end
			local level: format.Level = if current and grant > 0 then format.level(math.min(1, remaining / grant) * 100) else "muted"
			if credits.state ~= "ok" then
				text ..= " · " .. state.label
			end
			credits_row = row(T.credits.row, text, level)
		else
			credits_row = row(T.credits.row, state.label, state.level)
		end
	end

	local status: WidgetCardRow? = nil
	if waiting then
		status = row(T.widget.status, T.limits.awaiting_reading, "muted")
	elseif not current_limits then
		local state = format.limit_state_text(limits, account.vendor, stale)
		status = row(T.widget.status, state.label, state.level)
	end

	local plan = if type(account.plan) == "string" then account.plan else nil
	local fixed = (if session then 1 else 0) + (if credits_row then 1 else 0) + (if status then 1 else 0) + (if plan then 1 else 0)
	local slots = MAX_ROWS - 1 - fixed
	local rows: { WidgetCardRow } = {}
	if plan ~= nil then
		table.insert(rows, row(T.details.fact.plan, plan, "good"))
	end
	if session then
		table.insert(rows, session)
	end
	local shown = if #windows > slots then slots - 1 else #windows
	for i = 1, shown do
		local window = windows[i]
		local pct = util.finite(window.remaining_pct)
		local text = if pct ~= nil then T.pct_left(pct) else T.no_session
		local current = current_limits and not util.has_elapsed(window.reset_at, f.now)
		if current then
			local suffix = f.resets_suffix(window.reset_at)
			if suffix ~= nil then
				text ..= " · " .. suffix
			end
		else
			text = T.last_reading(text)
			local reset = f.reset(window.reset_at)
			if reset ~= nil then
				text ..= " · " .. T.reset.at .. ": " .. reset
			end
		end
		table.insert(rows, row(format.window_label(window), text, if current then format.level(pct) else "muted"))
	end
	if #windows > shown then
		table.insert(rows, row(nil, T.widget.more(#windows - shown), "muted"))
	end
	if credits_row then
		table.insert(rows, credits_row)
	end
	if status then
		table.insert(rows, status)
	end

	local since = f.since(limits.fetched_at)
	local updated = if since ~= nil then T.ago(since) else T.widget.not_read
	table.insert(rows, {
		id = "refresh",
		label = T.widget.updated,
		text = updated,
		actions = { { id = "refresh", label = T.refresh } },
	})
	return rows
end

-- The widget of account `id`, or nil when the payload has no valid account
-- with that id.
function M.view(payload: Payload, id: string, f: F): WidgetView?
	local account = find(payload, id)
	if account == nil or account.credits == nil then
		return nil
	end
	local label = if type(account.label) == "string" then account.label else id
	local name = format.account_name(account)
	local limits = if type(account.limits) == "table" then account.limits else {}
	local stale = freshness.stale_claude(account.vendor, limits.fetched_at, f.now)
	local view: WidgetView = { text = label .. " —", tone = CHROME_TONE.muted, command = COMMAND }
	local window: any = nil
	local pct: number? = nil
	local waiting = false
	if freshness.current(limits.state, stale) then
		window, pct, waiting = tightest(list(limits.windows), f.now)
	end
	if window ~= nil and pct ~= nil then
		local whole = math.round(pct)
		view.text = label .. " " .. tostring(whole) .. "%"
		view.value = math.clamp(pct / 100, 0, 1)
		view.tone = CHROME_TONE[format.level(pct)]
		view.title = T.widget.tip(name, format.window_label(window), whole, f.reset(window.reset_at))
	elseif waiting then
		view.text = label .. " · " .. T.limits.awaiting_reading
		view.title = name .. ": " .. T.limits.awaiting_reading
	elseif limits.state ~= nil then
		local state = format.limit_state_text(limits, account.vendor, stale)
		view.text = label .. " · " .. state.label
		view.tone = CHROME_TONE[state.level]
		view.title = name .. ": " .. (state.hint or state.label)
	else
		view.title = name .. ": " .. T.widget.not_read
	end
	view.card = card(account, limits, f, stale, waiting)
	return view
end

-- Widget ids registered by `sync`, with the name each was registered under.
local registered: { [string]: string } = {}

-- Offers one widget per valid account of `engine.payload` and takes back the
-- widgets of accounts that are gone. A widget is registered again only when
-- its name changes; its `render` reads the payload at each render.
function M.sync(engine: Source, deps: Deps)
	local wanted: { [string]: { name: string, icon: string } } = {}
	for _, account in list(engine.payload.accounts) do
		if account.credits ~= nil and type(account.id) == "string" and wanted[account.id] == nil then
			wanted[account.id] = {
				name = "AI Limits: " .. format.account_name(account),
				icon = if account.vendor == "claude" then "provider-anthropic" else "provider-openai",
			}
		end
	end
	for id, want in wanted do
		if registered[id] ~= want.name then
			local spec: WidgetSpec = {
				name = want.name,
				description = T.widget.description,
				icon = want.icon,
				styles = STYLES,
				render = function(_pane: StatusPaneInfo?): WidgetView?
					local ok, view = pcall(M.view, engine.payload, id, format.new(deps.now(), deps.localtime))
					if ok then
						return view
					end
					deps.warn("ai-limits: widget render failed")
					return nil
				end,
			}
			if pcall(tern.chrome.widget, id, spec) then
				registered[id] = want.name
			else
				deps.warn("ai-limits: widget not registered")
			end
		end
	end
	local gone: { string } = {}
	for id in registered do
		if wanted[id] == nil then
			table.insert(gone, id)
		end
	end
	for _, id in gone do
		pcall(tern.chrome.widget, id, nil)
		registered[id] = nil
	end
end

return M
