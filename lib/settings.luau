--!strict
-- K1 settings validation without reading credentials (port of ai_limits/settings.py).

local plans = require("./plans")
local secrets = require("./secrets")
local types = require("./types")
local util = require("./util")
local openrouter = require("./sources/openrouter")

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

-- The default key names belong to their providers, and so do their default
-- Keychain items and any item `keys` names for them: no other provider
-- receives a key from one of these.
local RESERVED_KEYS = {
	{ provider = "anthropic", name = settings.DEFAULT_KEYS.claude },
	{ provider = "openai", name = settings.DEFAULT_KEYS.codex },
	{ provider = "openrouter", name = openrouter.KEY_NAME },
}

-- The account fields only some vendors take. Google and Kimi have no spend
-- report, and AI Limits reads the one login their CLIs use by default.
local VENDOR_FIELDS: { [string]: { [string]: boolean } } = {
	claude = { config_dir = true, credits = true },
	codex = { codex_home = true, codex_bin = true, credits = true },
	antigravity = { fold_models = true },
	kimi = {},
}
local OPTIONAL_FIELDS = { "codex_home", "config_dir", "codex_bin", "credits", "fold_models" }

local ACCOUNT_FIELDS = {
	id = true,
	vendor = true,
	label = true,
	plan = true,
	config_dir = true,
	codex_home = true,
	codex_bin = true,
	credits = true,
	fold_models = true,
}
-- Older configs may still contain grant_usd. It no longer affects spend.
local CREDIT_FIELDS = { grant_usd = true, cycle_day = true, admin_key = true }
local TOP_LEVEL_FIELDS = { accounts = true, openrouter = true, intervals = true, keys = true, columns = true }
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
	for _, default in {
		{ "claude", "CLAUDE_CONFIG_DIR", ".claude" },
		{ "codex", "CODEX_HOME", ".codex" },
		{ "kimi", "KIMI_CODE_HOME", ".kimi-code" },
	} do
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
	local antigravity = util.expand_home("~/.gemini/antigravity-cli", home)
	if antigravity ~= nil and is_dir(antigravity) then
		local spec: AccountSpec = { kind = "account", id = "antigravity", vendor = "antigravity", label = "Default" }
		table.insert(entries, spec)
	end
	return entries
end

-- Spend settings, an invalid field path, or nil if unconfigured. `keys`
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
	return { cycle_day = day, key_name = key_name, keychain = keys[key_name] }, nil
end

-- A validated account or the first invalid field path. Spend is optional:
-- an invalid credits block becomes the account's `credits_issue`, so only
-- the spend report stops while the limits keep updating.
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
	for _, field in OPTIONAL_FIELDS do
		if raw[field] ~= nil and not VENDOR_FIELDS[vendor][field] then
			return nil, field
		end
	end
	local paths: { [string]: string? } = {}
	for _, field in { "config_dir", "codex_home", "codex_bin" } do
		paths[field] = util.expand_home(raw[field], home)
		if raw[field] ~= nil and paths[field] == nil then
			return nil, field
		end
	end
	if raw.fold_models ~= nil and type(raw.fold_models) ~= "boolean" then
		return nil, "fold_models"
	end
	local credits, credits_field = parse_credits(raw.credits, vendor, keys)
	return {
		kind = "account",
		id = identifier,
		vendor = vendor,
		label = label,
		plan = plan,
		config_dir = paths.config_dir,
		codex_home = paths.codex_home,
		codex_bin = paths.codex_bin,
		fold_models = raw.fold_models,
		credits = credits,
		credits_issue = if credits_field ~= nil then { field = credits_field, reason = "invalid-config" } else nil,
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
	local vendor: string? = if type(raw_vendor) == "string" and VENDOR_FIELDS[raw_vendor] ~= nil then raw_vendor else nil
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

-- A key one provider would receive (for an account's spend or the
-- OpenRouter balance), or a Keychain item reserved for a provider.
type Claim = { provider: string, item: KeyRef, spec: AccountSpec?, balance: boolean?, shared: boolean? }

-- The Keychain item key `name` is read from (see secrets.argv).
local function item_for(name: string, keys: { [string]: KeyRef }): KeyRef
	return keys[name] or { service = secrets.SERVICE, account = name }
end

-- Whether two Keychain items may be one generic password. An item without
-- an account is the first one its service finds, so it may be any item of
-- that service. Keychain matching may ignore case, so case is ignored here.
local function may_be_same(a: KeyRef, b: KeyRef): boolean
	local x, y = a.account, b.account
	return string.lower(a.service) == string.lower(b.service)
		and (x == nil or y == nil or string.lower(x) == string.lower(y))
end

-- Keeps every key with one provider before anything reads it. A key name
-- resolves to a single item, so comparing items also covers one name used
-- for two providers and two names for one item. When two providers may
-- claim the same item, no key involved is read: an account's spend gets a
-- `credits_issue` in place of its `credits`. Accounts of one provider may
-- share a key. Returns whether the OpenRouter balance's key is ambiguous.
local function separate_keys(entries: { Entry }, keys: { [string]: KeyRef }, balance: boolean): boolean
	local claims: { Claim } = {}
	for _, entry in entries do
		if entry.kind == "account" then
			local spec = entry :: AccountSpec
			local credits = spec.credits
			if credits ~= nil then
				table.insert(claims, {
					provider = if spec.vendor == "claude" then "anthropic" else "openai",
					item = item_for(credits.key_name, keys),
					spec = spec,
				})
			end
		end
	end
	if balance then
		table.insert(claims, { provider = "openrouter", item = item_for(openrouter.KEY_NAME, keys), balance = true })
	end
	for _, reserved in RESERVED_KEYS do
		table.insert(claims, { provider = reserved.provider, item = { service = secrets.SERVICE, account = reserved.name } })
		local mapped = keys[reserved.name]
		if mapped ~= nil then
			table.insert(claims, { provider = reserved.provider, item = mapped })
		end
	end
	for i, a in claims do
		for j = i + 1, #claims do
			local b = claims[j]
			if a.provider ~= b.provider and may_be_same(a.item, b.item) then
				a.shared, b.shared = true, true
			end
		end
	end
	local balance_shared = false
	for _, claim in claims do
		local spec = claim.spec
		if not claim.shared then
			continue
		elseif spec ~= nil then
			spec.credits = nil
			spec.credits_issue = { field = "credits.admin_key", reason = "key-conflict" }
		elseif claim.balance then
			balance_shared = true
		end
	end
	return balance_shared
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

	local balance = raw.openrouter
	if balance ~= nil and type(balance) ~= "boolean" then
		balance = nil
		table.insert(issues, { field = "openrouter", reason = "invalid-value" })
	end
	if separate_keys(entries, keys, balance ~= false) then
		-- No balance until the OpenRouter key has a Keychain item of its own.
		balance = false
		table.insert(issues, { field = "openrouter", reason = "key-conflict" })
	end

	-- panel.css has a grid and a panel width for each of these.
	local columns = raw.columns
	if columns ~= nil and columns ~= 2 and columns ~= 3 and columns ~= 4 then
		columns = nil
		table.insert(issues, { field = "columns", reason = "invalid-value" })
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

	return { entries = entries, openrouter = balance, intervals = intervals, columns = columns, issues = issues, keys = keys }
end

return settings
