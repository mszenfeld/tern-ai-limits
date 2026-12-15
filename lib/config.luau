--!strict
-- The plugin's config.json: loading, the starter template and first-run creation.

local settings = require("./settings")
local types = require("./types")

type Deps = types.Deps
type Settings = types.Settings

local config = {}

config.MAX_BYTES = 64 * 1024

function config.path(data_dir: string): string
	return data_dir .. "/config.json"
end

-- Settings for a config.json that exists but cannot be used: no accounts,
-- OpenRouter hidden, a config issue and `failed` set.
function config.failed(reason: "config-unreadable" | "invalid-json"): Settings
	return {
		entries = {},
		openrouter = false,
		intervals = settings.default_intervals(),
		issues = { { field = "config.json", reason = reason } },
		failed = true,
	}
end

-- A missing file gives the default accounts. Read failures and invalid
-- contents both keep the existing cache, with separate diagnostics.
function config.load(deps: Deps, data_dir: string): Settings
	local text, err = deps.read_file(config.path(data_dir), config.MAX_BYTES)
	if text == nil then
		if err == "missing" then
			return settings.parse({}, deps.home, deps.getenv, deps.is_dir)
		end
		return config.failed("config-unreadable")
	end
	if string.match(text, "^%s*{") == nil then
		return config.failed("invalid-json")
	end
	local ok, value = deps.decode_json(text)
	if not ok or type(value) ~= "table" then
		return config.failed("invalid-json")
	end
	return settings.parse(value, deps.home, deps.getenv, deps.is_dir)
end

-- Writes the template when config.json is missing; returns the write error, if any.
-- Omit accounts so discovery keeps working after a user signs in to a CLI.
function config.ensure(deps: Deps, data_dir: string): string?
	local path = config.path(data_dir)
	if deps.exists(path) then
		return nil
	end
	return deps.write_file(path, deps.encode_json({ intervals = settings.default_intervals() }, true))
end

return config
