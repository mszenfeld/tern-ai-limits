--!strict
-- API keys in the macOS Keychain: by default service "tern-ai-limits" with
-- the key name as the account, or any generic password config.json's `keys`
-- names for it. The host half has no tern.secrets, so it asks
-- /usr/bin/security.

local types = require("./types")

type Deps = types.Deps
type KeyRef = types.KeyRef

local secrets = {}

secrets.SERVICE = "tern-ai-limits"
secrets.TIMEOUT_MS = 10000

-- The `find-generic-password` argv for key `name`, from `ref` when given.
function secrets.argv(name: string, ref: KeyRef?): { string }
	local argv = { "/usr/bin/security", "find-generic-password", "-s", if ref ~= nil then ref.service else secrets.SERVICE }
	local account = if ref ~= nil then ref.account else name
	if account ~= nil then
		table.insert(argv, "-a")
		table.insert(argv, account)
	end
	table.insert(argv, "-w")
	return argv
end

-- Calls done(value) with the stored key, done(nil) when it is absent (or on
-- other platforms), or done(nil, state, reason) when the lookup failed.
function secrets.read(deps: Deps, name: string, ref: KeyRef?, done: (value: string?, state: string?, reason: string?) -> ())
	if deps.platform ~= "macos" then
		done(nil)
		return
	end
	deps.run(secrets.argv(name, ref), { timeout_ms = secrets.TIMEOUT_MS }, function(r)
		if r.timed_out then
			done(nil, "timeout", "keychain-timeout")
		elseif r.status == 0 then
			local value = r.stdout
			if string.sub(value, -1) == "\n" then
				value = string.sub(value, 1, -2)
			end
			if value == "" then
				done(nil)
			else
				done(value)
			end
		elseif r.status == 44 then
			done(nil)
		else
			done(nil, "no-credentials", "keychain-denied")
		end
	end)
end

return secrets
