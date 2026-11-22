-- Login readers and Keychain secrets (plan step 3, R9).

local serde = require("@lune/serde")
local t = require("./support/t")
local fake = require("./support/fake")
local creds = require("../lib/creds")
local secrets = require("../lib/secrets")
local util = require("../lib/util")

local HOME = "/home/test"
local NOW = util.parse_iso("2026-11-02T13:49:00Z") :: number
local CLAUDE_FILE = HOME .. "/.claude/.credentials.json"
local CODEX_FILE = HOME .. "/.codex/auth.json"

local function claude_login(overrides: any?): string
	local oauth = {
		accessToken = "tok-claude-main",
		expiresAt = (NOW + 3600) * 1000,
		subscriptionType = "max",
		rateLimitTier = "default_claude_max_20x",
	}
	for key, value in overrides or {} do
		oauth[key] = if value == false then nil else value
	end
	return serde.encode("json", { claudeAiOauth = oauth })
end

local function codex_login(tokens: any?, extra: any?): string
	local payload = { tokens = tokens or { access_token = "jwt-main", account_id = "account-file" } }
	for key, value in extra or {} do
		payload[key] = value
	end
	return serde.encode("json", payload)
end

-- Runs a reader and returns { login, state, reason } (callbacks are synchronous).
local function read_claude(deps: any, config_dir: string?): any
	local out = nil
	creds.read_claude_login(deps, config_dir, NOW, function(login, state, reason)
		out = { login = login, state = state, reason = reason }
	end)
	return out
end

local function read_codex(deps: any, codex_home: string?): any
	local out = nil
	creds.read_codex_login(deps, codex_home, NOW, function(login, state, reason)
		out = { login = login, state = state, reason = reason }
	end)
	return out
end

local function secret(deps: any, name: string): any
	local out = nil
	secrets.read(deps, name, nil, function(value, state, reason)
		out = { value = value, state = state, reason = reason }
	end)
	return out
end

t.test("creds: Keychain naming matches Hermes' hash vectors", function()
	local deps = fake.deps()
	t.eq(creds.claude_keychain_service(deps, nil), "Claude Code-credentials")
	t.eq(creds.claude_keychain_service(deps, "/Users/example/.claude-work"), "Claude Code-credentials-dd1118a7")
	t.eq(creds.claude_keychain_service(deps, "/home/example/.claude-work/"), "Claude Code-credentials-af7cd477")
	t.eq(creds.codex_keychain_account(deps, "/Users/example/.codex"), "cli|8533f99d37c07dbb")
	t.eq(creds.codex_keychain_account(deps, "/Users/example/.codex-work"), "cli|7b65d0cfebd341de")
end)

