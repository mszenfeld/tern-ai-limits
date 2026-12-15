--!strict
-- Claude subscription windows from the local status line snapshot.

local result = require("../result")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type AccountSpec = types.AccountSpec
type SourceResult = types.SourceResult
type Window = { kind: string, used_pct: number, reset_at: string }

local claude = {}

local MAX_SNAPSHOT_BYTES = 8192

function claude.directory(deps: Deps, config_dir: string?): string
	return if config_dir ~= nil then util.normalize_path(config_dir) else deps.home .. "/.claude"
end

local function epoch_seconds(raw: any): number?
	local value = util.finite(raw)
	if value == nil or value < 0 or value ~= math.floor(value) or not util.in_time_range(value) then
		return nil
	end
	return value
end

local function add_window(windows: { Window }, raw: any, kind: string): boolean
	if raw == nil then
		return true
	end
	if not util.is_object(raw) then
		return false
	end
	local used = util.finite(raw.used_percentage)
	local reset = epoch_seconds(raw.resets_at)
	if used == nil or used < 0 or used > 100 or reset == nil then
		return false
	end
	table.insert(windows, { kind = kind, used_pct = util.round(used, 1), reset_at = util.iso_utc(reset) })
	return true
end

function claude.fetch(
	deps: Deps,
	spec: AccountSpec,
	_timeout_ms: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?
)
	if alive ~= nil and not alive() then
		done(result.make("timeout"))
		return
	end

	local directory = claude.directory(deps, spec.config_dir)
	local path = (if directory == "/" then "" else directory) .. "/ai-limits-status.json"
	local text, failure = deps.read_file(path, MAX_SNAPSHOT_BYTES)
	if text == nil then
		done(if failure == "missing" then result.make("not-configured", "claude-statusline-missing") else result.make("error", "bad-response"))
		return
	end

	local ok, payload = deps.decode_json(text)
	if not ok or not util.is_object(payload) or payload.schema ~= 1 then
		done(result.make("error", "bad-response"))
		return
	end
	local observed_at = epoch_seconds(payload.observed_at)
	if observed_at == nil or observed_at > deps.now() then
		done(result.make("error", "bad-response"))
		return
	end

	local windows: { Window } = {}
	if not add_window(windows, payload.five_hour, "session") or not add_window(windows, payload.seven_day, "week") then
		done(result.make("error", "bad-response"))
		return
	end
	done({
		state = if payload.five_hour == nil and payload.seven_day ~= nil then "no-session" else "ok",
		observed_at = observed_at,
		data = { windows = windows },
	})
end

return claude
