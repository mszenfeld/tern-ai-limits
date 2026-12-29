--!strict
-- English copy and en-US value formatting for the panel and widgets.

local util = require("./util")

-- How full a usage window is, from its percentage left.
export type Level = "good" | "warn" | "bad" | "muted"

-- What a source's state says: a short label, its level and an optional hint.
export type StateText = { label: string, level: Level, hint: string? }

-- A provider's billing page, where the API credit balance of the
-- organization picked there shows, and the site's name.
export type BalanceLink = { url: string, site: string }

-- An API spend reading as the panel and widgets show it: the amount, as a
-- last reading unless it was read fine in a cycle still running, and the
-- reporting cycle it covers (nil without a start).
export type Spend = { amount: string, current: boolean, period: string? }

-- One UTC day of API spend: its number from the Unix epoch, its amount in
-- USD, both for a tooltip, and whether it comes before the reporting cycle,
-- whose total leaves it out.
export type SpendDay = { day: number, amount: number, text: string, earlier: boolean }

export type DailySpend = { period: string, days: { SpendDay } }

-- Helpers bound to one moment (`now`, UTC epoch seconds) and one local-time
-- converter (`localtime(t)` returns an os.date("*t") table), plus the
-- time-independent helpers of this module.
export type F = {
	now: number,
	money: (value: any) -> string,
	number: (value: any) -> string,
	reset: (iso: any) -> string?,
	reset_date: (t: number) -> string,
	cycle: (iso: any) -> string?,
	spend: (credits: any) -> Spend?,
	has_daily_spend: (credits: any) -> boolean,
	ago: (seconds: number) -> string,
	since: (iso: any) -> string?,
	countdown: (iso: any) -> string?,
	within: (seconds: number) -> string,
	resets_suffix: (iso: any) -> string?,
	stamp: (t: number) -> string,
	weekday: (t: number) -> string,
	hour: (t: number) -> string,
	date: (t: number) -> string,
	approx: (seconds: number) -> string,
	level: (pct: any) -> Level,
	window_label: (window: any) -> string,
	state_text: (source: any, kind: string, vendor: any) -> StateText,
	vendor_name: (vendor: any, short: boolean?) -> string,
	vendor_icon: (vendor: any) -> string,
	account_name: (account: any, short: boolean?) -> string,
	source_description: (account: any, kind: string) -> string,
	issue_hint: (issue: any) -> string,
}

local M = {}

-- Node tones of the panel (`tone` props and span tokens).
M.VIEW_TONE = { good = "accent", warn = "warning", bad = "error", muted = "muted" } :: { [string]: string }
-- Tones of widgets and their hover-card rows.
M.CHROME_TONE = { good = "accent", warn = "warn", bad = "error", muted = "muted" } :: { [string]: string }

-- Fixed public pages: no key, organization or account goes into them, and
-- each account links its own, even when several share an organization.
local API_BALANCE: { [string]: BalanceLink } = {
	claude = table.freeze({ url = "https://platform.claude.com/spending/billing", site = "Claude Console" }),
	codex = table.freeze({
		url = "https://platform.openai.com/settings/organization/billing/credit-grants",
		site = "OpenAI Platform",
	}),
}

local WEEKDAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local DAY_SECONDS = 86400

local function plural(n: number, one: string, many: string): string
	return tostring(n) .. " " .. (if n == 1 then one else many)
end

local STORE_KEY = '"AI Limits: Store API key…"'
local WITHIN_MINUTE = "within a minute"
-- Whose Admin API key an account's spend report needs, by vendor.
local ADMIN_PROVIDERS: { [string]: string } = { claude = "Anthropic", codex = "OpenAI" }

local function resets(x: string): string
	return "resets " .. x
end

-- " (Admin key NAME)", or " (Admin key from Keychain item SERVICE)" when
-- config.json's `keys` names the item; "" without either.
function M.key_source(kind: string, name: any, service: any): string
	if type(service) == "string" then
		return " (" .. kind .. " from Keychain item " .. service .. ")"
	elseif type(name) == "string" then
		return " (" .. kind .. " " .. name .. ")"
	end
	return ""
end

