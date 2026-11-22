-- lib/renew.luau through the Claude source: an expired Claude Code login is
-- renewed at the token endpoint and written back where Claude Code keeps it,
-- with a fake Keychain behind `security`.

local serde = require("@lune/serde")
local t = require("./support/t")
local fake = require("./support/fake")
local fixture = require("./support/fixture")
local claude = require("../lib/sources/claude")
local creds = require("../lib/creds")
local renew = require("../lib/renew")

local NOW = 2000000
local SERVICE = "Claude Code-credentials"
local USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
local STORED = '{"claudeAiOauth":{"accessToken":"old-access","refreshToken":"old-refresh","expiresAt":1000000,'
	.. '"scopes":["user:profile","user:inference"],"subscriptionType":"max","rateLimitTier":"default_claude_max_20x"},'
	.. '"mcpOAuth":{"srv|1":{"accessToken":"mcp-token","expiresAt":1000000,"serverName":"x"}}}'
local NEW_EXPIRES = string.format("%d", (NOW + 28800) * 1000)
local RENEWED = '{"claudeAiOauth":{"accessToken":"new-access","refreshToken":"new-refresh","expiresAt":'
	.. NEW_EXPIRES
	.. ',"scopes":["user:profile","user:inference"],"subscriptionType":"max","rateLimitTier":"default_claude_max_20x"},'
	.. '"mcpOAuth":{"srv|1":{"accessToken":"mcp-token","expiresAt":1000000,"serverName":"x"}}}'

local function unhex(h: string): string
	return (string.gsub(h, "%x%x", function(pair: string): string
		return string.char(tonumber(pair, 16) :: number)
	end))
end

-- Fake macOS deps with one Claude Code Keychain item. `keychain.text` is the
-- stored JSON; `keychain.writes` counts `security -i` writes; set
-- `keychain.drop_writes` to make writes report success but store nothing.
local function setup(text: string?): (any, any)
	local keychain: any = { text = text or STORED, writes = 0, drop_writes = false }
	local deps = fake.deps({ now = NOW, platform = "macos", home = "/Users/test" })
	fake.on_run(deps, fake.claude_argv(SERVICE), function()
		return { status = 0, stdout = keychain.text .. "\n" }
	end)
	fake.on_run(deps, { "/usr/bin/security", "find-generic-password", "-s", SERVICE }, {
		stdout = 'keychain: "/Users/test/Library/Keychains/login.keychain-db"\n    "acct"<blob>="test"\n',
	})
	fake.on_run(deps, { "/usr/bin/security", "-i" }, function(stdin: string)
		local account, service, data = string.match(stdin, '^add%-generic%-password %-U %-a "(.-)" %-s "(.-)" %-X "(%x+)"\n$')
		assert(account == "test" and service == SERVICE, "unexpected security -i command")
		keychain.writes += 1
		if not keychain.drop_writes then
			keychain.text = unhex(data :: string)
		end
		return { status = 0 }
	end)
	fake.route(deps, renew.TOKEN_URL, nil, function(_url: string, _headers: any, _body: string?)
		return fake.json_body({ access_token = "new-access", refresh_token = "new-refresh", expires_in = 28800 })
	end)
	fake.route(deps, USAGE_URL, "Bearer new-access", { status = 200, body = fixture.text("claude_usage_session.json") })
	return deps, keychain
end

local SPEC: any = { kind = "account", id = "claude", vendor = "claude", label = "Main" }

local function fetch(deps: any, alive: (() -> boolean)?): any
	local out = nil
	claude.fetch(deps, SPEC, 10000, function(r)
		out = r
	end, alive)
	return out
end

local function token_requests(deps: any): { any }
	local found = {}
	for _, call in deps.calls.http do
		if call.url == renew.TOKEN_URL then
			table.insert(found, call)
		end
	end
	return found
end

-- No process ever gets a token in its arguments.
local function argv_clean(deps: any)
	for _, call in deps.calls.run do
		local line = table.concat(call.argv, " ")
		for _, secret in { "old-access", "old-refresh", "new-access", "new-refresh" } do
			t.falsy(string.find(line, secret, 1, true), "argv holds " .. secret)
		end
	end
end

