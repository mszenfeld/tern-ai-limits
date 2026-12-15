-- API keys read from Keychain items that config.json's `keys` names, instead
-- of service "tern-ai-limits", and kept with the provider they belong to.

local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local engine_mod = require("../lib/engine")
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
		{ id = "claude", vendor = "claude", label = "Main", credits = { cycle_day = 10 } },
		{ id = "codex", vendor = "codex", label = "Main", credits = { cycle_day = 1 } },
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
	local description = format.source_description({ vendor = "claude", limits = {}, credits = r.data }, "credits")
	t.truthy(string.find(description, "Keychain item api/anthropic-admin", 1, true))
	t.truthy(string.find(description, "organization spend", 1, true))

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

-- Key routing: no key may reach a provider it doesn't belong to.

local CONFLICT = "key-conflict credits.admin_key"

local function spend_account(id: string, vendor: string, admin_key: string?): any
	return { id = id, vendor = vendor, credits = { cycle_day = 1, admin_key = admin_key } }
end

-- What happens to each account's spend: "read", or the issue that stops it.
local function routed(raw: any): ({ [string]: string }, any)
	local parsed = parse(raw)
	local spend: { [string]: string } = {}
	for _, entry in parsed.entries do
		t.eq(entry.kind, "account", entry.id .. ": a key problem never hides the limits")
		local issue = entry.credits_issue
		spend[entry.id] = if entry.credits ~= nil then "read" elseif issue ~= nil then issue.reason .. " " .. issue.field else "off"
	end
	return spend, parsed
end

-- Accounts without the OpenRouter balance; the issues stay on the accounts.
local function check(name: string, accounts: { any }, keys: any?, expected: { [string]: string })
	local spend, parsed = routed({ accounts = accounts, keys = keys, openrouter = false })
	t.eq(spend, expected, name)
	t.eq(parsed.issues, {}, name .. ": reported on each account's spend")
end

t.test("keys: a Keychain item two providers may share is read for neither", function()
	local pair = { spend_account("ant", "claude", "ANT_KEY"), spend_account("oai", "codex", "OAI_KEY") }
	local both = { ant = CONFLICT, oai = CONFLICT }
	check("one name for two providers", {
		spend_account("ant", "claude", "SHARED_ADMIN_KEY"),
		spend_account("oai", "codex", "SHARED_ADMIN_KEY"),
	}, nil, both)
	check("two names for one item", pair, {
		ANT_KEY = { service = "api/admin", account = "shared" },
		OAI_KEY = { service = "api/admin", account = "shared" },
	}, both)
	check("names that differ only in case", pair, {
		ANT_KEY = { service = "API/Admin", account = "Shared" },
		OAI_KEY = { service = "api/admin", account = "shared" },
	}, both)
	check("an item without account stands for its whole service", pair, {
		ANT_KEY = { service = "api/admin" },
		OAI_KEY = { service = "api/admin", account = "openai" },
	}, both)
	check("distinct accounts in one service", pair, {
		ANT_KEY = { service = "api/admin", account = "anthropic" },
		OAI_KEY = { service = "api/admin", account = "openai" },
	}, { ant = "read", oai = "read" })
	check("distinct services", pair, {
		ANT_KEY = { service = "api/anthropic" },
		OAI_KEY = { service = "api/openai" },
	}, { ant = "read", oai = "read" })
end)

t.test("keys: the default names and their items stay with their providers", function()
	check("another provider's default name", { spend_account("oai", "codex", "AI_LIMITS_ANTHROPIC_ADMIN_KEY") }, nil, {
		oai = CONFLICT,
	})
	check("the OpenRouter name, even with the balance off", {
		spend_account("ant", "claude", "AI_LIMITS_OPENROUTER_KEY"),
	}, nil, { ant = CONFLICT })
	check("another provider's default item", { spend_account("oai", "codex", "OAI_KEY") }, {
		OAI_KEY = { service = "tern-ai-limits", account = "AI_LIMITS_ANTHROPIC_ADMIN_KEY" },
	}, { oai = CONFLICT })
	check("every item of tern-ai-limits", { spend_account("oai", "codex") }, {
		AI_LIMITS_OPENAI_ADMIN_KEY = { service = "tern-ai-limits" },
	}, { oai = CONFLICT })
	check("the item another provider's default name maps to", { spend_account("oai", "codex", "OAI_KEY") }, {
		AI_LIMITS_ANTHROPIC_ADMIN_KEY = { service = "api/anthropic" },
		OAI_KEY = { service = "api/anthropic", account = "openai" },
	}, { oai = CONFLICT })
	check("every account that reads the item, and no other", {
		spend_account("ant", "claude"),
		spend_account("oai", "codex", "AI_LIMITS_ANTHROPIC_ADMIN_KEY"),
		spend_account("oai-2", "codex"),
	}, nil, { ant = CONFLICT, oai = CONFLICT, ["oai-2"] = "read" })
end)