M.text = {
	title = "AI Limits",
	loading = "Reading AI limits…",
	refresh = "Refresh",
	refreshing = "Refreshing…",
	tabs = { overview = "Overview", details = "Details" },
	updated = function(ago: string): string
		return "last successful read " .. ago .. " ago"
	end,
	not_read = "not read yet",
	last_reading = function(value: string): string
		return "Last reading: " .. value
	end,
	ago = function(ago: string): string
		return ago .. " ago"
	end,
	tile = { tightest = "Tightest limit", next_reset = "Next reset", none = "—" },
	left = "left",
	payg = "pay-as-you-go",
	counts = function(accounts: number, providers: number): string
		return plural(accounts, "account", "accounts") .. " · " .. plural(providers, "provider", "providers")
	end,
	window = {
		session = "5-hour session",
		week = "Week",
		month = "Month",
		hours = function(n: number): string
			return tostring(n) .. " h window"
		end,
	},
	no_session = "no session",
	resets = resets,
	reset = { at = "Reset at", countdown = "Time to reset", details = "Reset details" },
	pct_left = function(pct: number): string
		return tostring(math.round(pct)) .. "% left"
	end,
	spend = {
		row = "API spend",
		since = function(from: string): string
			return "organization total since " .. from
		end,
		ended = function(from: string, to: string): string
			return "organization total " .. from .. " – " .. to .. " · cycle ended"
		end,
		cycle_ended = function(to: string): string
			return "This reading is from the reporting cycle that ended " .. to .. "."
		end,
		daily = function(from: string, to: string): string
			return "by day (UTC), " .. from .. " – " .. to
		end,
		day = function(amount: string, earlier: boolean): string
			return "API spend: " .. amount .. (if earlier then " · before this cycle" else "")
		end,
		daily_aria = "API spend per day over the last 31 days",
		tip = "Costs the provider has reported for the API organization that owns the Admin key since the "
			.. "reporting cycle began. Costs can arrive hours late, and accounts in one organization show the "
			.. "same total. This is not a balance: View API balance opens the provider's billing page.",
		balance = "View API balance",
		opens = function(site: string): string
			return "Opens " .. site .. " billing"
		end,
	},
	banked = function(n: number): string
		return plural(n, "reset", "resets") .. " banked"
	end,
	limits = {
		no_windows = "No usage windows reported for this login.",
		stale = "stale reading",
		stale_hint = "Claude Code has not reported usage in the last 5 minutes.",
		awaiting_reading = "Waiting for a fresh usage reading",
		reading = "Reading usage limits…",
		some_elapsed = "Some usage windows have reset since the last reading.",
		allowance_read = function(ago: string): string
			return "omp read this allowance " .. ago .. " ago"
		end,
	},
	details = {
		subtitle = "Where each number comes from",
		limits_item = function(who: string): string
			return who .. " · Limits"
		end,
		spend_item = function(who: string): string
			return who .. " · API spend"
		end,
		balance_item = "OpenRouter · Balance",
		config_item = function(field: string): string
			return "Settings · " .. field
		end,
		storage_item = function(field: string): string
			return "Storage · " .. field
		end,
		item = "Source",
		state = "State",
		read = "Last read",
		next = "Next check",
		empty = "No sources yet",
		none = "No source selected",
		pick = "Select a source to see where its numbers come from.",
		soon = WITHIN_MINUTE,
		paused = "paused",
		carried = "Values are from the last successful read.",
		fact = {
			source = "Reads",
			read = "Last successful read",
			tried = "Last try",
			checks = "Checks",
			http = "HTTP status",
			plan = "Plan",
			cycle = "Reporting cycle",
			spent = "Spent",
			costs = "Costs up to",
			balance = "API balance",
		},
		every = function(interval: string, next: string): string
			return "every " .. interval .. " · next " .. next
		end,
		paused_until = "paused until you press Refresh",
		never = "not yet",
		cycle = function(from: string, to: string): string
			return from .. " – " .. to
		end,
	},
	state = {
		ok = "working",
		no_session = "no session",
		not_logged_in = "not logged in",
		no_credentials = "no credentials",
		not_configured = "not configured",
		timeout = "timed out",
		error = "error",
		not_read = "not read yet",
	},
	hint = {
		no_session = "The last Claude Code reading reported a weekly limit but no 5-hour limit.",
		not_logged_in = "No Codex login. Run codex login with this CODEX_HOME.",
		claude_statusline_missing = "Press Refresh to run Claude Code /usage, or enable the status line helper for automatic readings.",
		claude_auth_unavailable = "Could not check the Claude Code login. Check that Tern can run claude, then press Refresh.",
		claude_auth_timeout = "The Claude Code login check timed out.",
		claude_startup_timeout = "Timed out waiting for the Claude Code prompt.",
		claude_usage_timeout = "Timed out waiting for a complete reading from Claude Code /usage.",
		claude_login_changed = "The Claude Code login changed. Press Refresh or wait for a new status line reading.",
		claude_usage_login = "Sign in to Claude Code with this subscription, then press Refresh.",
		claude_usage_setup = "Finish Claude Code’s setup for this profile, then press Refresh.",
		claude_usage_unavailable = "Could not read the Claude Code /usage panel. Check /usage in this profile, then retry.",
		codex_app_server_missing = "Make sure codex is on Tern’s PATH or set codex_bin to a working executable.",
		codex_app_server_unsupported = "Update Codex to a version with the App Server rate limits method.",
		codex_app_server_error = "Codex App Server could not read your limits. Check the account in Codex.",
		codex_home_invalid = "Set codex_home or CODEX_HOME to an absolute path.",
		antigravity_cli_missing = "Install the Antigravity CLI and make sure agy is on Tern’s PATH.",
		antigravity_login = "Run agy login in a terminal, sign in with your Google AI subscription, then press Refresh.",
		antigravity_usage_error = "The Antigravity CLI could not read your limits. Run agy usage in a terminal to see why. "
			.. "It needs version 1.5.22 or later and a Google sign-in, not an API key.",
		kimi_cli_missing = "Install Kimi Code CLI and make sure kimi is on Tern’s PATH.",
		kimi_login = "Run kimi login in a terminal, sign in with your Kimi subscription, then press Refresh.",
		kimi_no_limits = "Kimi reports no limits for this login. Kimi Code needs a paid plan, Plus or higher. If you have "
			.. "one, run kimi login and choose the account it belongs to.",
		kimi_server_error = "Kimi Code CLI could not start its local server. Update it, then run kimi web --json in a "
			.. "terminal to see why.",
		keychain_denied = "macOS Keychain access was denied. Press Refresh and choose Allow. Always Allow would let "
			.. "any program that runs /usr/bin/security read this key without asking.",
		api_key_login = "This is an API-key login. Sign in to Codex with a ChatGPT subscription to read limits.",
		unsupported_login = "This Codex login does not report ChatGPT subscription limits.",
		admin_key_missing = function(name: string): string
			return "Store " .. name .. ": run " .. STORE_KEY .. " in the palette."
		end,
		openrouter_key_missing = "Store AI_LIMITS_OPENROUTER_KEY: run "
			.. STORE_KEY
			.. " in the palette. Use an OpenRouter Management key.",
		keychain_item_missing = function(service: string): string
			return 'Keychain item "' .. service .. '" was not found. Check keys in config.json with "AI Limits: Edit settings".'
		end,
		not_configured = "Add a credits block to this account to show its organization's API spend.",
		timeout = "The source did not answer in time.",
		rate_limited = "The vendor is rate limiting (HTTP 429). Try later.",
		http = function(code: any): string
			return if type(code) == "number"
				then "Request failed (HTTP " .. tostring(code) .. ")."
				else "Request failed."
		end,
		-- The fix depends on the source: spend needs the provider's Admin API
		-- key, the balance an OpenRouter Management key.
		key_rejected = function(code: any, kind: string?, vendor: any): string
			local text = "Key rejected" .. (if type(code) == "number" then " (HTTP " .. tostring(code) .. ")" else "") .. "."
			if kind == "balance" then
				return text .. " Use an OpenRouter Management key."
			elseif kind == "credits" then
				local provider = ADMIN_PROVIDERS[vendor]
				return text
					.. " Store an "
					.. (if provider ~= nil then provider .. " " else "")
					.. "Admin API key; a regular API key can't read costs."
			end
			return text
		end,
		invalid_config = function(field: string): string
			return "Invalid account entry (" .. field .. ")."
		end,
		invalid_spend = function(field: string): string
			return "Invalid spend setting (" .. field .. '). Fix it with "AI Limits: Edit settings".'
		end,
		key_conflict = function(key: string): string
			return "AI Limits doesn't read "
				.. key
				.. ": another provider's key may be in the same Keychain item. Give each provider its own key "
				.. "name and Keychain item; in keys, providers can share a service only with different accounts."
		end,
		too_many = "More than 8 accounts; this one is skipped.",
		network = "The source could not be reached because of a network error.",
		bad_response = "The source returned an invalid or unsupported response.",
		invalid_header = "A stored key contains invalid characters. Store it again.",
		unknown_field = "unknown field",
		config_not_list = function(field: string): string
			return "Invalid setting (" .. field .. "): expected a list."
		end,
		config_invalid_value = function(field: string): string
			return "Invalid setting value (" .. field .. "); the default is used."
		end,
		config_unknown_key = function(field: string): string
			return "Unknown setting (" .. field .. "); it is ignored."
		end,
		config_invalid = function(field: string): string
			return "Invalid setting (" .. field .. ")."
		end,
		config_unreadable = "AI Limits could not read config.json. Check that it is a readable, regular file "
			.. "no larger than 64 KiB.",
		config_invalid_json = 'config.json must contain a valid JSON object. Fix it with "AI Limits: Edit settings"; '
			.. "no accounts are shown until then.",
		storage_error = "Tern could not read or write the plugin's kv.json. AI Limits keeps its data in memory "
			.. "until it works again.",
	},
	empty = {
		title = "No accounts yet",
		body = 'Run "AI Limits: Edit settings" in the palette and add your accounts.',
		attention = "Settings need attention",
		edit = "Edit settings",
	},
	balance = {
		account = "account balance",
		row = "Balance",
		trend = "Last 7 days",
		spent = function(amount: string, over: string): string
			return amount .. " spent in " .. over
		end,
		lasts = function(within: string): string
			return "lasts ~" .. within .. " at this rate"
		end,
		point = function(stamp: string, amount: string): string
			return stamp .. " · " .. amount
		end,
		aria = "Balance over the last 7 days",
	},
	codex_credits = function(x: string): string
		return "Codex credits: " .. x
	end,
	unlimited = "unlimited",
	pace = {
		runs_out = function(within: string): string
			return "Runs out in ~" .. within
		end,
		at_reset = function(pct: number): string
			return "~" .. tostring(pct) .. "% left at reset"
		end,
		mark = function(pct: number): string
			return "Even pace: " .. tostring(pct) .. "% left by now"
		end,
	},
	trend = {
		left = "Left",
		even = "Even pace",
		since = function(window: string, start: string): string
			return window .. " since " .. start
		end,
		point = function(stamp: string, left: number, even: number): string
			return stamp .. " · " .. tostring(left) .. "% left · even pace " .. tostring(even) .. "%"
		end,
		ahead = function(stamp: string, even: number): string
			return stamp .. " · even pace " .. tostring(even) .. "%"
		end,
		day = function(date: string): string
			return date .. " (UTC)"
		end,
		used = function(window: string, pct: number?): string
			local text = if pct == nil
				then "no readings"
				elseif pct > 0 and pct < 0.5 then "<1%"
				else tostring(math.round(pct)) .. "%"
			return window .. " limit used: " .. text
		end,
		aria = function(window: string): string
			return window .. ": percentage left since the window opened, beside even pace"
		end,
	},
	source = {
		claude_limits = "Claude Code status line snapshot",
		claude_usage = "Claude Code · /usage",
		codex_limits = "Codex App Server · account/rateLimits/read",
		antigravity_limits = "Antigravity CLI · agy usage",
		antigravity_and_allowance = "Antigravity CLI · agy usage; third-party agents: omp usage",
		kimi_limits = "Kimi Code CLI · kimi web, /oauth/usage",
		anthropic_spend = function(name: any, service: any): string
			return "Anthropic Usage and Cost Analytics API"
				.. M.key_source("Admin key", name, service)
				.. " · organization spend per day, last 31 days"
		end,
		openai_spend = function(name: any, service: any): string
			return "OpenAI Costs API" .. M.key_source("Admin key", name, service) .. " · organization spend per day, last 31 days"
		end,
		openrouter = function(name: any, service: any): string
			return "OpenRouter /api/v1/credits" .. M.key_source("key", name, service)
		end,
		config = "Plugin settings (config.json)",
		storage = "Plugin storage (kv.json)",
	},
	widget = {
		description = "Tightest usage window left for this login",
		tip = function(account: string, window: string, pct: number, reset: string?): string
			local text = account .. ": " .. window .. ", " .. tostring(pct) .. "% left"
			return if reset then text .. ", " .. resets(reset) else text
		end,
		more = function(n: number): string
			return "… " .. tostring(n) .. " more windows: open the panel"
		end,
		status = "Status",
		updated = "Updated",
		not_read = "not read yet",
	},
}

