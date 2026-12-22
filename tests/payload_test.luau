-- The K4 payload (port of tests/test_payload.py).

local t = require("./support/t")
local fixture = require("./support/fixture")
local util = require("../lib/util")
local settings_mod = require("../lib/settings")
local cache_mod = require("../lib/cache")
local payload = require("../lib/payload")
local engine_mod = require("../lib/engine")

local NOW = fixture.NOW

local function parse(raw: any): any
	return settings_mod.parse(raw, fixture.HOME, function()
		return nil
	end, function()
		return false
	end)
end

local function build(settings: any, cache: any, opts: any?): any
	local o = opts or {}
	return payload.build(settings, cache, o.now or NOW, o.refreshing == true, o.openrouter_available == true, o.extra or {})
end

local function with(base: any, changes: any): any
	local copy = table.clone(base)
	for key, value in changes do
		copy[key] = if value == "nil" then nil else value
	end
	return copy
end

-- The scenario's settings and the cache after one forced refresh.
local function refreshed(): (any, any)
	local sc = fixture.scenario()
	local engine = engine_mod.Engine.new(sc.deps, sc.store)
	engine:refresh("force")
	return parse(sc.raw), engine.cache
end

local function empty_cache(): any
	return { schema = 1, sources = {} }
end

t.test("payload: summary ties, future resets, rounding and failed sources", function()
	local settings = parse(fixture.scenario().raw)
	local early, late = util.iso_utc(NOW + 10), util.iso_utc(NOW + 20)
	local attempted = util.iso_utc(NOW)
	local function record(state: string, windows: any): any
		return { vendor = "claude", state = state, attempted_at = attempted, windows = windows }
	end
	local function window(used: number, reset: string?): any
		return { kind = "week", used_pct = used, reset_at = reset }
	end
	local cache = {
		schema = 1,
		sources = {
			["claude:limits"] = record("ok", {
				window(89, late),
				window(89, early),
				window(12.34, nil),
				window(99, util.iso_utc(NOW)),
			}),
			["claude-ent:limits"] = record("no-session", { window(50, util.iso_utc(NOW + 5)) }),
			["claude-alt:limits"] = record("error", { window(99, util.iso_utc(NOW + 1)) }),
			openrouter = { vendor = "openrouter", state = "error", balance_usd = 100.0 },
		},
	}
	local out = build(settings, cache)
	t.eq(out.summary.tightest.reset_at, early)
	t.eq(out.summary.tightest.remaining_pct, 11.0)
	t.eq(out.summary.next_reset.account_id, "claude-ent")
	t.eq(out.summary.next_reset.remaining_pct, nil)
	t.eq(out.summary.next_reset.reset_at, util.iso_utc(NOW + 5))
	t.eq(out.accounts[1].limits.windows[3].remaining_pct, 87.7)
	t.eq(out.accounts[1].limits.windows[3].used_pct, 12.3)
	t.eq(out.accounts[1].limits.windows[4].remaining_pct, 1, "elapsed readings stay available as history")
	t.eq(out.summary.openrouter_usd, nil)
	t.eq(out.balances[1].balance_usd, 100.0)
end)

t.test("payload: the age of a Claude snapshot controls its summary, not the last attempt", function()
	local settings = parse(fixture.scenario().raw)
	local cache = empty_cache()
	local session = { kind = "session", used_pct = 78, reset_at = util.iso_utc(NOW + 3600) }
	local claude_limits = {
		vendor = "claude", state = "ok", windows = { session },
		fetched_at = util.iso_utc(NOW), attempted_at = util.iso_utc(NOW + 299),
	}
	cache.sources["claude:limits"] = claude_limits
	cache.sources["codex:limits"] = {
		vendor = "codex", state = "ok", fetched_at = util.iso_utc(NOW),
		windows = { { kind = "week", used_pct = 40, reset_at = util.iso_utc(NOW + 7200) } },
	}

	local fresh = build(settings, cache, { now = NOW + 299 })
	t.eq(fresh.summary.tightest.remaining_pct, 22)
	t.eq(fresh.summary.next_reset.account_id, "claude")

	local stale = build(settings, cache, { now = NOW + 300 })
	t.eq(stale.summary.tightest.account_id, "codex", "Codex is not subject to the snapshot age limit")
	t.eq(stale.summary.next_reset.account_id, "codex")
	t.eq(stale.accounts[1].limits.windows[1].remaining_pct, 22, "the last reading is retained")

	session.used_pct = 100
	claude_limits.fetched_at = util.iso_utc(NOW + 300)
	local updated = build(settings, cache, { now = NOW + 300 })
	t.eq(updated.summary.tightest.remaining_pct, 0)
	t.eq(updated.summary.next_reset.account_id, "claude")
end)

