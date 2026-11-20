--!strict
-- OpenRouter credits balance with the plugin's own Keychain key
-- (port of ai_limits/sources/openrouter.py, without the core-key fallback).

local http = require("../http")
local result = require("../result")
local secrets = require("../secrets")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type SourceResult = types.SourceResult

local openrouter = {}

openrouter.URL = "https://openrouter.ai/api/v1/credits"
openrouter.KEY_NAME = "AI_LIMITS_OPENROUTER_KEY"

-- Auto mode without a stored key: nothing to show and nothing to cache.
openrouter.SKIP = result.make("skip")

-- Reads the remaining balance; a rejected key needs a Management key.
-- With `auto`, a missing key gives openrouter.SKIP instead of a failure.
function openrouter.fetch(
	deps: Deps,
	timeout_ms: number,
	auto: boolean,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?
)
	secrets.read(deps, openrouter.KEY_NAME, function(key, state, reason)
		if state ~= nil then
			done(result.make(state, reason))
			return
		end
		if key == nil then
			done(if auto then openrouter.SKIP else result.make("no-credentials", "openrouter-key-missing"))
			return
		end
		if alive ~= nil and not alive() then
			done(result.make("timeout"))
			return
		end
		local headers = { { name = "Authorization", value = "Bearer " .. key } }
		http.get_json(deps, openrouter.URL, headers, timeout_ms, function(payload, failure)
			local metadata = { key_name = openrouter.KEY_NAME }
			if failure ~= nil then
				if failure.status == 401 or failure.status == 403 then
					done(result.make("error", "key-rejected", failure.status, metadata))
				else
					done(result.make(failure.state, failure.reason, failure.status, metadata))
				end
				return
			end
			local data = if util.is_object(payload) then payload.data else nil
			if not util.is_object(data) then
				done(result.make("error", "bad-response", nil, metadata))
				return
			end
			local total = util.finite(data.total_credits)
			local used = util.finite(data.total_usage)
			if total == nil or used == nil then
				done(result.make("error", "bad-response", nil, metadata))
				return
			end
			done(result.make("ok", nil, nil, {
				key_name = openrouter.KEY_NAME,
				balance_usd = util.round(total - used, 2),
			}))
		end)
	end)
end

return openrouter
