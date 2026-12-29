--!strict
-- Versioned display-only cache with explicit field whitelists
-- (port of ai_limits/cache.py `_safe_cache`). Applied on every read and write.

local types = require("./types")
local util = require("./util")

type Cache = types.Cache

local cache = {}

local function set(names: { string }): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for _, name in names do
		out[name] = true
	end
	return out
end

cache.COMMON_FIELDS = set({ "vendor", "binding", "state", "reason", "http_status", "attempted_at", "fetched_at" })
cache.LIMIT_FIELDS = set({
	"plan", "windows", "banked_resets", "codex_credits", "reading_source", "manual_attempted_at",
	"background_usage_attempted_at", "claude_login", "claude_snapshot_after",
})
cache.CREDIT_FIELDS = set({
	"provider",
	"key_name",
	"key_service",
	"spent_usd",
	"cycle_start",
	"cycle_end",
	"data_as_of",
	"daily_from",
	"daily_usd",
})
cache.BALANCE_FIELDS = set({ "key_name", "key_service", "balance_usd" })
cache.WINDOW_FIELDS = set({ "kind", "model", "seconds", "used_pct", "reset_at", "read_at" })
cache.CODEX_CREDIT_FIELDS = set({ "balance", "unlimited" })

-- The data fields a source key may carry, or nil for an unknown key.
function cache.fields_for(key: string): { [string]: boolean }?
	if key == "openrouter" then
		return cache.BALANCE_FIELDS
	elseif string.sub(key, -7) == ":limits" then
		return cache.LIMIT_FIELDS
	elseif string.sub(key, -8) == ":credits" then
		return cache.CREDIT_FIELDS
	end
	return nil
end

function cache.empty(): Cache
	return { schema = 1, sources = {} }
end

local function pick(record: { [any]: any }, ...: { [string]: boolean }): { [string]: any }
	local allowed = { ... }
	local out: { [string]: any } = {}
	for key, value in record do
		if type(key) == "string" then
			for _, fields in allowed do
				if fields[key] then
					out[key] = value
					break
				end
			end
		end
	end
	return out
end

-- A whitelisted copy of `raw`: non-tables, other schemas and caches without a
-- sources table are empty; unknown keys, fields and nested fields are dropped.
function cache.safe(raw: any): Cache
	if type(raw) ~= "table" or raw.schema ~= 1 or type(raw.sources) ~= "table" then
		return cache.empty()
	end
	local sources: { [string]: { [string]: any } } = {}
	for key, record in raw.sources do
		if type(key) ~= "string" or not util.is_object(record) then
			continue
		end
		local fields = cache.fields_for(key)
		if fields == nil then
			continue
		end
		local safe = pick(record, cache.COMMON_FIELDS, fields)
		if not util.is_binding(safe.binding) then
			safe.binding = nil
		end
		if safe.reading_source ~= "claude-usage" or safe.vendor ~= "claude" then
			safe.reading_source = nil
		end
		if safe.vendor ~= "claude" or util.parse_iso(safe.manual_attempted_at) == nil then
			safe.manual_attempted_at = nil
		end
		if safe.vendor ~= "claude" or util.parse_iso(safe.background_usage_attempted_at) == nil then
			safe.background_usage_attempted_at = nil
		end
		if safe.vendor ~= "claude" or not util.is_binding(safe.claude_login) then
			safe.claude_login = nil
		end
		if safe.vendor ~= "claude" or util.parse_iso(safe.claude_snapshot_after) == nil then
			safe.claude_snapshot_after = nil
		end
		if safe.daily_usd ~= nil then
			safe.daily_usd = util.numbers(safe.daily_usd)
		end
		if safe.windows ~= nil then
			local windows = safe.windows
			local kept: { { [string]: any } } = {}
			if util.is_list(windows) then
				for index = 1, #windows do
					local window = windows[index]
					if util.is_object(window) then
						table.insert(kept, pick(window, cache.WINDOW_FIELDS))
					end
				end
			end
			safe.windows = kept
		end
		if safe.codex_credits ~= nil then
			safe.codex_credits = if util.is_object(safe.codex_credits)
				then pick(safe.codex_credits, cache.CODEX_CREDIT_FIELDS)
				else nil
		end
		sources[key] = safe
	end
	return { schema = 1, sources = sources }
end

return cache