t.test("creds: the Claude Keychain item has priority over the file", function()
	local deps = fake.deps({ platform = "macos", files = { [CLAUDE_FILE] = claude_login({ accessToken = "tok-file" }) } })
	fake.on_run(deps, fake.claude_argv("Claude Code-credentials"), { status = 0, stdout = claude_login() .. "\n" })
	local out = read_claude(deps)
	t.eq(out.login, {
		token = "tok-claude-main",
		expires_at = NOW + 3600,
		plan = "Max 20x",
		store = "keychain",
	})
	t.eq(#deps.calls.read, 0, "file reads")
	t.eq(deps.calls.run[1].timeout_ms, 10000)
end)

t.test("creds: a missing Claude Keychain item (44) falls back to the file", function()
	local deps = fake.deps({ platform = "macos", files = { [CLAUDE_FILE] = claude_login() } })
	fake.on_run(deps, fake.claude_argv("Claude Code-credentials"), { status = 44 })
	local out = read_claude(deps)
	t.eq(out.login.store, "file")
	t.eq(out.login.token, "tok-claude-main")
	t.eq(deps.calls.read, { CLAUDE_FILE })
end)

t.test("creds: a custom Claude directory picks its own service and file", function()
	local dir = HOME .. "/work"
	local deps = fake.deps({ platform = "macos", files = { [dir .. "/.credentials.json"] = claude_login() } })
	fake.on_run(deps, fake.claude_argv(creds.claude_keychain_service(deps, dir)), { status = 44 })
	t.eq(read_claude(deps, dir).login.store, "file")
	fake.check(deps)
end)

t.test("creds: Keychain denials and timeouts never fall back to files", function()
	for _, case in { { { status = 1 }, "no-credentials", "keychain-denied" }, { { timed_out = true }, "timeout", "keychain-timeout" } } do
		local deps = fake.deps({ platform = "macos", files = { [CLAUDE_FILE] = claude_login() } })
		fake.on_run(deps, fake.claude_argv("Claude Code-credentials"), case[1])
		local out = read_claude(deps)
		t.eq({ out.login, out.state, out.reason }, { nil, case[2], case[3] }, "claude " .. case[3])
		t.eq(#deps.calls.read, 0, "no file read")

		local codex_deps = fake.deps({ platform = "macos" })
		local account = creds.codex_keychain_account(codex_deps, HOME .. "/.codex")
		fake.on_run(codex_deps, fake.codex_argv(account), case[1])
		local codex_out = read_codex(codex_deps)
		t.eq({ codex_out.state, codex_out.reason }, { case[2], case[3] }, "codex " .. case[3])
	end
end)

t.test("creds: missing logins are not logged in on every platform", function()
	for _, platform in { "linux", "macos" } do
		local deps = fake.deps({ platform = platform })
		fake.on_run(deps, fake.claude_argv("Claude Code-credentials"), { status = 44 })
		fake.on_run(deps, fake.codex_argv(creds.codex_keychain_account(deps, HOME .. "/.codex")), { status = 44 })
		t.eq(read_claude(deps), { state = "not-logged-in" }, "claude " .. platform)
		t.eq(read_codex(deps), { state = "not-logged-in" }, "codex " .. platform)
		t.eq(#deps.calls.run, if platform == "macos" then 2 else 0, "lookups on " .. platform)
	end
end)

t.test("creds: Linux reads only files and never runs /usr/bin/security (R9)", function()
	local deps = fake.deps({ platform = "linux", files = { [CLAUDE_FILE] = claude_login() } })
	t.eq(read_claude(deps).login.store, "file")
	t.eq(read_codex(deps).state, "not-logged-in")
	t.eq(secret(deps, "AI_LIMITS_OPENROUTER_KEY"), {})
	t.eq(#deps.calls.run, 0)
end)

t.test("creds: Claude expiry and plan metadata", function()
	local deps = fake.deps({ files = {} })
	for _, case in { { -1, true }, { 0, false }, { 1, false } } do
		deps.files[CLAUDE_FILE] = claude_login({ expiresAt = (NOW + case[1]) * 1000 })
		local out = read_claude(deps)
		if case[2] then
			t.eq(out, { state = "token-expired" }, "offset " .. case[1])
		else
			t.eq(out.login.expires_at, NOW + case[1], "offset " .. case[1])
		end
	end
	for _, case in { { "pro", "standard", "Pro" }, { false, "20x", nil }, { "max", false, "Max" } } do
		deps.files[CLAUDE_FILE] = claude_login({ expiresAt = false, subscriptionType = case[1], rateLimitTier = case[2] })
		local out = read_claude(deps)
		t.eq(out.login.plan, case[3])
		t.eq(out.login.expires_at, nil)
	end
end)

t.test("creds: malformed, unreadable and oversized login files are unreadable", function()
	local unreadable = { state = "no-credentials", reason = "unreadable-login" }
	local deps = fake.deps({ platform = "linux" })
	local bodies = {
		"not json",
		"[]",
		"null",
		'{"claudeAiOauth": []}',
		'{"tokens": []}',
		'{"claudeAiOauth": {"accessToken": " "}, "tokens": {"access_token": " "}}',
		'{"claudeAiOauth": {"accessToken": 3}, "tokens": {"access_token": 3}}',
		'{"claudeAiOauth": {"accessToken": "x", "expiresAt": "soon"}, "tokens": {"access_token": "x"}}',
		string.rep(" ", 64 * 1024 + 1),
	}
	for index, body in bodies do
		deps.files[CLAUDE_FILE] = body
		deps.files[CODEX_FILE] = body
		t.eq(read_claude(deps), unreadable, "claude body " .. index)
		if index ~= 8 then
			t.eq(read_codex(deps), unreadable, "codex body " .. index)
		end
	end
	deps.unreadable[CLAUDE_FILE] = true
	t.eq(read_claude(deps), unreadable, "permission error")
	local mac = fake.deps({ platform = "macos", files = { [CODEX_FILE] = "not json" } })
	t.eq(read_codex(mac), unreadable, "an unreadable auth.json never uses the Keychain")
	t.eq(#mac.calls.run, 0)
end)

t.test("creds: the Codex file has priority and carries claim metadata", function()
	local deps = fake.deps({
		platform = "macos",
		files = { [CODEX_FILE] = codex_login() },
		claims = {
			["jwt-main"] = {
				exp = NOW + 3600,
				["https://api.openai.com/auth"] = {
					chatgpt_account_id = "account-claim",
					chatgpt_compute_residency = "us",
					chatgpt_plan_type = "pro",
				},
			},
		},
	})
	t.eq(read_codex(deps).login, {
		token = "jwt-main",
		expires_at = NOW + 3600,
		plan = "Pro",
		store = "file",
		account_id = "account-file",
		residency = "us",
	})
	t.eq(#deps.calls.run, 0)
	deps.files[CODEX_FILE] = codex_login({ access_token = "jwt-main" })
	t.eq(read_codex(deps).login.account_id, "account-claim")
end)

t.test("creds: Codex API-key logins are not OAuth logins", function()
	local deps = fake.deps()
	for _, tokens in { false, { access_token = "" } } do
		deps.files[CODEX_FILE] = serde.encode("json", { OPENAI_API_KEY = "key-main", tokens = tokens or nil })
		t.eq(read_codex(deps), { state = "no-credentials", reason = "api-key-login" })
	end
	deps.files[CODEX_FILE] = codex_login(nil, { OPENAI_API_KEY = "key-main" })
	t.eq(read_codex(deps).login.account_id, "account-file", "OAuth wins over the API key")
end)

t.test("creds: Codex token expiry from the JWT claims", function()
	for _, case in { { -1, true }, { 0, false }, { 1, false } } do
		local deps = fake.deps({ files = { [CODEX_FILE] = codex_login() }, claims = { ["jwt-main"] = { exp = NOW + case[1] } } })
		local out = read_codex(deps)
		if case[2] then
			t.eq(out, { state = "token-expired" })
		else
			t.eq(out.login.expires_at, NOW + case[1])
		end
	end
end)

t.test("creds: Codex directory precedence: codex_home, CODEX_HOME, ~/.codex", function()
	local files = {
		[HOME .. "/explicit/auth.json"] = codex_login({ access_token = "x", account_id = "explicit" }),
		[HOME .. "/environment/auth.json"] = codex_login({ access_token = "x", account_id = "environment" }),
		[CODEX_FILE] = codex_login({ access_token = "x", account_id = "default" }),
	}
	local cases = {
		{ HOME .. "/explicit", { CODEX_HOME = HOME .. "/environment" }, "explicit" },
		{ nil, { CODEX_HOME = "~/environment" }, "environment" },
		{ nil, { CODEX_HOME = "" }, "default" },
		{ nil, {}, "default" },
	}
	for _, case in cases do
		local deps = fake.deps({ files = files, env = case[2] })
		t.eq(read_codex(deps, case[1]).login.account_id, case[3], case[3])
	end
	local relative = fake.deps({ files = files, env = { CODEX_HOME = "relative" } })
	t.eq(read_codex(relative), { state = "not-logged-in" }, "a relative CODEX_HOME is unusable")
end)

t.test("creds: the Codex Keychain account uses the canonical path from stdin, not argv", function()
	local dir = HOME .. "/codex-link"
	local deps = fake.deps({ platform = "macos", dirs = { dir }, claims = { ["jwt-main"] = { exp = NOW + 60 } } })
	local seen_stdin = nil
	fake.on_run(deps, fake.SH_CANONICAL, function(stdin)
		seen_stdin = stdin
		return { status = 0, stdout = "/private/codex-target\n" }
	end)
	fake.on_run(deps, fake.codex_argv(creds.codex_keychain_account(deps, "/private/codex-target")), {
		status = 0,
		stdout = codex_login() .. "\n",
	})
	local out = read_codex(deps, dir)
	t.eq(out.login.store, "keychain")
	t.eq(out.login.token, "jwt-main")
	t.eq(seen_stdin, dir .. "\n")
	t.eq(deps.calls.run[1].timeout_ms, 5000)
	for _, call in deps.calls.run do
		for _, arg in call.argv do
			t.falsy(string.find(arg, HOME, 1, true), "path in argv: " .. arg)
		end
	end
	fake.check(deps)
end)

t.test("creds: a failed canonical lookup falls back to the normalized path", function()
	local dir = HOME .. "/codex-home/"
	local deps = fake.deps({ platform = "macos", dirs = { dir } })
	fake.on_run(deps, fake.SH_CANONICAL, { status = 1, stdout = "" })
	fake.on_run(deps, fake.codex_argv(creds.codex_keychain_account(deps, HOME .. "/codex-home")), { status = 44 })
	t.eq(read_codex(deps, dir), { state = "not-logged-in" })
	fake.check(deps)
	local missing = fake.deps({ platform = "macos" })
	fake.on_run(missing, fake.codex_argv(creds.codex_keychain_account(missing, HOME .. "/.codex")), { status = 44 })
	t.eq(read_codex(missing), { state = "not-logged-in" })
	t.eq(#missing.calls.run, 1, "no shell for a missing directory")
end)

t.test("secrets: Keychain answers map to a value, nothing or a failure", function()
	local deps = fake.deps({ platform = "macos" })
	fake.on_run(deps, fake.secret_argv("PRESENT"), { status = 0, stdout = "value-1\n" })
	fake.on_run(deps, fake.secret_argv("EMPTY"), { status = 0, stdout = "\n" })
	fake.on_run(deps, fake.secret_argv("MISSING"), { status = 44 })
	fake.on_run(deps, fake.secret_argv("SLOW"), { timed_out = true, status = -1 })
	fake.on_run(deps, fake.secret_argv("DENIED"), { status = 51 })
	fake.on_run(deps, fake.secret_argv("NOSPAWN"), { status = -2 })
	t.eq(secret(deps, "PRESENT"), { value = "value-1" })
	t.eq(secret(deps, "EMPTY"), {})
	t.eq(secret(deps, "MISSING"), {})
	t.eq(secret(deps, "SLOW"), { state = "timeout", reason = "keychain-timeout" })
	t.eq(secret(deps, "DENIED"), { state = "no-credentials", reason = "keychain-denied" })
	t.eq(secret(deps, "NOSPAWN"), { state = "no-credentials", reason = "keychain-denied" })
	t.eq(deps.calls.run[1].timeout_ms, 10000)
	t.eq(deps.calls.run[1].stdin, nil)
end)