t.test("payload: a new reporting cycle is due without erasing the prior cycle's spend", function()
	local settings, cache = refreshed()
	local claude_cycle = cache.sources["claude:credits"]
	claude_cycle.cycle_end = util.iso_utc(NOW + 60)
	t.falsy(build(settings, cache, { now = NOW + 59 }).due, "the current cycle is not due yet")
	local out = build(settings, cache, { now = NOW + 60 })
	t.truthy(out.due, "the new cycle is due even though it was read a minute ago")
	t.eq(out.accounts[1].credits.spent_usd, claude_cycle.spent_usd, "the prior reading is still attributable to its cycle")
	t.eq(out.accounts[1].credits.cycle_end, claude_cycle.cycle_end)
end)

t.test("payload: an empty cache has null unread sources and the configured balance", function()
	local settings = parse(fixture.scenario().raw)
	local out = build(settings, empty_cache(), { refreshing = true })
	t.truthy(out.refreshing)
	t.truthy(out.due)
	t.eq(out.updated_at, nil)
	t.eq(out.accounts[1].limits.state, nil)
	t.eq(out.accounts[1].credits.state, nil)
	t.eq(out.accounts[1].limits.windows, {})
	t.eq(out.accounts[1].limits.store, nil)
	t.eq(out.accounts[3].credits.state, "not-configured")
	t.eq(out.accounts[3].credits.provider, "anthropic")
	t.eq(out.accounts[6].credits, nil)
	t.eq(out.balances[1].state, nil)
	t.eq(out.balances[1].id, "openrouter")
	t.eq(out.summary.tightest, nil)
	t.eq(out.summary.next_reset, nil)
	t.eq(out.summary.credits, nil)
	t.eq(out.summary.openrouter_usd, nil)
	t.eq(out.config_issues, { { field = "intervals.costs", reason = "invalid-value" } })
end)

t.test("payload: current settings control order, labels and vendor matching", function()
	local settings, cache = refreshed()
	local entries = settings.entries
	local changed = with(settings, {
		entries = { with(entries[5], { label = "Renamed" }), with(entries[1], { vendor = "codex" }) },
	})
	local out = build(changed, cache)
	t.eq({ out.accounts[1].id, out.accounts[2].id }, { "codex", "claude" })
	t.eq(out.accounts[1].label, "Renamed")
	t.eq(out.accounts[2].plan, nil)
	t.eq(out.accounts[2].limits.state, nil)
	t.eq(out.accounts[2].credits.state, nil)
	t.eq(out.summary.providers, 1)
	t.eq(out.summary.tightest.account_id, "codex")
	t.truthy(out.due)
end)

t.test("payload: a configured plan takes precedence and doesn't require a limits reading", function()
	local settings, cache = refreshed()
	local claude, codex = settings.entries[1], settings.entries[5]
	local changed = with(settings, { entries = {
		with(claude, { plan = "Ultra (20×)" }),
		with(codex, { plan = "Pro 100" }),
	} })
	local accounts = build(changed, cache).accounts
	t.eq(accounts[1].plan, "Ultra (20×)")
	t.eq(accounts[2].plan, "Pro 100")
	t.eq(build(changed, { sources = {} }).accounts[1].plan, "Ultra (20×)")
	t.eq(build(settings, cache).accounts[5].plan, "Pro 200")
end)

t.test("payload: due skips Keychain denials and timeouts but not HTTP timeouts", function()
	local settings, cache = refreshed()
	local later = NOW + 86400
	for _, case in { { "no-credentials", "keychain-denied" }, { "timeout", "keychain-timeout" } } do
		for _, record in cache.sources do
			record.state = case[1]
			record.reason = case[2]
		end
		t.falsy(build(settings, cache, { now = later }).due, case[2])
		cache.sources["claude:limits"].state = "timeout"
		cache.sources["claude:limits"].reason = nil
		t.truthy(build(settings, cache, { now = later }).due, case[2])
	end
end)