local T = M.text

-- Comma-grouped integer digits ("1234567" -> "1,234,567").
local function group(digits: string): string
	local head = #digits % 3
	local parts: { string } = {}
	if head > 0 then
		table.insert(parts, string.sub(digits, 1, head))
	end
	for i = head + 1, #digits, 3 do
		table.insert(parts, string.sub(digits, i, i + 2))
	end
	return table.concat(parts, ",")
end

-- `value` rounded to two decimals and grouped, without its sign; `trim`
-- drops trailing fraction zeros. Also returns whether a minus sign is due.
local function decimal(value: number, trim: boolean): (string, boolean)
	local fixed = string.format("%.2f", math.abs(value))
	local int, frac = string.match(fixed, "^(%d+)%.(%d%d)$")
	if int == nil or frac == nil then
		return fixed, false
	end
	local negative = value < 0 and fixed ~= "0.00"
	local fraction = if trim then (string.gsub(frac, "0+$", "")) else frac
	return group(int) .. (if fraction ~= "" then "." .. fraction else ""), negative
end

-- US dollars: "$1,234.50", "-$1.23"; "—" for a value that is not a finite number.
function M.money(value: any): string
	local n = util.finite(value)
	if n == nil then
		return T.tile.none
	end
	local text, negative = decimal(n, false)
	return (if negative then "-$" else "$") .. text
