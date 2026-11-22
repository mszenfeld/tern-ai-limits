--!strict
-- Reads Claude Code and Codex logins (port of ai_limits/creds.py, with
-- callbacks instead of raises). An expired Claude login comes back with what
-- lib/renew.luau needs to renew it; this module itself never writes.
-- Login tokens stay in memory: never log, cache or display them.

local types = require("./types")
local util = require("./util")

type Deps = types.Deps

export type Login = {
	token: string,
	expires_at: number?,
	plan: string?,
	store: string, -- "keychain" | "file"
	account_id: string?,
	residency: string?,
}

-- An expired Claude login that holds a refresh token: the stored JSON as it
-- was read, its tokens, and where it came from.
export type ExpiredLogin = {
	raw: string,
	access_token: string,
	refresh_token: string,
	scopes: { string }?,
	plan: string?,
	store: string, -- "keychain" | "file"
	service: string?, -- the Keychain service, for "keychain"
	path: string?, -- the credentials file, for "file"
}

-- done(login) on success, done(nil, state, reason) on failure; an expired
-- Claude login that can be renewed also passes `expired`.
export type LoginDone = (login: Login?, state: string?, reason: string?, expired: ExpiredLogin?) -> ()

local creds = {}

creds.KEYCHAIN_TIMEOUT_MS = 10000
creds.CANONICAL_TIMEOUT_MS = 5000
creds.MAX_LOGIN_BYTES = 64 * 1024
creds.SECURITY = "/usr/bin/security"

-- Claude Code's Keychain service: the default name, or the name plus the
-- first 8 hex digits of SHA-256 of the normalized directory (symlinks kept).
function creds.claude_keychain_service(deps: Deps, config_dir: string?): string
	local service = "Claude Code-credentials"
	if config_dir == nil then
		return service
	end
	return service .. "-" .. string.sub(deps.sha256_hex(util.normalize_path(config_dir)), 1, 8)
end

-- Codex's Keychain account for a canonical (symlink-resolved) home directory.
function creds.codex_keychain_account(deps: Deps, canonical: string): string
	return "cli|" .. string.sub(deps.sha256_hex(canonical), 1, 16)
end

local function nonempty(value: any): string?
	if type(value) == "string" and util.trim(value) ~= "" then
		return value
	end
	return nil
end

local function parse_login(deps: Deps, text: string): { [string]: any }?
	local ok, value = deps.decode_json(text)
	if ok and util.is_object(value) then
		return value
	end
	return nil
end

-- The decoded login file and its text, or nil plus "missing" or "unreadable".
local function read_login_file(deps: Deps, path: string): ({ [string]: any }?, string?, string?)
	local text, err = deps.read_file(path, creds.MAX_LOGIN_BYTES)
	if text == nil then
		return nil, if err == "missing" then "missing" else "unreadable", nil
	end
	local payload = parse_login(deps, text)
	if payload == nil then
		return nil, "unreadable", nil
	end
	return payload, nil, text
end

-- Reads one Keychain item as JSON: done(payload, nil, nil, text) when found,
-- done(nil) when absent (status 44), done(nil, state, reason) when the lookup
-- failed.
function creds.read_keychain_json(
	deps: Deps,
	argv: { string },
	done: (payload: { [string]: any }?, state: string?, reason: string?, text: string?) -> ()
)
	deps.run(argv, { timeout_ms = creds.KEYCHAIN_TIMEOUT_MS }, function(r)
		if r.timed_out then
			done(nil, "timeout", "keychain-timeout")
		elseif r.status == 0 then
			local payload = parse_login(deps, r.stdout)
			if payload == nil then
				done(nil, "no-credentials", "unreadable-login")
			else
				done(payload, nil, nil, (string.gsub(r.stdout, "\n$", "")))
			end
		elseif r.status == 44 then
			done(nil)
		else
			done(nil, "no-credentials", "keychain-denied")
		end
	end)
end

-- The expiry time, or nil when absent; or nil plus a failure state and reason.
local function expiration(value: any, now: number, scale: number): (number?, string?, string?)
	if value == nil then
		return nil, nil, nil
	end
	local number = util.finite(value)
	if number == nil then
		return nil, "no-credentials", "unreadable-login"
	end
	local expires_at = number / scale
	if not util.in_time_range(expires_at) then
		return nil, "no-credentials", "unreadable-login"
	end
	if expires_at < now then
		return nil, "token-expired", nil
	end
	return expires_at, nil, nil
end

local function stopped(alive: (() -> boolean)?): boolean
	return alive ~= nil and not alive()
end

-- The scopes of a stored login, when it lists them.
local function scopes_of(value: any): { string }?
	if not util.is_list(value) or #value == 0 then
		return nil
	end
	local scopes: { string } = {}
	for _, scope in value do
		if type(scope) ~= "string" then
			return nil
		end
		table.insert(scopes, scope)
	end
	return scopes
end

