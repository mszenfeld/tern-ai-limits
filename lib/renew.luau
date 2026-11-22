--!strict
-- Renews an expired Claude Code login the way Claude Code does: its refresh
-- token goes to Anthropic's OAuth token endpoint, and the new tokens go back
-- where Claude Code keeps them (its Keychain item through `security -i`, or
-- .credentials.json), so Claude Code goes on with them. Only the token
-- fields of `claudeAiOauth` change; the rest of the stored JSON stays byte
-- for byte. Tokens travel on stdin only and are never logged or cached.
--
-- Refresh tokens are single-use: once the endpoint answered, the new tokens
-- are written back even when the refresh that asked has run out of time.

local creds = require("./creds")
local http = require("./http")
local types = require("./types")
local util = require("./util")

type Deps = types.Deps
type ExpiredLogin = creds.ExpiredLogin

-- done(token) with the new access token, else done(nil, state, reason, status).
export type RenewDone = (token: string?, state: string?, reason: string?, status: number?) -> ()

local renew = {}

renew.TOKEN_URL = "https://platform.claude.com/v1/oauth/token"
renew.CLIENT_ID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
renew.SECURITY = "/usr/bin/security"
renew.TIMEOUT_MS = 10000
-- `security -i` reads one command per line into a 4 KiB buffer and cuts a
-- longer line, storing a damaged item; Claude Code keeps its writes to this
-- length, and so does this module.
renew.MAX_COMMAND = 4032
-- Room for new tokens longer than the old ones, in bytes of the stored JSON.
-- New tokens come in the old ones' format, so their length doesn't change.
local GROWTH = 16

-- SHA-256 of refresh tokens the endpoint refused: a dead token is not sent
-- again, however often the source is due.
local refused: { [string]: boolean } = {}

local function is_token(value: any): boolean
	return type(value) == "string" and string.match(value, "^[%w%-%._~%+/=]+$") ~= nil
end

local function hex(text: string): string
	return (string.gsub(text, ".", function(c: string): string
		return string.format("%02x", string.byte(c))
	end))
end

-- `s` with the one plain occurrence of `old` replaced, or nil when `old`
-- occurs zero or several times.
local function replace_once(s: string, old: string, new: string): string?
	local first = string.find(s, old, 1, true)
	if first == nil or string.find(s, old, first + 1, true) ~= nil then
		return nil
	end
	return string.sub(s, 1, first - 1) .. new .. string.sub(s, first + #old)
end

-- Where the object value of the top-level key `claudeAiOauth` starts and
-- ends in `raw` (its braces included).
local function oauth_span(raw: string): (number?, number?)
	local _, open = string.find(raw, '"claudeAiOauth"%s*:%s*{')
	if open == nil then
		return nil, nil
	end
	local depth = 0
	local in_string = false
	local i = open
	while i <= #raw do
		local c = string.sub(raw, i, i)
		if in_string then
			if c == "\\" then
				i += 1
			elseif c == '"' then
				in_string = false
			end
		elseif c == '"' then
			in_string = true
		elseif c == "{" then
			depth += 1
		elseif c == "}" then
			depth -= 1
			if depth == 0 then
				return open, i
			end
		end
		i += 1
	end
	return nil, nil
end

-- `raw` with the access token, refresh token and expiresAt of its
-- `claudeAiOauth` object replaced, everything else kept; nil when the object
-- doesn't hold exactly one of each.
function renew.patch(raw: string, old_access: string, old_refresh: string, access: string, refresh: string, expires_ms: number): string?
	local open, close = oauth_span(raw)
	if open == nil or close == nil then
		return nil
	end
	local span: string? = string.sub(raw, open, close)
	span = replace_once(span :: string, '"' .. old_access .. '"', '"' .. access .. '"')
	if span ~= nil and refresh ~= old_refresh then
		span = replace_once(span, '"' .. old_refresh .. '"', '"' .. refresh .. '"')
	end
	if span == nil then
		return nil
	end
	local count = 0
	local patched = string.gsub(span, '("expiresAt"%s*:%s*)%-?%d[%d%.eE%+%-]*', function(key: string): string
		count += 1
		return key .. string.format("%d", expires_ms)
	end)
	if count ~= 1 then
		return nil
	end
	return string.sub(raw, 1, open - 1) .. patched .. string.sub(raw, close + 1)
end

-- The `security -i` line that stores `text` in the item (account, service).
local function keychain_command(account: string, service: string, text: string): string
	return 'add-generic-password -U -a "' .. account .. '" -s "' .. service .. '" -X "' .. hex(text) .. '"\n'
end

-- The Keychain item's account name, read from its attributes (`-w` absent,
-- so no secret is printed), or nil.
local function keychain_account(deps: Deps, service: string, done: (account: string?) -> ())
	deps.run({ renew.SECURITY, "find-generic-password", "-s", service }, { timeout_ms = renew.TIMEOUT_MS }, function(r)
		local account = if r.status == 0 and not r.timed_out then string.match(r.stdout, '"acct"<blob>="([^"\n]*)"') else nil
		done(if account ~= nil and string.match(account, "^[%w%._@%-]+$") ~= nil then account else nil)
	end)