end

-- A grouped number with at most two decimals and no trailing zeros: "1,234.5".
function M.number(value: any): string
	local n = util.finite(value)
	if n == nil then
		return T.tile.none
	end
	local text, negative = decimal(n, true)
	return (if negative then "-" else "") .. text
end

-- "Nov 2" for a day counted from the Unix epoch, in UTC.
local function utc_day(day_index: number): string
	local _, month, day = util.civil_from_days(day_index)
	return MONTHS[month] .. " " .. tostring(day)
end

-- What happened on a day counted from the Unix epoch, a line each: its date
-- in UTC, then `facts`.
function M.day_title(day: number, facts: { string }): string
	return T.trend.day(WEEKDAYS[(day + 4) % 7 + 1] .. ", " .. utc_day(day)) .. "\n" .. table.concat(facts, "\n")
end

local function daily_start(credits: any): number?
	local amounts = credits.daily_usd
	return if type(amounts) == "table" and #amounts > 0 then util.parse_iso(credits.daily_from) else nil
end

-- Keep every reported day, including zeros. The cycle total and days are
-- rounded independently, so even a row of all zeros can accompany spend.
function M.daily_spend(credits: any): DailySpend?
	local from = daily_start(credits)
	if from == nil then
		return nil
	end
	local amounts: { number } = credits.daily_usd
	local count = #amounts
	local first = from // DAY_SECONDS
	local cycle_start = util.parse_iso(credits.cycle_start)
	local days: { SpendDay } = table.create(count)
	for index = 1, count do
		local offset = index - 1
		local amount = amounts[index]
		local earlier = cycle_start ~= nil and from + offset * DAY_SECONDS < cycle_start
		days[index] = { day = first + offset, amount = amount, text = T.spend.day(M.money(amount), earlier), earlier = earlier }
	end
	return { period = T.spend.daily(utc_day(first), utc_day(first + count - 1)), days = days }
