-- util, decimal, cycles, settings and config (plan step 2, R4, R10).

local t = require("./support/t")
local fake = require("./support/fake")
local json = require("./support/json")
local util = require("../lib/util")
local decimal = require("../lib/decimal")
local cycles = require("../lib/cycles")
local settings = require("../lib/settings")
local config = require("../lib/config")

local HOME = "/home/test"

local function iso(s: string): number
	return util.parse_iso(s) :: number
end

local function parse(raw: any, opts: any?): any
	local o = opts or {}
	local env = o.env or {}
	local dirs = o.dirs or {}
	return settings.parse(raw, HOME, function(name)
		return env[name]
	end, function(path)
		return dirs[path] == true
	end)
end

local function one(account: any): any
	local parsed = parse({ accounts = { account } })
	t.eq(#parsed.entries, 1, "entries")
	return parsed.entries[1]
end

local function account(overrides: any?): any
	local out = { id = "main", vendor = "claude" }
	for key, value in overrides or {} do
		out[key] = value
	end
	return out
end

-- cycles (port of tests/test_cycles.py)

t.test("cycles: monthly bounds clamp each month independently", function()
	local cases = {
		{ 31, "2027-02-15T12:00:00+00:00", "2027-01-31", "2027-02-28" },
		{ 31, "2027-02-28T00:00:00+00:00", "2027-02-28", "2027-03-31" },
		{ 31, "2028-02-29T10:00:00+00:00", "2028-02-29", "2028-03-31" },
		{ 10, "2026-11-02T13:49:00+00:00", "2026-10-10", "2026-11-10" },
		{ 1, "2026-12-31T23:59:00+00:00", "2026-12-01", "2027-01-01" },
		{ 15, "2027-01-10T00:00:00+00:00", "2026-12-15", "2027-01-15" },
	}
	for _, case in cases do
		local start, finish = cycles.bounds(case[1], iso(case[2]))
		t.eq({ util.iso_utc(start), util.iso_utc(finish) }, {
			util.iso_utc(iso(case[3])),
			util.iso_utc(iso(case[4])),
		}, case[2])
	end
end)

t.test("cycles: the instant is converted to UTC before selecting the cycle", function()
	local start, finish = cycles.bounds(1, iso("2027-03-01T01:00:00+02:00"))
	t.eq(util.iso_utc(start), "2027-02-01T00:00:00Z")
	t.eq(util.iso_utc(finish), "2027-03-01T00:00:00Z")
end)

t.test("cycles: remaining is rounded, clamped and marks overspending", function()
	local cases = {
		{ 200.0, 237.0, 0.0, true },
		{ 200.0, 58.0, 142.0, false },
		{ 200.0, 200.0, 0.0, false },
		{ 200.0, 0.0, 200.0, false },
		{ 200.0, 58.123, 141.88, false },
		{ 200.0, 200.001, 0.0, true },
	}
	for _, case in cases do
		local remaining, over = cycles.estimate_remaining(case[1], case[2])
		t.eq({ remaining, over }, { case[3], case[4] }, tostring(case[2]))
	end
end)

-- decimal (R10)

local function dollars(...: string): number?
	local total = decimal.zero()
	for _, value in { ... } do
		local parsed = decimal.parse(value)
		if parsed == nil then
			return nil
		end
		total = decimal.add(total, parsed)
	end
	return decimal.to_cents(total)
end

t.test("decimal: half-even cents from exact sums", function()
	t.eq(dollars("0.005000001"), 0.01)
	t.eq(dollars("2.675"), 2.68)
	t.eq(dollars("1.125"), 1.12)
	t.eq(dollars("1.115"), 1.12)
	t.eq(dollars("1.5E-2"), 0.02)
	t.eq(dollars("0.005", "0.005"), 0.01)
	t.eq(dollars("90071992547409.93", "0.01"), tonumber("90071992547409.94"))
	t.eq(dollars("-1.005", "0.5"), -0.5)
	t.eq(dollars("10", "-10"), 0)
	t.eq(dollars(" 7 "), 7)
	t.eq(decimal.to_cents(decimal.shift(decimal.parse("5800.000000") :: any, -2)), 58.0)
	t.eq(decimal.to_cents(decimal.parse(0.004) :: any), 0)
	t.eq(decimal.to_cents(decimal.add(decimal.parse(0.004) :: any, decimal.parse(0.004) :: any)), 0.01)
	t.eq(decimal.to_cents(decimal.parse(1e-7) :: any), 0)
end)

t.test("decimal: invalid amounts are rejected", function()
	for _, value in { "abc", "", ".", "1.2.3", "1e", "0x10", "inf", "NaN", "1_000", true, {} } do
		t.eq(decimal.parse(value), nil, tostring(value))
	end
	t.eq(decimal.parse(0 / 0), nil, "nan")
	t.eq(decimal.parse(math.huge), nil, "inf")
end)

-- util

t.test("util: parse_iso and iso_utc", function()
	t.eq(util.iso_utc(iso("2026-11-25T18:59:59.5+01:00")), "2026-11-25T17:59:59Z")
	t.eq(iso("2026-11-02T15:49:00+02:00"), iso("2026-11-02T13:49:00Z"))
	t.eq(iso("2026-11-02T13:49:00+0000"), iso("2026-11-02T13:49:00z"))
	t.eq(util.iso_utc(iso("2026-11-02T13:49")), "2026-11-02T13:49:00Z")
	t.eq(util.iso_utc(iso("2026-11-02")), "2026-11-02T00:00:00Z")
	t.eq(util.iso_utc(iso("2026-11-02 13:49:07")), "2026-11-02T13:49:07Z")
	t.eq(util.iso_utc(0), "1970-01-01T00:00:00Z")
	t.eq(util.iso_utc(-1), "1969-12-31T23:59:59Z")
	t.eq(util.iso_utc(1794138600), "2026-11-08T11:50:00Z")
	t.eq(iso("2026-10-28T00:00:00Z"), 1793145600)
	for _, bad in { "", "garbage", "2026-13-01", "2026-02-30", "2026-11-02T24:00", "2026-11-02T13:60", "2026-11-02X13:49", "2026-11-02T13:49:00+24:00", "2026-11-02T13:49:00Q", 42, nil } do
		t.eq(util.parse_iso(bad), nil, tostring(bad))
	end
end)

t.test("util: rounding, finiteness and shapes", function()
	t.eq(util.round(87.66, 1), 87.7)
	t.eq(util.round(2.675, 2), 2.67)
	t.eq(util.round(-0.001, 2), 0)
	t.eq(util.finite(1.5), 1.5)
	t.eq(util.finite(0 / 0), nil)
	t.eq(util.finite(math.huge), nil)
	t.eq(util.finite("1"), nil)
	t.truthy(util.is_list({}))
	t.truthy(util.is_list({ 1, 2 }))
	t.falsy(util.is_list({ a = 1 }))
	t.falsy(util.is_list({ [1] = 1, [3] = 3 }))
	t.truthy(util.is_object({}))
	t.falsy(util.is_object({ 1 }))
	t.falsy(util.truthy(0))
	t.falsy(util.truthy(""))
	t.falsy(util.truthy({}))
	t.truthy(util.truthy("x"))
end)

t.test("util: strings and paths", function()
	t.eq(util.title_case("max"), "Max")
	t.eq(util.title_case("team_PLAN pro"), "Team_Plan Pro")
	t.eq(util.title_case("default_claude_max_20x"), "Default_Claude_Max_20X")
	t.eq(util.trim("  a b \t"), "a b")
	t.eq(util.truncate("abcdef", 4), "abc…")
	t.eq(util.truncate("abcd", 4), "abcd")
	t.eq(util.truncate("Główne konto", 4), "Głó…")
	t.eq(utf8.len(util.truncate(string.rep("ż", 300), 200)), 200)
	t.eq(util.normalize_path("/a//b/./c/../d/"), "/a/b/d")
	t.eq(util.normalize_path("/../x"), "/x")
	t.eq(util.normalize_path("/"), "/")
	t.eq(util.expand_home("~", HOME), HOME)
	t.eq(util.expand_home("~/x/", HOME), HOME .. "/x")
	t.eq(util.expand_home("/abs//p", HOME), "/abs/p")
	t.eq(util.expand_home("relative", HOME), nil)
	t.eq(util.expand_home("~other/x", HOME), nil)
	t.eq(util.expand_home("", HOME), nil)
	t.eq(util.expand_home("~/x", ""), nil)
	t.eq(util.expand_home(1, HOME), nil)
	t.eq(util.pct_encode("p +&/é~-._"), "p%20%2B%26%2F%C3%A9~-._")
end)

-- settings (port of the K1 rules)

t.test("settings: default accounts follow existing directories", function()
	local both = parse({}, { dirs = { [HOME .. "/.claude"] = true, [HOME .. "/.codex"] = true } })
	t.eq(both.entries, {
		{ kind = "account", id = "claude", vendor = "claude", label = "Default" },
		{ kind = "account", id = "codex", vendor = "codex", label = "Default" },
	})
	t.eq(parse({}).entries, {})
	t.eq(parse({}).issues, {})
	t.eq(parse({}).intervals, { windows = 300, costs = 1800, balance = 300 })
	local env = parse({}, {
		env = { CLAUDE_CONFIG_DIR = "~/claude-work", CODEX_HOME = HOME .. "/codex-work" },
		dirs = { [HOME .. "/claude-work"] = true, [HOME .. "/codex-work"] = true, [HOME .. "/.claude"] = true },
	})
	t.eq(env.entries, {
		{ kind = "account", id = "claude", vendor = "claude", label = "Default", config_dir = HOME .. "/claude-work" },
		{ kind = "account", id = "codex", vendor = "codex", label = "Default", codex_home = HOME .. "/codex-work" },
	})
	local missing = parse({}, {
		env = { CLAUDE_CONFIG_DIR = HOME .. "/missing" },
		dirs = { [HOME .. "/.claude"] = true },
	})
	t.eq(missing.entries, {}, "an env override never falls back to ~/.claude")
	t.eq(parse({ accounts = {} }, { dirs = { [HOME .. "/.claude"] = true } }).entries, {}, "explicit empty list")
end)

t.test("settings: valid accounts expand paths, strip labels and default key names", function()
	local parsed = parse({
		accounts = {
			account({ config_dir = "~/claude-work", label = "  Main  ", plan = "max-5x" }),
			account({
				id = "codex-work",
				vendor = "codex",
				codex_home = "~/codex-work",
				codex_bin = "~/.local/bin/codex",
				plan = "promax",
				credits = { grant_usd = 100, cycle_day = 31 },
			}),
			account({ id = "z", label = "Główne", credits = { grant_usd = 0.01, cycle_day = 1, admin_key = "A0" } }),
		},
	})
	t.eq(parsed.entries, {
		{ kind = "account", id = "main", vendor = "claude", label = "Main", plan = "Max (5×)", config_dir = HOME .. "/claude-work" },
		{
			kind = "account",
			id = "codex-work",
			vendor = "codex",
			label = "codex-work",
			codex_home = HOME .. "/codex-work",
			codex_bin = HOME .. "/.local/bin/codex",
			plan = "Pro 500",
			credits = { grant_usd = 100, cycle_day = 31, key_name = "AI_LIMITS_OPENAI_ADMIN_KEY" },
		},
		{
			kind = "account",
			id = "z",
			vendor = "claude",
			label = "Główne",
			credits = { grant_usd = 0.01, cycle_day = 1, key_name = "A0" },
		},
	})
	t.eq(parsed.issues, {})
	local claude = one(account({ credits = { grant_usd = 100000, cycle_day = 10 } }))
	t.eq(claude.credits.key_name, "AI_LIMITS_ANTHROPIC_ADMIN_KEY")
	t.eq(one(account({ id = "a" .. string.rep("b", 31) })).kind, "account")
	t.eq(one(account({ label = string.rep("ł", 40) })).kind, "account")
end)

t.test("settings: validation errors name the exact field", function()
	local cases = {
		{ account({ id = "Bad" }), "id" },
		{ account({ id = "9x" }), "id" },
		{ account({ id = "a_b" }), "id" },
		{ account({ id = "" }), "id" },
		{ account({ id = string.rep("a", 33) }), "id" },
		{ account({ id = true }), "id" },
		{ { vendor = "claude" }, "id" },
		{ { id = "main" }, "vendor" },
		{ account({ vendor = "other" }), "vendor" },
		{ account({ label = "" }), "label" },
		{ account({ label = "   " }), "label" },
		{ account({ label = string.rep("a", 41) }), "label" },
		{ account({ label = 5 }), "label" },
		{ account({ plan = "promax" }), "plan" },
		{ account({ plan = 5 }), "plan" },
		{ account({ extra = true }), "extra" },
		{ account({ codex_home = "/synthetic" }), "codex_home" },
		{ account({ vendor = "codex", config_dir = "/synthetic" }), "config_dir" },
		{ account({ config_dir = "relative" }), "config_dir" },
		{ account({ config_dir = "" }), "config_dir" },
		{ account({ config_dir = 1 }), "config_dir" },
		{ account({ vendor = "codex", codex_home = "relative" }), "codex_home" },
		{ account({ vendor = "codex", codex_bin = "relative" }), "codex_bin" },
		{ account({ vendor = "claude", codex_bin = "/synthetic/codex" }), "codex_bin" },
		{ account({ credits = "wrong" }), "credits" },
		{ account({ credits = {} }), "credits.grant_usd" },
		{ account({ credits = { grant_usd = 0, cycle_day = 10 } }), "credits.grant_usd" },
		{ account({ credits = { grant_usd = 100001, cycle_day = 10 } }), "credits.grant_usd" },
		{ account({ credits = { grant_usd = "100", cycle_day = 10 } }), "credits.grant_usd" },
		{ account({ credits = { grant_usd = 100 } }), "credits.cycle_day" },
		{ account({ credits = { grant_usd = 100, cycle_day = 32 } }), "credits.cycle_day" },
		{ account({ credits = { grant_usd = 100, cycle_day = 0 } }), "credits.cycle_day" },
		{ account({ credits = { grant_usd = 100, cycle_day = 1.5 } }), "credits.cycle_day" },
		{ account({ credits = { grant_usd = 100, cycle_day = 10, admin_key = "bad" } }), "credits.admin_key" },
		{ account({ credits = { grant_usd = 100, cycle_day = 10, admin_key = "A" } }), "credits.admin_key" },
		{ account({ credits = { grant_usd = 100, cycle_day = 10, admin_key = string.rep("A", 65) } }), "credits.admin_key" },
		{ account({ credits = { grant_usd = 100, cycle_day = 10, admin_key = "BAD\n" } }), "credits.admin_key" },
		{ account({ credits = { grant_usd = 100, cycle_day = 10, extra = true } }), "credits.extra" },
	}
	for index, case in cases do
		local entry = one(case[1])
		t.eq({ entry.kind, entry.reason, entry.field }, { "invalid", "invalid-config", case[2] }, "case " .. index)
	end
	local not_object = one("not-an-account")
	t.eq(not_object, { kind = "invalid", id = "#1", label = "#1", reason = "invalid-config" })
end)

t.test("settings: duplicates, placeholders and the account limit", function()
	local parsed = parse({ accounts = { account(), account({ vendor = "codex" }) } })
	t.eq(parsed.entries[2], { kind = "invalid", id = "#2", vendor = "codex", label = "#2", field = "id", reason = "invalid-config" })
	local reserved = parse({ accounts = { account({ label = "" }), account({ vendor = "codex" }) } })
	t.eq(reserved.entries[1], { kind = "invalid", id = "main", vendor = "claude", label = "main", field = "label", reason = "invalid-config" })
	t.eq(reserved.entries[2].id, "#2")
	local many = {}
	for index = 0, 9 do
		table.insert(many, account({ id = "account-" .. index }))
	end
	local limited = parse({ accounts = many })
	for index = 1, 8 do
		t.eq(limited.entries[index].kind, "account", "entry " .. index)
	end
	t.eq(limited.entries[9], {
		kind = "invalid",
		id = "account-8",
		vendor = "claude",
		label = "account-8",
		reason = "too-many-accounts",
	})
	t.eq(limited.entries[10].reason, "too-many-accounts")
end)

t.test("settings: intervals, openrouter, accounts shape and unknown keys", function()
	local intervals = parse({ intervals = { costs = 10, foo = 60 } })
	t.eq(intervals.intervals, { windows = 300, costs = 1800, balance = 300 })
	t.eq(intervals.issues, {
		{ field = "intervals.costs", reason = "invalid-value" },
		{ field = "intervals.foo", reason = "unknown-key" },
	})
	t.eq(parse({ intervals = { windows = 60, costs = 86400, balance = 600 } }).intervals, { windows = 60, costs = 86400, balance = 600 })
	t.eq(parse({ intervals = "x" }).issues, { { field = "intervals", reason = "invalid-value" } })
	for _, value in { 59, 86401, 300.5, "300", true } do
		t.eq(parse({ intervals = { costs = value } }).issues, { { field = "intervals.costs", reason = "invalid-value" } }, tostring(value))
	end
	local openrouter = parse({ openrouter = "yes" })
	t.eq(openrouter.openrouter, nil)
	t.eq(openrouter.issues, { { field = "openrouter", reason = "invalid-value" } })
	t.eq(parse({ openrouter = false }).openrouter, false)
	t.eq(parse({ openrouter = true }).issues, {})
	local shape = parse({ accounts = { a = 1 } })
	t.eq(shape.entries, {})
	t.eq(shape.issues, { { field = "accounts", reason = "not-a-list" } })
	t.eq(parse({ accounts = "x" }).issues, { { field = "accounts", reason = "not-a-list" } })
	t.eq(parse({ extra = 1, accounts = {} }).issues, { { field = "extra", reason = "unknown-key" } })
end)

-- config (step 2, R4)

t.test("config: accounts discovered after opening settings stay visible without editing the file", function()
	local deps = fake.deps()
	t.eq(config.ensure(deps, "/data"), nil)
	t.eq(config.load(deps, "/data").entries, {})

	deps.dirs["/home/test/.claude"] = true
	t.eq(config.load(deps, "/data").entries, {
		{ kind = "account", id = "claude", vendor = "claude", label = "Default" },
	})

	deps.env.CODEX_HOME = "/home/test/work"
	deps.dirs["/home/test/work"] = true
	t.eq(config.load(deps, "/data").entries[2], {
		kind = "account", id = "codex", vendor = "codex", label = "Default", codex_home = "/home/test/work",
	})

	fake.write_config(deps, { accounts = json.array({}) })
	t.eq(config.ensure(deps, "/data"), nil)
	t.eq(config.load(deps, "/data").entries, {}, "a deliberately empty list stays empty")
end)

t.test("config: ensure writes the template only when missing", function()
	local deps = fake.deps()
	t.eq(config.ensure(deps, "/data"), nil)
	t.truthy(deps.files["/data/config.json"])
	deps.files["/data/config.json"] = "{}"
	t.eq(config.ensure(deps, "/data"), nil)
	t.eq(deps.files["/data/config.json"], "{}")
	local failing = fake.deps({ write_error = "denied" })
	t.eq(config.ensure(failing, "/data"), "denied")
end)

t.test("config: load handles missing, invalid, non-object, oversized and unreadable files", function()
	local deps = fake.deps({ dirs = { "/home/test/.codex" } })
	local missing = config.load(deps, "/data")
	t.eq(missing.failed, nil)
	t.eq(#missing.entries, 1)
	local failed = {
		entries = {},
		openrouter = false,
		intervals = { windows = 300, costs = 1800, balance = 300 },
		issues = { { field = "config.json", reason = "invalid-json" } },
		failed = true,
	}
	for _, text in { "{broken", "[]", " [1]", "null", "42", '"s"', "" } do
		deps.files["/data/config.json"] = text
		t.eq(config.load(deps, "/data"), failed, text)
	end
	failed.issues = { { field = "config.json", reason = "config-unreadable" } }
	deps.files["/data/config.json"] = "{" .. string.rep(" ", 64 * 1024) .. "}"
	t.eq(config.load(deps, "/data"), failed, "oversized")
	deps.files["/data/config.json"] = '{"accounts": []}'
	deps.unreadable["/data/config.json"] = true
	t.eq(config.load(deps, "/data"), failed, "unreadable")
	deps.unreadable["/data/config.json"] = nil
	t.eq(config.load(deps, "/data").entries, {})
	deps.files["/data/config.json"] = json.encode({ accounts = { { id = "x", vendor = "codex" } } }, true)
	t.eq(config.load(deps, "/data").entries[1].id, "x")
end)
