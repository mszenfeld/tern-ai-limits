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
-- OpenRouter hidden, the invalid-json issue and `failed` set.
function config.failed(): Settings
	return {
		entries = {},
		openrouter = false,
		intervals = settings.default_intervals(),
		issues = { { field = "config.json", reason = "invalid-json" } },
		failed = true,
	}
end

-- A missing file gives the default accounts. An unreadable or oversized file,
-- invalid JSON or a root that is not an object gives config.failed().
function config.load(deps: Deps, data_dir: string): Settings
	local text, err = deps.read_file(config.path(data_dir), config.MAX_BYTES)
	if text == nil then
		if err == "missing" then
			return settings.parse({}, deps.home, deps.getenv, deps.is_dir)
		end
		return config.failed()
	end
	if string.match(text, "^%s*{") == nil then
		return config.failed()
	end
	local ok, value = deps.decode_json(text)
	if not ok or type(value) ~= "table" then
		return config.failed()
	end
	return settings.parse(value, deps.home, deps.getenv, deps.is_dir)
end

-- The starter config.json: the detected default accounts and the default intervals.
function config.template(deps: Deps): string
	local defaults = settings.parse({}, deps.home, deps.getenv, deps.is_dir)
	local accounts: { any } = {}
	for _, entry in defaults.entries do
		if entry.kind == "account" then
			table.insert(accounts, {
				id = entry.id,
				vendor = entry.vendor,
				label = entry.label,
				config_dir = entry.config_dir,
				codex_home = entry.codex_home,
			})
		end
	end
	return deps.encode_json({
		accounts = deps.json_array(accounts),
		intervals = settings.default_intervals(),
	}, true)
end

-- Writes the template when config.json is missing; returns the write error, if any.
function config.ensure(deps: Deps, data_dir: string): string?
	local path = config.path(data_dir)
	if deps.exists(path) then
		return nil
	end
	return deps.write_file(path, config.template(deps))
end

return config