end

-- How full a window is from its percentage left.
function M.level(pct: any): Level
	local n = util.finite(pct)
	if n == nil then
		return "muted"
	elseif n < 20 then
		return "bad"
	elseif n < 45 then
		return "warn"
	end
	return "good"
end

-- "5-hour session", "Week · Fable", "Month", "2 h window".
function M.window_label(window: any): string
	local label: string
	if window.kind == "session" then
		label = T.window.session
	elseif window.kind == "week" then
		label = T.window.week
	else
		local seconds = util.finite(window.seconds)
		label = if seconds == nil
			then "Window"
			elseif seconds == 30 * DAY_SECONDS or seconds == 31 * DAY_SECONDS then T.window.month
			else T.window.hours(math.round(seconds / 3600))
	end
	if type(window.model) == "string" and window.model ~= "" then
		label ..= " · " .. window.model
	end
	return label
end

local STATES: { [string]: { label: string, level: Level } } = {
	ok = { label = T.state.ok, level = "good" },
	["no-session"] = { label = T.state.no_session, level = "muted" },
	["not-logged-in"] = { label = T.state.not_logged_in, level = "bad" },
	["no-credentials"] = { label = T.state.no_credentials, level = "warn" },
	["not-configured"] = { label = T.state.not_configured, level = "muted" },
	timeout = { label = T.state.timeout, level = "warn" },
	error = { label = T.state.error, level = "bad" },
}

