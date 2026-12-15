--!strict
-- K1 settings validation without reading credentials (port of ai_limits/settings.py).

local plans = require("./plans")
local types = require("./types")
local util = require("./util")

type AccountSpec = types.AccountSpec
type InvalidAccount = types.InvalidAccount
type Entry = types.Entry
type Credits = types.Credits
type Intervals = types.Intervals
type Issue = types.Issue
type KeyRef = types.KeyRef
type Settings = types.Settings

local settings = {}

settings.MAX_ACCOUNTS = 8
settings.DEFAULT_KEYS = {
	claude = "AI_LIMITS_ANTHROPIC_ADMIN_KEY",
	codex = "AI_LIMITS_OPENAI_ADMIN_KEY",
}

local ACCOUNT_FIELDS = {
	id = true,
	vendor = true,
	label = true,
	plan = true,
	config_dir = true,
	codex_home = true,
	codex_bin = true,
	credits = true,
}
local CREDIT_FIELDS = { grant_usd = true, cycle_day = true, admin_key = true }
local TOP_LEVEL_FIELDS = { accounts = true, openrouter = true, intervals = true, keys = true }
local KEY_FIELDS = { service = true, account = true }
local INTERVAL_NAMES = { "windows", "costs", "balance" }

function settings.default_intervals(): Intervals
	return { windows = 300, costs = 1800, balance = 300 }
end

-- Account ids double as Tern widget ids: ^[a-z][a-z0-9-]{0,31}$.
function settings.valid_id(value: any): boolean
	return type(value) == "string"
		and #value >= 1
		and #value <= 32
		and string.match(value, "^[a-z][a-z0-9%-]*$") ~= nil
end

local function valid_key_name(value: any): boolean
	return type(value) == "string" and #value >= 2 and #value <= 64 and string.match(value, "^[A-Z][A-Z0-9_]+$") ~= nil
end

local function valid_label(value: any): boolean
	if type(value) ~= "string" then
		return false
	end
	local length = utf8.len(util.trim(value))
	return length ~= nil and length >= 1 and length <= 40
end

-- A Keychain service or account name: 1–255 bytes, no control characters.
local function valid_keychain_name(value: any): boolean
	return type(value) == "string" and #value >= 1 and #value <= 255 and string.find(value, "%c") == nil
end

local function is_integer(value: number): boolean
	return value == math.floor(value)
end

-- Keys of `raw` sorted as strings, so diagnostics do not depend on table order.
local function sorted_keys(raw: { [any]: any }): { string }
	local keys: { string } = {}
	for key in raw do
		table.insert(keys, tostring(key))
	end
	table.sort(keys)
	return keys
end

local function first_unknown_key(raw: { [any]: any }, allowed: { [string]: boolean }): string?
	for _, key in sorted_keys(raw) do
		if not allowed[key] then
			return key
		end
	end
	return nil
end

local function default_accounts(
	home: string,
	getenv: (string) -> string?,
	is_dir: (string) -> boolean
): { Entry }
	local entries: { Entry } = {}
	for _, default in { { "claude", "CLAUDE_CONFIG_DIR", ".claude" }, { "codex", "CODEX_HOME", ".codex" } } do
		local vendor, env_name, directory = default[1], default[2], default[3]
		local configured = getenv(env_name)
		if configured == "" then
			configured = nil
		end
		local expanded = util.expand_home(configured or ("~/" .. directory), home)
		if expanded ~= nil and is_dir(expanded) then
			local override = if configured ~= nil then expanded else nil
			local spec: AccountSpec = {
				kind = "account",
				id = vendor,
				vendor = vendor,
				label = "Default",
				config_dir = if vendor == "claude" then override else nil,
				codex_home = if vendor == "codex" then override else nil,
				credits = nil,
			}
			table.insert(entries, spec)
		end
	end
	return entries
end

