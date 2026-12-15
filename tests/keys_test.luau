-- API keys read from Keychain items that config.json's `keys` names, instead
-- of service "tern-ai-limits".

local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local settings = require("../lib/settings")
local secrets = require("../lib/secrets")
local format = require("../lib/format")
local costs = require("../lib/sources/costs")
local openrouter = require("../lib/sources/openrouter")

local NOW = 1793750400 -- 2026-11-03T00:00:00Z

local function parse(raw: any): any
	return settings.parse(raw, "/home/test", function()
		return nil
	end, function()
		return false
	end)
end

local function item_argv(service: string, account: string?): { string }
	local argv = { "/usr/bin/security", "find-generic-password", "-s", service }
	if account ~= nil then
		table.insert(argv, "-a")
		table.insert(argv, account)
	end
	table.insert(argv, "-w")
	return argv
end

local function run(start: ((any) -> ()) -> ()): any
	local out = nil
	start(function(r)
		out = r
	end)
	return out
end

local MAPPED = {
	accounts = {
		{ id = "claude", vendor = "claude", label = "Main", credits = { grant_usd = 200, cycle_day = 10 } },
		{ id = "codex", vendor = "codex", label = "Main", credits = { grant_usd = 200, cycle_day = 1 } },
	},
	keys = {
		AI_LIMITS_ANTHROPIC_ADMIN_KEY = { service = "api/anthropic-admin" },
		AI_LIMITS_OPENROUTER_KEY = { service = "api/openrouter", account = "me" },
	},
}

t.test("keys: Keychain answers map to a value, nothing or a failure", function()
	local deps = fake.deps({ platform = "macos" })
	for _, case in {
		{ { status = 0, stdout = "value-1\n" }, { value = "value-1" } },
		{ { status = 0, stdout = "\n" }, {} },
		{ { status = 44 }, {} },
		{ { timed_out = true, status = -1 }, { state = "timeout", reason = "keychain-timeout" } },
		{ { status = 51 }, { state = "no-credentials", reason = "keychain-denied" } },
		{ { status = -2 }, { state = "no-credentials", reason = "keychain-denied" } },
	} do
		fake.on_run(deps, fake.secret_argv("TEST_KEY"), case[1])
		local outcome = run(function(done)
			secrets.read(deps, "TEST_KEY", nil, function(value, state, reason)
				done({ value = value, state = state, reason = reason })
			end)
		end)
		t.eq(outcome, case[2])
	end
	t.eq(deps.calls.run[1].timeout_ms, 10000)
	t.eq(deps.calls.run[1].stdin, nil)
end)

t.test("keys: config.json names Keychain items for key names", function()
	local parsed = parse(MAPPED)
	t.eq(parsed.issues, {})
	t.eq(parsed.entries[1].credits.keychain, { service = "api/anthropic-admin" })
	t.eq(parsed.entries[2].credits.keychain, nil, "an unmapped key stays in tern-ai-limits")
	t.eq(parsed.keys.AI_LIMITS_OPENROUTER_KEY, { service = "api/openrouter", account = "me" })

	t.eq(parse({ keys = {} }).issues, {}, "an empty map")
	t.eq(parse({ keys = "api/x" }).issues, { { field = "keys", reason = "invalid-value" } })
	local bad = parse({
		accounts = MAPPED.accounts,
		keys = {
			lower = { service = "x" },
			AI_LIMITS_ANTHROPIC_ADMIN_KEY = { service = "" },
			AI_LIMITS_OPENAI_ADMIN_KEY = { service = "api/openai-admin", label = "x" },
			AI_LIMITS_OPENROUTER_KEY = { service = "api/openrouter", account = 7 },
		},
	})
	t.eq(bad.issues, {
		{ field = "keys.AI_LIMITS_ANTHROPIC_ADMIN_KEY.service", reason = "invalid-value" },
		{ field = "keys.AI_LIMITS_OPENAI_ADMIN_KEY.label", reason = "unknown-key" },
		{ field = "keys.AI_LIMITS_OPENROUTER_KEY.account", reason = "invalid-value" },
		{ field = "keys.lower", reason = "invalid-value" },
	})
	t.eq(bad.entries[1].credits.keychain, nil, "an invalid entry falls back to tern-ai-limits")
	t.eq(bad.entries[1].kind, "account", "and leaves the account valid")
end)

t.test("keys: an Admin key is read from the named item", function()
	local spec = parse(MAPPED).entries[1]
	local deps = fake.deps({ now = NOW, platform = "macos" })
	fake.on_run(deps, item_argv("api/anthropic-admin"), { stdout = "admin-ant-test\n" })
	fake.route(deps, fixture.ANTHROPIC_COST_URL, "admin-ant-test", { status = 200, body = fixture.text("anthropic_cost.json") })
	local r = run(function(done)
		costs.fetch(deps, spec, 2000, NOW, done)
	end)
	fake.check(deps)
	t.eq(r.state, "ok")
	t.eq(r.data.key_service, "api/anthropic-admin")
	t.eq(
		format.source_description({ vendor = "claude", limits = {}, credits = r.data }, "credits"),
		"Anthropic Usage and Cost Analytics API (Admin key from Keychain item api/anthropic-admin) · grant − spend since cycle start"
	)

	local missing = fake.deps({ now = NOW, platform = "macos" })
	fake.on_run(missing, item_argv("api/anthropic-admin"), { status = 44 })
	r = run(function(done)
		costs.fetch(missing, spec, 2000, NOW, done)
	end)
	t.eq({ r.state, r.reason, r.data.key_service }, { "no-credentials", "admin-key-missing", "api/anthropic-admin" })
	t.eq(format.state_text(r.data and { state = r.state, reason = r.reason, key_service = r.data.key_service }, "credits", "claude").hint,
		format.text.hint.keychain_item_missing("api/anthropic-admin"), "the hint names the item, not Store API key")
end)

t.test("keys: a named OpenRouter item counts even in auto mode", function()
	local keychain = parse(MAPPED).keys.AI_LIMITS_OPENROUTER_KEY
	local deps = fake.deps({ now = NOW, platform = "macos" })
	fake.on_run(deps, item_argv("api/openrouter", "me"), { stdout = "router-test\n" })
	fake.route(deps, openrouter.URL, "Bearer router-test", { status = 200, body = fixture.text("openrouter_credits.json") })
	local r = run(function(done)
		openrouter.fetch(deps, 2000, true, keychain, done)
	end)
	t.eq(r, { state = "ok", data = { key_name = "AI_LIMITS_OPENROUTER_KEY", key_service = "api/openrouter", balance_usd = 9.6 } })

	local missing = fake.deps({ now = NOW, platform = "macos" })
	fake.on_run(missing, item_argv("api/openrouter", "me"), { status = 44 })
	r = run(function(done)
		openrouter.fetch(missing, 2000, true, keychain, done)
	end)
	t.eq(r.state, "no-credentials", "a named item that is missing is reported, not skipped")
	t.eq(format.state_text({ state = r.state, reason = r.reason, key_service = r.data.key_service }, "balance", "openrouter").hint,
		format.text.hint.keychain_item_missing("api/openrouter"))
end)