local SIMPLE_HINTS: { [string]: string } = {
	["keychain-denied"] = T.hint.keychain_denied,
	["claude-statusline-missing"] = T.hint.claude_statusline_missing,
	["claude-auth-unavailable"] = T.hint.claude_auth_unavailable,
	["claude-auth-timeout"] = T.hint.claude_auth_timeout,
	["claude-startup-timeout"] = T.hint.claude_startup_timeout,
	["claude-usage-timeout"] = T.hint.claude_usage_timeout,
	["claude-login-changed"] = T.hint.claude_login_changed,
	["claude-usage-login"] = T.hint.claude_usage_login,
	["claude-usage-setup"] = T.hint.claude_usage_setup,
	["claude-usage-unavailable"] = T.hint.claude_usage_unavailable,
	["codex-app-server-missing"] = T.hint.codex_app_server_missing,
	["codex-app-server-unsupported"] = T.hint.codex_app_server_unsupported,
	["codex-app-server-error"] = T.hint.codex_app_server_error,
	["codex-home-invalid"] = T.hint.codex_home_invalid,
	["antigravity-cli-missing"] = T.hint.antigravity_cli_missing,
	["antigravity-login"] = T.hint.antigravity_login,
	["antigravity-usage-error"] = T.hint.antigravity_usage_error,
	["kimi-cli-missing"] = T.hint.kimi_cli_missing,
	["kimi-login"] = T.hint.kimi_login,
	["kimi-no-limits"] = T.hint.kimi_no_limits,
	["kimi-server-error"] = T.hint.kimi_server_error,
	["api-key-login"] = T.hint.api_key_login,
	["unsupported-login"] = T.hint.unsupported_login,
	["openrouter-key-missing"] = T.hint.openrouter_key_missing,
	["rate-limited"] = T.hint.rate_limited,
	network = T.hint.network,
	["bad-response"] = T.hint.bad_response,
	["too-many-accounts"] = T.hint.too_many,
	["invalid-header"] = T.hint.invalid_header,
	["key-conflict"] = T.hint.key_conflict("this Admin key"),
}

-- The label, level and hint of a limits, credits or balance record. The
-- account's `vendor` names whose Admin API key a rejected spend key needs.
function M.state_text(source: any, kind: string, vendor: any): StateText
	local state = if type(source) == "table" then source.state else nil
	local entry = if state == nil then { label = T.state.not_read, level = "muted" :: Level } else STATES[state] or STATES.error
	local hint: string? = nil
	if state == "no-session" then
		hint = T.hint.no_session
	elseif state == "not-logged-in" then
		hint = T.hint.not_logged_in
	elseif state == "not-configured" and kind == "credits" then
		hint = T.hint.not_configured
	elseif state == "timeout" then
		hint = T.hint.timeout
	end
	local reason = if type(source) == "table" then source.reason else nil
	if type(reason) == "string" then
		local service = if type(source.key_service) == "string" then source.key_service else nil
		local simple = SIMPLE_HINTS[reason]
		if service ~= nil and (reason == "admin-key-missing" or reason == "openrouter-key-missing") then
			hint = T.hint.keychain_item_missing(service)
		elseif simple ~= nil then
			hint = simple
		elseif reason == "admin-key-missing" then
			hint = T.hint.admin_key_missing(if type(source.key_name) == "string" then source.key_name else "the Admin key")
		elseif reason == "http" then
			hint = T.hint.http(source.http_status)
		elseif reason == "key-rejected" then
			hint = T.hint.key_rejected(source.http_status, kind, vendor)
		elseif reason == "invalid-config" then
			local field = if type(source.field) == "string" then source.field else T.hint.unknown_field
			hint = if kind == "credits" then T.hint.invalid_spend(field) else T.hint.invalid_config(field)
		end
	end
	return {
		label = entry.label,
		level = if reason == "rate-limited" or reason == "claude-statusline-missing" then "warn" else entry.level,
		hint = hint,
	}
end

-- An old successful snapshot is historical. Keep errors and their hints.
function M.limit_state_text(source: any, vendor: any, stale: boolean): StateText
	if stale and (source.state == "ok" or source.state == "no-session") then
		return { label = T.limits.stale, level = "muted", hint = T.limits.stale_hint }
	end
	return M.state_text(source, "limits", vendor)
end

-- "Anthropic", or with `short` "Claude"; unknown vendors read "Invalid account".
function M.vendor_name(vendor: any, short: boolean?): string
	if vendor == "claude" then
		return if short then "Claude" else "Anthropic"
	elseif vendor == "codex" then
		return if short then "Codex" else "OpenAI Codex"
	elseif vendor == "antigravity" then
		return if short then "Antigravity" else "Google Antigravity"
	elseif vendor == "kimi" then
		return if short then "Kimi" else "Kimi Code"
	elseif vendor == "openrouter" then
		return "OpenRouter"
	end
	return "Invalid account"
end