t.test("payload: OpenRouter auto mode uses the cache and false hides it", function()
	local settings, cache = refreshed()
	for _, case in { { nil, 1 }, { false, 0 }, { true, 1 } } do
		local changed = with(settings, { openrouter = if case[1] == nil then "nil" else case[1] })
		t.eq(#build(changed, cache).balances, case[2], tostring(case[1]))
	end
	local auto = with(settings, { openrouter = "nil", entries = {} })
	local out = build(auto, empty_cache())
	t.eq(out.balances, {})
	t.falsy(out.due)
end)

t.test("payload: an auto-detected OpenRouter key is due without a cached record", function()
	local settings = with(parse(fixture.scenario().raw), { entries = {}, openrouter = "nil" })
	local out = build(settings, empty_cache(), { openrouter_available = true })
	t.eq(#out.balances, 1)
	t.eq(out.balances[1].id, "openrouter")
	t.eq(out.balances[1].state, nil)
	t.truthy(out.due)
	local hidden = build(with(settings, { openrouter = false }), empty_cache(), { openrouter_available = true })
	t.eq(hidden.balances, {})
	t.falsy(hidden.due)
end)

t.test("payload: invalid-only accounts and no sources", function()
	local settings = parse({
		accounts = { { id = "bad", vendor = "codex", codex_home = "relative" } },
		openrouter = false,
	})
	local out = build(settings, empty_cache())
	t.eq(out.accounts[1].vendor, "codex")
	t.eq(out.accounts[1].limits.reason, "invalid-config")
	t.eq(out.accounts[1].limits.field, "codex_home")
	t.eq(out.summary.accounts, 0)
	t.eq(out.summary.providers, 0)
	t.falsy(out.due)
end)

t.test("payload: unusable spend settings show their error, never a cached reading", function()
	local _, cache = refreshed()
	local raw = fixture.scenario().raw
	raw.accounts[1].credits = { cycle_day = 0 }
	raw.accounts[5].credits = { cycle_day = 28, admin_key = "AI_LIMITS_ANTHROPIC_ADMIN_KEY" }
	local out = build(parse(raw), cache)
	local before = build(parse(fixture.scenario().raw), cache)
	t.eq(cache.sources["claude:credits"].spent_usd, 58, "a reading from the earlier settings is still cached")
	t.eq(out.accounts[1].credits, { state = "error", reason = "invalid-config", field = "credits.cycle_day", provider = "anthropic" })
	t.eq(out.accounts[5].credits, { state = "error", reason = "key-conflict", field = "credits.admin_key", provider = "openai" })
	t.eq(out.accounts[2].credits, before.accounts[2].credits, "other accounts keep their spend")
	for _, index in { 1, 5 } do
		t.eq(out.accounts[index].limits, before.accounts[index].limits, "the limits are untouched")
	end
	t.eq(out.summary, before.summary, "both accounts still count, and their windows too")
	t.eq(out.config_issues, before.config_issues, "reported on the accounts' spend")
end)

t.test("payload: extra issues follow the settings issues", function()
	local settings = parse({ accounts = {}, intervals = { windows = 1 } })
	local out = build(settings, empty_cache(), { extra = { { field = "kv.json", reason = "storage-error" } } })
	t.eq(out.config_issues, {
		{ field = "intervals.windows", reason = "invalid-value" },
		{ field = "kv.json", reason = "storage-error" },
	})
	t.eq(out.kind, "ai-limits/status")
	t.eq(out.schema, 1)
	t.eq(out.version, require("../lib/version"))
	t.eq(out.generated_at, "2026-11-02T13:49:00Z")
end)

-- tern.kv hands lists back with a protected metatable (its JSON array tag),
-- which table.clone refuses; the payload must build from such a cache.
t.test("payload: builds from lists with a protected metatable", function()
	local function tagged(list: { any }): { any }
		return setmetatable(list, { __metatable = "json array" })
	end
	local settings = parse({ accounts = { { id = "claude", vendor = "claude", label = "Main" } }, openrouter = false })
	local cache = {
		schema = 1,
		sources = {
			["claude:limits"] = {
				vendor = "claude",
				state = "ok",
				attempted_at = "2026-11-02T13:49:00Z",
				fetched_at = "2026-11-02T13:49:00Z",
				windows = tagged({ { kind = "week", used_pct = 40, reset_at = "2026-11-05T00:00:00Z" } }),
			},
		},
	}
	local out = build(settings, cache)
	t.eq(out.accounts[1].limits.windows[1].remaining_pct, 60)

	local spend = parse({ accounts = { { id = "claude", vendor = "claude", credits = { cycle_day = 1 } } }, openrouter = false })
	local stored = {
		schema = 1,
		sources = {
			["claude:credits"] = {
				vendor = "claude",
				state = "ok",
				spent_usd = 3,
				daily_from = "2026-11-01T00:00:00Z",
				daily_usd = tagged({ 1, 2 }),
			},
		},
	}
	local safe = cache_mod.safe(stored)
	t.eq(getmetatable(safe.sources["claude:credits"].daily_usd :: any), nil, "copied without the tag")
	local credits = build(spend, safe).accounts[1].credits
	t.eq({ credits.daily_from, credits.daily_usd }, { "2026-11-01T00:00:00Z", { 1, 2 } })
end)
