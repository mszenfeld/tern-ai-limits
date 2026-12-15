-- Shared synthetic scenario for the status payload and its consumers.
-- Tests run from the repository root.

local fs = require("@lune/fs")
local serde = require("@lune/serde")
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
fixture.CLAUDE_SNAPSHOT = "/ai-limits-status.json"
fixture.CODEX_HOME = fixture.HOME .. "/codex-main"
fixture.ANTHROPIC_COST_URL = "https://api.anthropic.com/v1/organizations/analytics/cost"
fixture.OPENAI_COSTS_URL = "https://api.openai.com/v1/organization/costs?start_time=1793145600&bucket_width=1d&limit=31"
fixture.OPENROUTER_URL = "https://openrouter.ai/api/v1/credits"

function fixture.claude_snapshot(observed_at: number, used: number?): string
	return serde.encode("json", {
		schema = 1,
		observed_at = observed_at,
		seven_day = if used ~= nil then {
			used_percentage = used,
			resets_at = util.parse_iso("2026-11-04T17:59:00Z"),
		} else nil,
	})
end

function fixture.codex_limits(): any
	return {
		rateLimits = {
			limitId = "codex",
			primary = { usedPercent = 22, windowDurationMins = 10080, resetsAt = 1794138600 },
			credits = { hasCredits = false, unlimited = false },
			planType = "pro",
		},
		rateLimitResetCredits = { availableCount = 2 },
	}
end

-- Six accounts and an OpenRouter balance without external I/O.
function fixture.scenario(): any
	local now = fixture.NOW
	local home = fixture.HOME
	local work = home .. "/claude-work"
	local enterprise = home .. "/claude-enterprise"
	local alternate = home .. "/claude-alt"
	local codex = fixture.CODEX_HOME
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
			[home .. "/.claude" .. fixture.CLAUDE_SNAPSHOT] = fixture.claude_snapshot(now, 89),
			[enterprise .. fixture.CLAUDE_SNAPSHOT] = fixture.claude_snapshot(now),
			[alternate .. fixture.CLAUDE_SNAPSHOT] = "invalid snapshot",
		},
		codex = { [codex] = fixture.codex_limits() },
	})
	fake.write_config(deps, raw)

	for name, value in keys do
		fake.on_run(deps, fake.secret_argv(name), { status = 0, stdout = value .. "\n" })
	end
	fake.on_run(deps, fake.secret_argv("AI_LIMITS_WORK_ADMIN_KEY"), { status = 44, stdout = "" })

	local function ok(name: string): any
		return { status = 200, body = fixture.text(name) }
	end
	fake.route(deps, fixture.ANTHROPIC_COST_URL, keys.AI_LIMITS_ANTHROPIC_ADMIN_KEY, ok("anthropic_cost.json"))
	fake.route(deps, fixture.OPENAI_COSTS_URL, "Bearer " .. keys.AI_LIMITS_OPENAI_ADMIN_KEY, ok("openai_costs_page1.json"))
	fake.route(
		deps,
		fixture.OPENAI_COSTS_URL .. "&page=page_2",
		"Bearer " .. keys.AI_LIMITS_OPENAI_ADMIN_KEY,
		ok("openai_costs_page2.json")
	)
	fake.route(deps, fixture.OPENROUTER_URL, "Bearer " .. keys.AI_LIMITS_OPENROUTER_KEY, ok("openrouter_credits.json"))

	local sensitive = { home }
	for _, value in keys do
		table.insert(sensitive, value)
	end
	table.sort(sensitive)

	return {
		deps = deps,
		store = fake.store(deps),
		raw = raw,
		now = now,
		keys = keys,
		sensitive = sensitive,
	}
end

return fixture