-- Tern's icon for a vendor; unknown vendors get the warning sign.
function M.vendor_icon(vendor: any): string
	return if vendor == "claude"
		then "provider-anthropic"
		elseif vendor == "codex" then "provider-openai"
		elseif vendor == "antigravity" then "provider-google-antigravity"
		elseif vendor == "kimi" then "provider-kimi-code"
		elseif vendor == "openrouter" then "provider:openrouter"
		else "warn"
end

-- "Anthropic · Main" (or "Claude · Main" with `short`).
function M.account_name(account: any, short: boolean?): string
	local label = account.label
	return M.vendor_name(account.vendor, short) .. " · " .. (if type(label) == "string" then label else tostring(account.id))
end

-- The billing page with the API balance of a vendor's accounts, or nil for
-- a vendor without one.
function M.api_balance(vendor: any): BalanceLink?
	return API_BALANCE[vendor]
end

-- Where a payload account's limits or API spend come from (no paths).
function M.source_description(account: any, kind: string): string
	local limits = if type(account.limits) == "table" then account.limits else {}
	if
		type(account.vendor) ~= "string"
		or limits.reason == "invalid-config"
		or limits.reason == "too-many-accounts"
	then
		return T.source.config
	end
	if kind == "limits" then
		if account.vendor == "claude" then
			return if limits.reading_source == "claude-usage" then T.source.claude_usage else T.source.claude_limits
		elseif account.vendor == "antigravity" then
			for _, window in limits.windows or {} do
				if window.read_at ~= nil then
					return T.source.antigravity_and_allowance
				end
			end
			return T.source.antigravity_limits
		end
		return if account.vendor == "kimi"
			then T.source.kimi_limits
			else T.source.codex_limits
	end
	local credits = if type(account.credits) == "table" then account.credits else {}
	if credits.reason == "invalid-config" or credits.reason == "key-conflict" then
		-- Spend settings that can't be used: no API is read.
		return T.source.config
	end
	return if credits.provider == "anthropic"
		then T.source.anthropic_spend(credits.key_name, credits.key_service)
		else T.source.openai_spend(credits.key_name, credits.key_service)
end

-- The hint of a payload config issue `{field, reason}`.
function M.issue_hint(issue: any): string
	local field = if type(issue.field) == "string" then issue.field else T.hint.unknown_field
	local reason = issue.reason
	if reason == "not-a-list" then
		return T.hint.config_not_list(field)
	elseif reason == "unknown-key" then
		return T.hint.config_unknown_key(field)
	elseif reason == "invalid-value" then
		return T.hint.config_invalid_value(field)
	elseif reason == "config-unreadable" then
		return T.hint.config_unreadable
	elseif reason == "invalid-json" then
		return T.hint.config_invalid_json
	elseif reason == "storage-error" then
		return T.hint.storage_error
	elseif reason == "key-conflict" then
		-- Accounts report theirs on their spend; only OpenRouter's is a setting.
		return T.hint.key_conflict("the OpenRouter key")
	end
	return T.hint.config_invalid(field)
end

-- "12 s", "3 min", "5 h", "2 d".
function M.ago(seconds: number): string
	local s = math.max(0, seconds)
	if s < 60 then
		return tostring(math.floor(s)) .. " s"
	elseif s < 3600 then
		return tostring(math.floor(s / 60)) .. " min"
	elseif s < 86400 then
		return tostring(math.floor(s / 3600)) .. " h"
	end
	return tostring(math.floor(s / 86400)) .. " d"
end

-- A duration as a projection reads it, rounded to its largest units and
-- never under a minute: "3 d 20 h", "14 h", "40 min".
function M.approx(seconds: number): string
	local minutes = math.max(1, math.round(seconds / 60))
	if minutes < 60 then
		return tostring(minutes) .. " min"
	end
	local hours = math.round(seconds / 3600)
	if hours < 24 then
		return tostring(hours) .. " h"
	end
	local days, rest = hours // 24, hours % 24
	return tostring(days) .. " d" .. (if rest > 0 then " " .. tostring(rest) .. " h" else "")
end

local function parse(iso: any): number?
	if type(iso) ~= "string" then
		return nil
	end
	return util.parse_iso(iso)
end

