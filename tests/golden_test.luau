-- Golden payload across the supported subscription and API sources.

local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local engine_mod = require("../lib/engine")

local Engine = engine_mod.Engine

t.test("golden: a forced refresh matches payload_full.json", function()
	local sc = fixture.scenario()
	local engine = Engine.new(sc.deps, sc.store)
	engine:refresh("force")
	fake.check(sc.deps)
	t.falsy(engine.refreshing, "refreshing")
	t.eq(fake.pending_timers(sc.deps), 0, "pending timers")

	local payload = engine.payload
	t.eq(payload, fixture.json("payload_full.json"))
	t.eq(payload.summary.tightest.account_id, "claude")
	t.eq(payload.summary.tightest.kind, "week")
	t.eq(payload.summary.tightest.remaining_pct, 11.0)
	t.eq(payload.summary.credits.remaining_usd, 142.0)
	t.eq(payload.summary.credits.grant_usd, 400.0)
	t.eq(payload.summary.accounts, 5)
	t.eq(payload.summary.providers, 2)
	t.falsy(payload.due, "due")
	t.eq(payload.accounts[2].limits.reason, "claude-statusline-missing")
	t.eq(payload.accounts[2].credits.reason, "admin-key-missing")
	t.eq(payload.accounts[3].limits.windows, {})
	t.eq(payload.accounts[4].limits.reason, "bad-response")
	t.eq(payload.accounts[5].credits.spent_usd, 237.0)
	t.eq(payload.accounts[6].limits.field, "vendor")
	t.eq(#sc.deps.calls.http, 4, "only costs and OpenRouter use HTTP directly")
	t.eq(fake.count_runs(sc.deps, "/usr/bin/security"), 4, "only API keys are looked up")
	t.eq(#sc.deps.calls.spawn, 1, "one Codex App Server session")
end)

t.test("golden: the payload survives a reload from the stored cache", function()
	local sc = fixture.scenario()
	local first = Engine.new(sc.deps, sc.store)
	first:refresh("force")
	local again = Engine.new(sc.deps, sc.store)
	t.eq(again.payload, fixture.json("payload_full.json"))
	local requests = #sc.deps.calls.http
	again:refresh("due")
	t.eq(#sc.deps.calls.http, requests, "nothing is due right after the refresh")
	t.eq(again.payload, fixture.json("payload_full.json"))
end)