t.test("renew: an expired Keychain login is renewed, stored back and read", function()
	renew.reset()
	local deps, keychain = setup()
	local r = fetch(deps)
	fake.check(deps)
	t.eq(r.state, "ok")
	t.eq(r.data.plan, "Max 20x")
	t.truthy(#r.data.windows > 0, "usage read with the new token")
	t.eq(keychain.text, RENEWED, "only the three token fields of claudeAiOauth changed")
	local requests = token_requests(deps)
	t.eq(#requests, 1)
	t.eq(requests[1].headers["Content-Type"], "application/json")
	t.eq(serde.decode("json", requests[1].body), {
		grant_type = "refresh_token",
		refresh_token = "old-refresh",
		client_id = renew.CLIENT_ID,
		scope = "user:profile user:inference",
	})
	argv_clean(deps)

	-- The next read finds a live token and renews nothing.
	fetch(deps)
	t.eq(#token_requests(deps), 1)
	t.eq(keychain.writes, 1)
end)

t.test("renew: a refused refresh token is not sent again", function()
	renew.reset()
	local deps, keychain = setup()
	fake.route(deps, renew.TOKEN_URL, nil, fake.json_body({ error = "invalid_grant" }, 400))
	local r = fetch(deps)
	t.eq(r.state, "token-expired")
	t.eq(r.reason, "renew-rejected")
	t.eq(keychain.text, STORED, "nothing written")
	r = fetch(deps)
	t.eq(r.reason, "renew-rejected")
	t.eq(#token_requests(deps), 1, "the dead token was sent once")

	-- A new sign-in brings a new refresh token, which is tried.
	keychain.text = (string.gsub(STORED, "old%-refresh", "other-refresh"))
	fetch(deps)
	t.eq(#token_requests(deps), 2)
end)

t.test("renew: tokens that could not be stored are reported", function()
	renew.reset()
	local deps, keychain = setup()
	keychain.drop_writes = true
	local r = fetch(deps)
	t.eq(r.state, "error")
	t.eq(r.reason, "renew-not-saved")
	t.eq(deps.calls.warn, { "ai-limits: renewed claude login not saved" })
end)

t.test("renew: the new tokens are stored even when the refresh ran out of time", function()
	renew.reset()
	local deps, keychain = setup()
	local live = true
	fake.route(deps, renew.TOKEN_URL, nil, function()
		live = false
		return fake.json_body({ access_token = "new-access", refresh_token = "new-refresh", expires_in = 28800 })
	end)
	local r = fetch(deps, function()
		return live
	end)
	t.eq(r.state, "timeout")
	t.eq(keychain.text, RENEWED, "the spent refresh token's successor is kept")
end)

t.test("renew: an item too large for `security -i` is left alone", function()
	renew.reset()
	local big = (string.gsub(STORED, '"serverName":"x"', '"serverName":"' .. string.rep("x", 2000) .. '"'))
	local deps, keychain = setup(big)
	local r = fetch(deps)
	t.eq(r.state, "token-expired")
	t.eq(r.reason, nil, "the usual hint: run Claude Code")
	t.eq(#token_requests(deps), 0, "no refresh token spent")
	t.eq(keychain.writes, 0)
end)

t.test("renew: a credentials file is renewed in place", function()
	renew.reset()
	local path = "/home/test/.claude/.credentials.json"
	local deps = fake.deps({ now = NOW, platform = "linux", files = { [path] = STORED } })
	fake.route(deps, renew.TOKEN_URL, nil, fake.json_body({ access_token = "new-access", expires_in = 28800 }))
	fake.route(deps, USAGE_URL, "Bearer new-access", { status = 200, body = fixture.text("claude_usage_session.json") })
	local r = fetch(deps)
	fake.check(deps)
	t.eq(r.state, "ok")
	t.eq(deps.files[path], (string.gsub(RENEWED, "new%-refresh", "old-refresh")), "no new refresh token: the old one stays")
	t.eq(fake.count_runs(deps, "/usr/bin/security"), 0)
end)

t.test("renew: patch touches claudeAiOauth only, or nothing", function()
	t.eq(renew.patch(STORED, "old-access", "old-refresh", "new-access", "new-refresh", (NOW + 28800) * 1000), RENEWED)
	local twice = (string.gsub(STORED, '"subscriptionType":"max"', '"subscriptionType":"old-access"'))
	t.eq(renew.patch(twice, "old-access", "old-refresh", "a", "b", 1), nil, "an ambiguous token is not replaced")
	t.eq(renew.patch('{"other":{}}', "old-access", "old-refresh", "a", "b", 1), nil)
end)

t.test("renew: creds passes what a renewal needs, and nothing without a refresh token", function()
	local deps = fake.deps({ now = NOW, platform = "linux", files = { ["/home/test/.claude/.credentials.json"] = STORED } })
	local got: any = {}
	creds.read_claude_login(deps, nil, NOW, function(login, state, reason, expired)
		got = { login = login, state = state, reason = reason, expired = expired }
	end)
	t.eq(got.state, "token-expired")
	t.eq(got.expired.raw, STORED)
	t.eq(got.expired.scopes, { "user:profile", "user:inference" })
	t.eq(got.expired.path, "/home/test/.claude/.credentials.json")
	deps.files["/home/test/.claude/.credentials.json"] = (string.gsub(STORED, '"refreshToken":"old%-refresh",', ""))
	creds.read_claude_login(deps, nil, NOW, function(_login, state, _reason, expired)
		got = { state = state, expired = expired }
	end)
	t.eq(got.state, "token-expired")
	t.eq(got.expired, nil)
end)
