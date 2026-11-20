-- The shared golden scenario (port of tests/scenario.py and
-- test_payload.py::test_full_scenario_matches_shared_golden).

local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local engine_mod = require("../lib/engine")

local Engine = engine_mod.Engine

t.test("golden: a forced refresh reproduces Hermes' payload_full.json", function()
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
	t.eq(payload.accounts[2].limits.state, "token-expired")
	t.eq(payload.accounts[2].credits.reason, "admin-key-missing")
	t.eq(payload.accounts[3].plan, "Enterprise")
	t.eq(payload.accounts[4].limits.http_status, 429)
	t.eq(payload.accounts[5].credits.spent_usd, 237.0)
	t.eq(payload.accounts[6].limits.field, "vendor")
	-- 4 Claude logins, 4 secret lookups; 8 requests (two OpenAI pages).
	t.eq(#sc.deps.calls.http, 8, "requests")
	t.eq(fake.count_runs(sc.deps, "/usr/bin/security"), 8, "keychain lookups")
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