t.test("keys: accounts of one provider may share a key and its item", function()
	local spend, parsed = routed({
		accounts = {
			spend_account("main", "claude"),
			spend_account("work", "claude"),
			spend_account("team", "claude", "TEAM_KEY"),
			spend_account("oai", "codex"),
		},
		keys = { TEAM_KEY = { service = "tern-ai-limits", account = "AI_LIMITS_ANTHROPIC_ADMIN_KEY" } },
	})
	t.eq(spend, { main = "read", work = "read", team = "read", oai = "read" })
	t.eq(parsed.entries[3].credits.keychain, { service = "tern-ai-limits", account = "AI_LIMITS_ANTHROPIC_ADMIN_KEY" })
	t.eq(parsed.openrouter, nil, "the balance stays in auto mode")
	t.eq(parsed.issues, {})
end)

t.test("keys: an OpenRouter key another provider may share turns the balance off", function()
	local keys = {
		ANT_KEY = { service = "api/shared", account = "anthropic" },
		AI_LIMITS_OPENROUTER_KEY = { service = "api/shared" },
	}
	for _, mode in { true, "auto" } do
		local spend, parsed = routed({
			accounts = { spend_account("ant", "claude", "ANT_KEY") },
			keys = keys,
			openrouter = if mode == true then true else nil,
		})
		t.eq(spend, { ant = CONFLICT }, tostring(mode))
		t.eq(parsed.openrouter, false, tostring(mode))
		t.eq(parsed.issues, { { field = "openrouter", reason = "key-conflict" } }, tostring(mode))
	end
	check("a balance turned off still keeps its mapped item", { spend_account("ant", "claude", "ANT_KEY") }, keys, {
		ant = CONFLICT,
	})
	local spend, named = routed({ accounts = { spend_account("ant", "claude", "AI_LIMITS_OPENROUTER_KEY") } })
	t.eq(spend, { ant = CONFLICT }, "an Admin key named like the OpenRouter key")
	t.eq(named.openrouter, false, "neither reads it")
	t.eq(named.issues, { { field = "openrouter", reason = "key-conflict" } })

	local _, alone = routed({ keys = { AI_LIMITS_OPENROUTER_KEY = { service = "tern-ai-limits" } } })
	t.eq(alone.openrouter, false, "every item of tern-ai-limits")
	t.eq(alone.issues, { { field = "openrouter", reason = "key-conflict" } })
	t.eq(format.issue_hint(alone.issues[1]), format.text.hint.key_conflict("the OpenRouter key"))
	local _, off = routed({ keys = { AI_LIMITS_OPENROUTER_KEY = { service = "tern-ai-limits" } }, openrouter = false })
	t.eq(off.issues, {}, "a balance turned off reads no key, so it has no conflict")
end)

t.test("keys: an ambiguous key is never looked up or sent, and the limits still update", function()
	local codex_home = fixture.CODEX_HOME
	local deps = fake.deps({
		now = fixture.NOW,
		home = fixture.HOME,
		platform = "macos",
		dirs = { codex_home },
		codex = { [codex_home] = fixture.codex_limits() },
	})
	fake.write_config(deps, {
		accounts = {
			{
				id = "codex",
				vendor = "codex",
				label = "Main",
				codex_home = codex_home,
				credits = { cycle_day = 28, admin_key = "AI_LIMITS_ANTHROPIC_ADMIN_KEY" },
			},
		},
		keys = { AI_LIMITS_OPENROUTER_KEY = { service = "tern-ai-limits" } },
		openrouter = true,
	})
	local engine = engine_mod.Engine.new(deps, fake.store(deps))
	engine:refresh("force")
	fake.check(deps)
	t.eq(fake.count_runs(deps, "/usr/bin/security"), 0, "no Keychain lookup")
	t.eq(#deps.calls.http, 0, "no request")
	local account = engine.payload.accounts[1]
	t.eq(account.limits.state, "ok")
	t.truthy(#account.limits.windows > 0, "the limits are read")
	t.eq(account.credits, { state = "error", reason = "key-conflict", field = "credits.admin_key", provider = "openai" })
	t.eq(format.state_text(account.credits, "credits", account.vendor).hint, format.text.hint.key_conflict("this Admin key"))
	t.eq(engine.payload.balances, {})
	t.eq(engine.payload.config_issues, { { field = "openrouter", reason = "key-conflict" } })
end)