function M.new(now: number, localtime: (t: number) -> { [string]: any }): F
	-- "18:59" within a day of `now`, "Tue 18:59" while the weekday can only
	-- mean one day, else "Jan 22 18:59", in local time.
	local function reset(iso: any): string?
		local t = parse(iso)
		if t == nil then
			return nil
		end
		local lt = localtime(t)
		local clock = string.format("%02d:%02d", lt.hour, lt.min)
		if math.abs(t - now) < 86400 then
			return clock
		end
		if math.abs(t - now) < 6 * DAY_SECONDS then
			return (WEEKDAYS[lt.wday] or "?") .. " " .. clock
		end
		return (MONTHS[lt.month] or "?") .. " " .. tostring(lt.day) .. " " .. clock
	end

	-- Always show the local date, including for a reset later today.
	local function reset_date(t: number): string
		local lt = localtime(t)
		return string.format(
			"%s, %s %d · %02d:%02d",
			WEEKDAYS[lt.wday] or "?",
			MONTHS[lt.month] or "?",
			lt.day,
			lt.hour,
			lt.min
		)
	end

	-- "Nov 10". A reporting cycle's bounds are UTC midnights, so are its dates.
	local function cycle(iso: any): string?
		local t = parse(iso)
		return if t ~= nil then utc_day(t // DAY_SECONDS) else nil
	end

	local function spend_status(credits: any): (number?, boolean, boolean)
		local spent = util.finite(credits.spent_usd)
		if spent == nil then
			return nil, false, false
		end
		local ended = util.has_elapsed(credits.cycle_end, now)
		return spent, credits.state == "ok" and not ended, ended
	end

	-- What a spend record reads, or nil without an amount; zero is one. The
	-- period shows the UTC start date and, once ended, the UTC end date.
	local function spend(credits: any): Spend?
		local spent, current, ended = spend_status(credits)
		if spent == nil then
			return nil
		end
		local from = cycle(credits.cycle_start)
		local to = if ended then cycle(credits.cycle_end) else nil
		local amount = M.money(spent)
		return {
			amount = if current then amount else T.last_reading(amount),
			current = current,
			period = if from == nil then nil elseif to ~= nil then T.spend.ended(from, to) else T.spend.since(from),
		}
	end

	-- How long ago `iso` was ("3 min"), or nil when it is no time.
	local function since(iso: any): string?
		local t = parse(iso)
		return if t ~= nil then M.ago(now - t) else nil
	end

	-- Time until a future moment, in the largest useful units.
	local function within(seconds: number): string
		if seconds < 60 then
			return WITHIN_MINUTE
		end
		local minutes = math.floor(seconds / 60)
		local days, hours, mins = minutes // 1440, (minutes // 60) % 24, minutes % 60
		local parts: { string } = {}
		if days > 0 then
			table.insert(parts, tostring(days) .. " d")
		end
		if hours > 0 then
			table.insert(parts, tostring(hours) .. " h")
		end
		if days == 0 and mins > 0 then
			table.insert(parts, tostring(mins) .. " min")
		end
		return "in " .. table.concat(parts, " ")
	end
	local function countdown(iso: any): string?
		local t = parse(iso)
		return if t ~= nil and t > now then within(t - now) else nil
	end

	-- "resets Tue 18:59", or nil without a reset time.
	local function resets_suffix(iso: any): string?
		local text = reset(iso)
		return if text ~= nil then T.resets(text) else nil
	end

	-- "Tue 18:59", "Tue", "18:00" and "Jan 22" for a moment, in local time.
	local function stamp(t: number): string
		local lt = localtime(t)
		return (WEEKDAYS[lt.wday] or "?") .. " " .. string.format("%02d:%02d", lt.hour, lt.min)
	end
	local function weekday(t: number): string
		return WEEKDAYS[localtime(t).wday] or "?"
	end
	local function hour(t: number): string
		return string.format("%02d:00", localtime(t).hour)
	end
	local function date(t: number): string
		local lt = localtime(t)
		return (MONTHS[lt.month] or "?") .. " " .. tostring(lt.day)
	end

	return {
		now = now,
		money = M.money,
		number = M.number,
		reset = reset,
		reset_date = reset_date,
		cycle = cycle,
		spend = spend,
		has_daily_spend = function(credits: any): boolean
			local _, current = spend_status(credits)
			return current and daily_start(credits) ~= nil
		end,
		ago = M.ago,
		since = since,
		countdown = countdown,
		within = within,
		resets_suffix = resets_suffix,
		stamp = stamp,
		weekday = weekday,
		hour = hour,
		date = date,
		approx = M.approx,
		level = M.level,
		window_label = M.window_label,
		state_text = M.state_text,
		vendor_name = M.vendor_name,
		vendor_icon = M.vendor_icon,
		account_name = M.account_name,
		source_description = M.source_description,
		issue_hint = M.issue_hint,
	}
end

return M