end

-- Stores `text` where `login` came from and reads it back; done(true) only
-- when the stored text is exactly `text`.
local function store(deps: Deps, login: ExpiredLogin, account: string?, text: string, done: (ok: boolean) -> ())
	if login.store == "file" then
		local path = login.path :: string
		if deps.write_file(path, text) ~= nil then
			done(false)
			return
		end
		local back = deps.read_file(path, creds.MAX_LOGIN_BYTES)
		done(back == text)
		return
	end
	local service = login.service :: string
	local command = keychain_command(account :: string, service, text)
	if #command > renew.MAX_COMMAND then
		done(false)
		return
	end
	deps.run({ renew.SECURITY, "-i" }, { timeout_ms = renew.TIMEOUT_MS, stdin = command }, function(written)
		if written.status ~= 0 or written.timed_out then
			done(false)
			return
		end
		deps.run({ renew.SECURITY, "find-generic-password", "-s", service, "-w" }, { timeout_ms = renew.TIMEOUT_MS }, function(r)
			done(r.status == 0 and not r.timed_out and (string.gsub(r.stdout, "\n$", "")) == text)
		end)
	end)
end

-- Renews `login`: done(token) once the new tokens are stored, else done(nil,
-- state, reason, status). A login that can't be written back safely (an
-- unexpected service or account name, an item too large for `security -i`)
-- is left alone: done(nil, "token-expired").
function renew.claude(deps: Deps, login: ExpiredLogin, timeout_ms: number, done: RenewDone, alive: (() -> boolean)?)
	local refused_key = deps.sha256_hex(login.refresh_token)
	if refused[refused_key] then
		done(nil, "token-expired", "renew-rejected")
		return
	end
	if not is_token(login.access_token) or not is_token(login.refresh_token) then
		done(nil, "token-expired")
		return
	end

	local function exchange(account: string?)
		if alive ~= nil and not alive() then
			done(nil, "timeout")
			return
		end
		local request: { [string]: any } = {
			grant_type = "refresh_token",
			refresh_token = login.refresh_token,
			client_id = renew.CLIENT_ID,
		}
		if login.scopes ~= nil then
			request.scope = table.concat(login.scopes, " ")
		end
		local headers = {
			{ name = "Content-Type", value = "application/json" },
			{ name = "Accept", value = "application/json" },
		}
		http.post_json(deps, renew.TOKEN_URL, headers, deps.encode_json(request, false), timeout_ms, function(value, failure)
			if failure ~= nil then
				if failure.status == 400 or failure.status == 401 then
					refused[refused_key] = true
					done(nil, "token-expired", "renew-rejected", failure.status)
				else
					done(nil, failure.state, failure.reason, failure.status)
				end
				return
			end
			local access = if util.is_object(value) then value.access_token else nil
			local refresh = if util.is_object(value) then value.refresh_token or login.refresh_token else nil
			local expires_in = if util.is_object(value) then util.finite(value.expires_in) else nil
			if not is_token(access) or not is_token(refresh) or expires_in == nil or expires_in <= 0 then
				deps.warn("ai-limits: claude login renewal answered without tokens")
				done(nil, "error", "bad-response")
				return
			end
			local expires_ms = math.floor((deps.now() + expires_in) * 1000)
			local text = renew.patch(login.raw, login.access_token, login.refresh_token, access, refresh, expires_ms)
			if text == nil then
				deps.warn("ai-limits: renewed claude login not saved")
				done(nil, "error", "renew-not-saved")
				return
			end
			-- No `alive` check from here on: the old refresh token is spent.
			store(deps, login, account, text, function(ok)
				if ok then
					done(access)
				else
					deps.warn("ai-limits: renewed claude login not saved")
					done(nil, "error", "renew-not-saved")
				end
			end)
		end)
	end

	if login.store == "file" then
		exchange(nil)
		return
	end
	local service = login.service
	if service == nil or string.match(service, '^[%w %._%-]+$') == nil then
		done(nil, "token-expired")
		return
	end
	keychain_account(deps, service, function(account)
		local largest = #login.raw + GROWTH
		if account == nil or #keychain_command(account, service, string.rep(" ", largest)) > renew.MAX_COMMAND then
			done(nil, "token-expired")
			return
		end
		exchange(account)
	end)
end

-- Forgets refused refresh tokens (tests).
function renew.reset()
	table.clear(refused)
end

return renew
