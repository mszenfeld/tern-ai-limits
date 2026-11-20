--!strict
-- API keys stored by the user in the macOS Keychain, service "tern-ai-limits".
-- The host half has no tern.secrets, so it asks /usr/bin/security.

local types = require("./types")

type Deps = types.Deps

local secrets = {}

secrets.SERVICE = "tern-ai-limits"
secrets.TIMEOUT_MS = 10000

-- Calls done(value) with the stored key, done(nil) when it is absent (or on
-- other platforms), or done(nil, state, reason) when the lookup failed.
function secrets.read(deps: Deps, name: string, done: (value: string?, state: string?, reason: string?) -> ())
	if deps.platform ~= "macos" then
		done(nil)
		return
	end
	local argv = { "/usr/bin/security", "find-generic-password", "-s", secrets.SERVICE, "-a", name, "-w" }
	deps.run(argv, { timeout_ms = secrets.TIMEOUT_MS }, function(r)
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
