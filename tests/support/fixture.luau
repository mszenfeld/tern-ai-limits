-- Hermes fixtures and the shared synthetic scenario (port of tests/scenario.py).
-- Tests run from the repository root.

local fs = require("@lune/fs")
local serde = require("@lune/serde")
local creds = require("../../lib/creds")
local util = require("../../lib/util")
local fake = require("./fake")

local fixture = {}

function fixture.text(name: string): string
	return fs.readFile("tests/fixtures/" .. name)
end

function fixture.json(name: string): any
	return serde.decode("json", fixture.text(name))
end

fixture.NOW = util.parse_iso("2026-11-02T13:49:00Z") :: number
fixture.HOME = "/home/test"
fixture.USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
fixture.WHAM_URL = "https://chatgpt.com/backend-api/wham/usage"
fixture.ANTHROPIC_COST_URL = "https://api.anthropic.com/v1/organizations/analytics/cost"
fixture.OPENAI_COSTS_URL = "https://api.openai.com/v1/organization/costs?start_time=1793145600&bucket_width=1d&limit=31"
fixture.OPENROUTER_URL = "https://openrouter.ai/api/v1/credits"

-- Six accounts and an OpenRouter balance without external I/O. Returns
-- { deps, store, raw, now, tokens, jwt, keys, sensitive }.
function fixture.scenario(): any
	local now = fixture.NOW
	local home = fixture.HOME
	local work = home .. "/claude-work"
	local enterprise = home .. "/claude-enterprise"
	local alternate = home .. "/claude-alt"
	local codex = home .. "/codex-main"
	local tokens = { "tok-claude-main", "tok-claude-work", "tok-claude-ent", "tok-claude-alt" }
	local jwt = "jwt-codex"
	local keys = {
		AI_LIMITS_ANTHROPIC_ADMIN_KEY = "admin-ant-test",
		AI_LIMITS_OPENAI_ADMIN_KEY = "admin-oai-test",
		AI_LIMITS_OPENROUTER_KEY = "or-test-key",
	}

	local raw = {
		accounts = {
			{ id = "claude", vendor = "claude", label = "Main", credits = { grant_usd = 200, cycle_day = 10 } },
			{
				id = "claude-work",
				vendor = "claude",
				label = "Work",
				config_dir = work,
				credits = { grant_usd = 100, cycle_day = 1, admin_key = "AI_LIMITS_WORK_ADMIN_KEY" },
			},
			{ id = "claude-ent", vendor = "claude", label = "Enterprise", config_dir = enterprise },
			{ id = "claude-alt", vendor = "claude", label = "Alt", config_dir = alternate },
			{
				id = "codex",
				vendor = "codex",
				label = "Main",
				codex_home = codex,
				credits = { grant_usd = 200, cycle_day = 28 },
			},
			{ id = "broken", vendor = "gemini" },
		},
		openrouter = true,
		intervals = { costs = 10 },
	}

	local deps = fake.deps({
		now = now,
		home = home,
		platform = "macos",
		dirs = { work, enterprise, alternate, codex },
		files = {
			[work .. "/.credentials.json"] = serde.encode("json", {
				claudeAiOauth = { accessToken = tokens[2], expiresAt = (now - 60) * 1000 },
			}),
			[codex .. "/auth.json"] = serde.encode("json", { tokens = { access_token = jwt } }),
		},
		claims = { [jwt] = { exp = now + 86400 } },
	})
	fake.write_config(deps, raw)

	local logins: { { dir: string?, token: string?, subscription: string? } } = {
		{ dir = nil, token = tokens[1], subscription = "max" },
		{ dir = work, token = nil, subscription = nil },
		{ dir = enterprise, token = tokens[3], subscription = "enterprise" },
		{ dir = alternate, token = tokens[4], subscription = "max" },
	}
	for _, login in logins do
		local service = creds.claude_keychain_service(deps, login.dir)
		if login.token == nil then
			fake.on_run(deps, fake.claude_argv(service), { status = 44, stdout = "" })
		else
			local oauth = {
				accessToken = login.token,
				expiresAt = (now + 86400) * 1000,
				subscriptionType = login.subscription,
				rateLimitTier = if login.subscription == "enterprise" then nil else "default_claude_max_20x",
			}
			fake.on_run(deps, fake.claude_argv(service), {
				status = 0,
				stdout = serde.encode("json", { claudeAiOauth = oauth }) .. "\n",
			})
		end
	end
	for name, value in keys do
		fake.on_run(deps, fake.secret_argv(name), { status = 0, stdout = value .. "\n" })
	end
	fake.on_run(deps, fake.secret_argv("AI_LIMITS_WORK_ADMIN_KEY"), { status = 44, stdout = "" })

	local function ok(name: string): any
		return { status = 200, body = fixture.text(name) }
	end
	fake.route(deps, fixture.USAGE_URL, "Bearer " .. tokens[1], ok("claude_usage_max.json"))
	fake.route(deps, fixture.USAGE_URL, "Bearer " .. tokens[3], ok("claude_usage_enterprise.json"))
	fake.route(deps, fixture.USAGE_URL, "Bearer " .. tokens[4], { status = 429, body = "" })
	fake.route(deps, fixture.WHAM_URL, "Bearer " .. jwt, ok("codex_usage_weekly.json"))
	fake.route(deps, fixture.ANTHROPIC_COST_URL, keys.AI_LIMITS_ANTHROPIC_ADMIN_KEY, ok("anthropic_cost.json"))
	fake.route(deps, fixture.OPENAI_COSTS_URL, "Bearer " .. keys.AI_LIMITS_OPENAI_ADMIN_KEY, ok("openai_costs_page1.json"))
	fake.route(
		deps,
		fixture.OPENAI_COSTS_URL .. "&page=page_2",
		"Bearer " .. keys.AI_LIMITS_OPENAI_ADMIN_KEY,
		ok("openai_costs_page2.json")
	)
	fake.route(deps, fixture.OPENROUTER_URL, "Bearer " .. keys.AI_LIMITS_OPENROUTER_KEY, ok("openrouter_credits.json"))

	local sensitive = { tokens[1], tokens[2], tokens[3], tokens[4], jwt, home }
	for _, value in keys do
		table.insert(sensitive, value)
	end
	table.sort(sensitive)

	return {
		deps = deps,
		store = fake.store(deps),
		raw = raw,
		now = now,
		tokens = tokens,
		jwt = jwt,
		keys = keys,
		sensitive = sensitive,
	}
end

return fixture
