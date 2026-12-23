-- Secrets, tokens and paths never reach the cache, the payload, logs or argv
-- (port of tests/test_cache_privacy.py, R14).

local serde = require("@lune/serde")
local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local json = require("./support/json")
local cache = require("../lib/cache")
local engine_mod = require("../lib/engine")

local STORE_ERROR = "/home/test/secret/kv.json: denied"

local function sensitive(sc: any): { string }
	local values = table.clone(sc.sensitive)
	table.insert(values, STORE_ERROR)
	return values
end

local function assert_clean(label: string, text: string, values: { string })
	for _, value in values do
		t.falsy(string.find(text, value, 1, true), label .. " contains " .. value)
	end
end

t.test("privacy: the scenario cache, payload, logs and argv hold no secrets or paths", function()
	local sc = fixture.scenario()
	local engine = engine_mod.Engine.new(sc.deps, sc.store)
	engine:refresh("force")
	local values = sensitive(sc)
	assert_clean("stored cache", sc.store.text, values)
	assert_clean("cache", serde.encode("json", engine.cache), values)
	assert_clean("payload", serde.encode("json", engine.payload), values)
	assert_clean("logs", table.concat(sc.deps.calls.warn, "\n"), values)
	for _, call in sc.deps.calls.run do
		assert_clean("argv", table.concat(call.argv, " "), values)
	end
	for _, call in sc.deps.calls.spawn do
		assert_clean("Codex argv", table.concat(call.argv, " "), values)
	end
	for key, record in engine.cache.sources do
		local fields = cache.fields_for(key)
		t.truthy(fields, key)
		for field in record do
			t.truthy(cache.COMMON_FIELDS[field] or (fields :: any)[field], key .. "." .. field)
		end
	end
	t.eq(cache.safe(sc.store.saved()), cache.safe(engine.cache))
end)

t.test("privacy: a failing store's error text never leaves the store", function()
	local sc = fixture.scenario()
	sc.store.load_cache = function()
		return nil, STORE_ERROR
	end
	sc.store.save_cache = function()
		return STORE_ERROR
	end
	local engine = engine_mod.Engine.new(sc.deps, sc.store)
	engine:refresh("force")
	local values = sensitive(sc)
	assert_clean("payload", serde.encode("json", engine.payload), values)
	assert_clean("logs", table.concat(sc.deps.calls.warn, "\n"), values)
	local issues = engine.payload.config_issues
	t.eq(issues[#issues], { field = "kv.json", reason = "storage-error" })
end)

t.test("privacy: whitelists filter outer and nested data without touching the input", function()
	local raw = {
		schema = 1,
		token = "private-token",
		sources = {
			["claude:limits"] = {
				vendor = "claude",
				state = "ok",
				token = "private-token",
				config_dir = "/private/path",
				binding = "/private/path",
				windows = {
					{ kind = "week", used_pct = 12.0, token = "private-token", remaining_pct = 88 },
				},
				extra_usage = { used = 0.0, limit = 10.0, currency = "USD", secret = "private-token" },
				codex_credits = { balance = 2.0, unlimited = false, raw = "private-token" },
				balance_usd = 99,
			},
			["claude:credits"] = {
				vendor = "claude",
				state = "ok",
				provider = "anthropic",
				grant_usd = 100.0,
				remaining_usd = 42.0,
				over_grant = false,
				spent_usd = 58.0,
				daily_from = "2026-10-03T00:00:00Z",
				daily_usd = { 58.0, "private-token" },
				secret = "private-token",
				windows = {},
			},
			openrouter = { vendor = "openrouter", state = "ok", balance_usd = 5.0, key = "private-token", plan = "private-token" },
			unknown = { vendor = "claude", token = "private-token" },
		},
	}
	local store = fake.store(fake.deps())
	store.save_cache(raw)
	t.falsy(string.find(store.text, "private", 1, true), store.text)
	local loaded = cache.safe(store.saved())
	t.eq(loaded.sources.unknown, nil)
	t.eq(loaded.sources["claude:limits"], {
		vendor = "claude",
		state = "ok",
		windows = { { kind = "week", used_pct = 12.0 } },
		codex_credits = { balance = 2.0, unlimited = false },
	})
	t.eq(loaded.sources["claude:credits"], { vendor = "claude", state = "ok", provider = "anthropic", spent_usd = 58.0, daily_from = "2026-10-03T00:00:00Z" })
	t.eq(loaded.sources.openrouter, { vendor = "openrouter", state = "ok", balance_usd = 5.0 })
	t.eq(raw.sources["claude:limits"].token, "private-token", "input untouched")
	t.eq(raw.sources["claude:limits"].windows[1].token, "private-token", "input untouched")
end)

t.test("privacy: missing, corrupt and wrong-schema caches are empty", function()
	local empty = { schema = 1, sources = {} }
	for _, value in { false, "x", 42, {}, { schema = 2, sources = {} }, { schema = 1 }, { schema = 1, sources = "x" } } do
		t.eq(cache.safe(value or nil), empty, json.encode(value))
	end
	local kept = cache.safe({ schema = 1, sources = { ["a:limits"] = { vendor = "claude", windows = "x", extra_usage = 3 } } })
	t.eq(kept, {
		schema = 1,
		sources = { ["a:limits"] = { vendor = "claude", windows = {} } },
	})
end)