-- Credits, an invalid field path, or nil for unconfigured credits. `keys`
-- maps key names to the Keychain items that hold them.
local function parse_credits(raw: any, vendor: string, keys: { [string]: KeyRef }): (Credits?, string?)
	if raw == nil then
		return nil, nil
	end
	if not util.is_object(raw) then
		return nil, "credits"
	end
	local unknown = first_unknown_key(raw, CREDIT_FIELDS)
	if unknown ~= nil then
		return nil, "credits." .. unknown
	end
	local grant = raw.grant_usd
	if type(grant) ~= "number" or not (grant > 0 and grant <= 100000) then
		return nil, "credits.grant_usd"
	end
	local day = raw.cycle_day
	if type(day) ~= "number" or not is_integer(day) or day < 1 or day > 31 then
		return nil, "credits.cycle_day"
	end
	local key_name = raw.admin_key
	if key_name == nil then
		key_name = settings.DEFAULT_KEYS[vendor]
	end
	if not valid_key_name(key_name) then
		return nil, "credits.admin_key"
	end
	return { grant_usd = grant, cycle_day = day, key_name = key_name, keychain = keys[key_name] }, nil
end

-- A validated account or the first invalid field path.
local function configured_account(
	raw: { [any]: any },
	identifier: string,
	vendor: string?,
	label: string,
	home: string,
	keys: { [string]: KeyRef }
): (AccountSpec?, string?)
	if vendor == nil then
		return nil, "vendor"
	end
	local raw_label = raw.label
	if raw_label == nil then
		raw_label = identifier
	end
	if not valid_label(raw_label) then
		return nil, "label"
	end
	local unknown = first_unknown_key(raw, ACCOUNT_FIELDS)
	if unknown ~= nil then
		return nil, unknown
	end
	local plan = plans.label(vendor, raw.plan)
	if raw.plan ~= nil and plan == nil then
		return nil, "plan"
	end
	local is_claude = vendor == "claude"
	local path_field = if is_claude then "config_dir" else "codex_home"
	local wrong_field = if is_claude then "codex_home" else "config_dir"
	if raw[wrong_field] ~= nil then
		return nil, wrong_field
	end
	local raw_path = raw[path_field]
	local path = util.expand_home(raw_path, home)
	if raw_path ~= nil and path == nil then
		return nil, path_field
	end
	local bin = util.expand_home(raw.codex_bin, home)
	if raw.codex_bin ~= nil and (is_claude or bin == nil) then
		return nil, "codex_bin"
	end
	local credits, credits_error = parse_credits(raw.credits, vendor, keys)
	if credits_error ~= nil then
		return nil, credits_error
	end
	return {
		kind = "account",
		id = identifier,
		vendor = vendor,
		label = label,
		plan = plan,
		config_dir = if is_claude then path else nil,
		codex_home = if is_claude then nil else path,
		codex_bin = bin,
		credits = credits,
	},
		nil
end

local function invalid(identifier: string, vendor: string?, label: string, field: string?, reason: string): InvalidAccount
	return { kind = "invalid", id = identifier, vendor = vendor, label = label, field = field, reason = reason }
end

local function parse_account(raw: any, index: number, seen: { [string]: boolean }, home: string, keys: { [string]: KeyRef }): Entry
	local identifier = "#" .. index
	local reason = if index > settings.MAX_ACCOUNTS then "too-many-accounts" else "invalid-config"
	if not util.is_object(raw) then
		return invalid(identifier, nil, identifier, nil, reason)
	end
	local raw_id = raw.id
	local valid_id = settings.valid_id(raw_id) and not seen[raw_id]
	if valid_id then
		identifier = raw_id
		seen[identifier] = true
	end
	local raw_vendor = raw.vendor
	local vendor: string? = if raw_vendor == "claude" or raw_vendor == "codex" then raw_vendor else nil
	local raw_label = raw.label
	if raw_label == nil then
		raw_label = identifier
	end
	local label = if valid_label(raw_label) then util.trim(raw_label) else identifier
	if index > settings.MAX_ACCOUNTS then
		return invalid(identifier, vendor, label, if valid_id then nil else "id", reason)
	end
	if not valid_id then
		return invalid(identifier, vendor, label, "id", reason)
	end
	local spec, field = configured_account(raw, identifier, vendor, label, home, keys)
	if spec ~= nil then
		return spec
	end
	return invalid(identifier, vendor, label, field, reason)
