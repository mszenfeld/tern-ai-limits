--!strict
-- OpenRouter credits balance with a key from the Keychain (port of
-- ai_limits/sources/openrouter.py, without the core-key fallback).

local http = require("../http")
local result = require("../result")
local secrets = require("../secrets")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type KeyRef = types.KeyRef
type SourceResult = types.SourceResult

local openrouter = {}

openrouter.URL = "https://openrouter.ai/api/v1/credits"
openrouter.KEY_NAME = "AI_LIMITS_OPENROUTER_KEY"

-- Auto mode without a stored key: nothing to show and nothing to cache.
openrouter.SKIP = result.make("skip")

-- Reads the remaining balance; a rejected key needs a Management key.
-- `keychain` is the item config.json's `keys` names for the key. With `auto`
-- and no such item, a missing key gives openrouter.SKIP instead of a failure.
function openrouter.fetch(
	deps: Deps,
	timeout_ms: number,
	auto: boolean,
	keychain: KeyRef?,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?
)
	local metadata = {
		key_name = openrouter.KEY_NAME,
		key_service = if keychain ~= nil then keychain.service else nil,
	}
	-- Before the request, only include key metadata for an explicitly selected
	-- item so the hint can name it.
	local early = if keychain ~= nil then metadata else nil
	secrets.read(deps, openrouter.KEY_NAME, keychain, function(key, state, reason)
		if state ~= nil then
			done(result.make(state, reason, nil, early and table.clone(early)))
			return
		end
		if key == nil then
			done(
				if auto and keychain == nil
					then openrouter.SKIP
					else result.make("no-credentials", "openrouter-key-missing", nil, early and table.clone(early))
			)
			return
		end
		if alive ~= nil and not alive() then
			done(result.make("timeout"))
			return
		end
		local headers = { { name = "Authorization", value = "Bearer " .. key } }
		http.get_json(deps, openrouter.URL, headers, timeout_ms, function(payload, failure)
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
				key_service = metadata.key_service,
				balance_usd = util.round(total - used, 2),
			}))
		end)
	end)
end

return openrouter