-- Claude: the macOS Keychain first, then `.credentials.json` only when the
-- item is absent. A denial or timeout never falls back to the file.
function creds.read_claude_login(deps: Deps, config_dir: string?, now: number, done: LoginDone, alive: (() -> boolean)?)
	local directory = config_dir or (deps.home .. "/.claude")
	local service = creds.claude_keychain_service(deps, if config_dir ~= nil then directory else nil)
	local file = directory .. "/.credentials.json"

	local function from_payload(payload: { [string]: any }, store: string, raw: string)
		local oauth = payload.claudeAiOauth
		local token = if util.is_object(oauth) then nonempty(oauth.accessToken) else nil
		if token == nil then
			done(nil, "no-credentials", "unreadable-login")
			return
		end
		local subscription = nonempty(oauth.subscriptionType)
		local plan = if subscription ~= nil then util.title_case(subscription) else nil
		local tier = nonempty(oauth.rateLimitTier)
		local multiplier = if tier ~= nil then string.match(tier, "(%d+)x") else nil
		if plan ~= nil and multiplier ~= nil then
			plan ..= " " .. multiplier .. "x"
		end
		local expires_at, state, reason = expiration(oauth.expiresAt, now, 1000)
		if state ~= nil then
			local refresh = nonempty(oauth.refreshToken)
			if state == "token-expired" and refresh ~= nil then
				done(nil, state, reason, {
					raw = raw,
					access_token = token,
					refresh_token = refresh,
					scopes = scopes_of(oauth.scopes),
					plan = plan,
					store = store,
					service = if store == "keychain" then service else nil,
					path = if store == "file" then file else nil,
				})
			else
				done(nil, state, reason)
			end
			return
		end
		done({
			token = token,
			expires_at = expires_at,
			plan = plan,
			store = store,
			account_id = nil,
			residency = nil,
		})
	end

	local function from_file()
		local payload, err, text = read_login_file(deps, file)
		if payload == nil or text == nil then
			if err == "missing" then
				done(nil, "not-logged-in")
			else
				done(nil, "no-credentials", "unreadable-login")
			end
			return
		end
		from_payload(payload, "file", text)
	end

	if deps.platform ~= "macos" then
		from_file()
		return
	end
	creds.read_keychain_json(deps, { creds.SECURITY, "find-generic-password", "-s", service, "-w" }, function(payload, state, reason, text)
		if stopped(alive) then
			done(nil, "timeout")
		elseif state ~= nil then
			done(nil, state, reason)
		elseif payload ~= nil and text ~= nil then
			from_payload(payload, "keychain", text)
		else
			from_file()
		end
	end)
end

-- The symlink-resolved path of an existing directory (`pwd -P`, path on
-- stdin, never in argv), else the lexically normalized path.
local function canonical_path(deps: Deps, directory: string, done: (path: string) -> ())
	local fallback = util.normalize_path(directory)
	if string.find(directory, "\n", 1, true) ~= nil or not deps.is_dir(directory) then
		done(fallback)
		return
	end
	deps.run(
		{ "/bin/sh", "-c", 'IFS= read -r d && cd -P -- "$d" && pwd -P' },
		{ timeout_ms = creds.CANONICAL_TIMEOUT_MS, stdin = directory .. "\n" },
		function(r)
			if r.status == 0 and not r.timed_out then
				local path = string.match(r.stdout, "^(/[^\n]*)\n?$")
				if path ~= nil then
					done(path)
					return
				end
			end
			done(fallback)
		end
	)
end

-- Codex: `auth.json` in codex_home, CODEX_HOME or ~/.codex first; on macOS a
-- missing file falls back to the hashed "Codex Auth" Keychain account.
function creds.read_codex_login(deps: Deps, codex_home: string?, now: number, done: LoginDone, alive: (() -> boolean)?)
	local configured = codex_home
	if configured == nil or configured == "" then
		local env = deps.getenv("CODEX_HOME")
		configured = if env ~= nil and env ~= "" then env else nil
	end
	local directory: string
	if configured ~= nil then
		local expanded = util.expand_home(configured, deps.home)
		if expanded == nil then
			done(nil, "not-logged-in")
			return
		end
		directory = expanded
	else
		directory = deps.home .. "/.codex"
	end

	local function from_payload(payload: { [string]: any }, store: string)
		local tokens = payload.tokens
		local token = if util.is_object(tokens) then nonempty(tokens.access_token) else nil
		if token == nil then
			local reason = if nonempty(payload.OPENAI_API_KEY) ~= nil then "api-key-login" else "unreadable-login"
			done(nil, "no-credentials", reason)
			return
		end
		local claims = deps.jwt_claims(token)
		if type(claims) ~= "table" then
			claims = {}
		end
		local expires_at, state, reason = expiration(claims.exp, now, 1)
		if state ~= nil then
			done(nil, state, reason)
			return
		end
		local auth = claims["https://api.openai.com/auth"]
		if not util.is_object(auth) then
			auth = {}
		end
		local plan_type = nonempty(auth.chatgpt_plan_type)
		done({
			token = token,
			expires_at = expires_at,
			plan = if plan_type ~= nil then util.title_case(plan_type) else nil,
			store = store,
			account_id = nonempty(tokens.account_id) or nonempty(auth.chatgpt_account_id),
			residency = nonempty(auth.chatgpt_data_residency) or nonempty(auth.chatgpt_compute_residency),
		})
	end

	local payload, err = read_login_file(deps, directory .. "/auth.json")
	if payload ~= nil then
		from_payload(payload, "file")
		return
	end
	if err ~= "missing" then
		done(nil, "no-credentials", "unreadable-login")
		return
	end
	if deps.platform ~= "macos" then
		done(nil, "not-logged-in")
		return
	end
	canonical_path(deps, directory, function(canonical)
		if stopped(alive) then
			done(nil, "timeout")
			return
		end
		local argv = {
			creds.SECURITY,
			"find-generic-password",
			"-s",
			"Codex Auth",
			"-a",
			creds.codex_keychain_account(deps, canonical),
			"-w",
		}
		creds.read_keychain_json(deps, argv, function(found, state, reason)
			if stopped(alive) then
				done(nil, "timeout")
			elseif state ~= nil then
				done(nil, state, reason)
			elseif found == nil then
				done(nil, "not-logged-in")
			else
				from_payload(found, "keychain")
			end
		end)
	end)
end

return creds