end

local function parse_intervals(raw: any): (Intervals, { Issue })
	local values = settings.default_intervals()
	if raw == nil then
		return values, {}
	end
	if not util.is_object(raw) then
		return values, { { field = "intervals", reason = "invalid-value" } }
	end
	local issues: { Issue } = {}
	for _, key in sorted_keys(raw) do
		local value = raw[key]
		if table.find(INTERVAL_NAMES, key) == nil then
			table.insert(issues, { field = "intervals." .. key, reason = "unknown-key" })
		elseif type(value) ~= "number" or not is_integer(value) or value < 60 or value > 86400 then
			table.insert(issues, { field = "intervals." .. key, reason = "invalid-value" })
		elseif key == "windows" then
			values.windows = value
		elseif key == "costs" then
			values.costs = value
		else
			values.balance = value
		end
	end
	return values, issues
end

-- `keys`: key name → { service, account? } of the Keychain item that holds
-- the key. An invalid entry is reported and left out, so that key falls back
-- to service "tern-ai-limits".
local function parse_keys(raw: any): ({ [string]: KeyRef }, { Issue })
	local keys: { [string]: KeyRef } = {}
	if raw == nil then
		return keys, {}
	end
	if not util.is_object(raw) then
		return keys, { { field = "keys", reason = "invalid-value" } }
	end
	local issues: { Issue } = {}
	for _, name in sorted_keys(raw) do
		local entry = raw[name]
		local field = "keys." .. name
		if not valid_key_name(name) or not util.is_object(entry) then
			table.insert(issues, { field = field, reason = "invalid-value" })
			continue
		end
		local unknown = first_unknown_key(entry, KEY_FIELDS)
		if unknown ~= nil then
			table.insert(issues, { field = field .. "." .. unknown, reason = "unknown-key" })
		elseif not valid_keychain_name(entry.service) then
			table.insert(issues, { field = field .. ".service", reason = "invalid-value" })
		elseif entry.account ~= nil and not valid_keychain_name(entry.account) then
			table.insert(issues, { field = field .. ".account", reason = "invalid-value" })
		else
			keys[name] = { service = entry.service, account = entry.account }
		end
	end
	return keys, issues
end

-- Parses K1 settings without raising for invalid configuration.
-- `raw` is the decoded config object.
function settings.parse(
	raw: { [any]: any },
	home: string,
	getenv: (string) -> string?,
	is_dir: (string) -> boolean
): Settings
	local issues: { Issue } = {}
	local keys, key_issues = parse_keys(raw.keys)
	local entries: { Entry }
	local raw_accounts = raw.accounts
	if raw_accounts == nil then
		entries = default_accounts(home, getenv, is_dir)
	elseif not util.is_list(raw_accounts) then
		entries = {}
		table.insert(issues, { field = "accounts", reason = "not-a-list" })
	else
		entries = {}
		local seen: { [string]: boolean } = {}
		for index = 1, #raw_accounts do
			table.insert(entries, parse_account(raw_accounts[index], index, seen, home, keys))
		end
	end

	local openrouter = raw.openrouter
	if openrouter ~= nil and type(openrouter) ~= "boolean" then
		openrouter = nil
		table.insert(issues, { field = "openrouter", reason = "invalid-value" })
	end

	local intervals, interval_issues = parse_intervals(raw.intervals)
	for _, issue in interval_issues do
		table.insert(issues, issue)
	end
	for _, issue in key_issues do
		table.insert(issues, issue)
	end

	for _, key in sorted_keys(raw) do
		if not TOP_LEVEL_FIELDS[key] then
			table.insert(issues, { field = key, reason = "unknown-key" })
		end
	end

	return { entries = entries, openrouter = openrouter, intervals = intervals, issues = issues, keys = keys }
end

return settings
