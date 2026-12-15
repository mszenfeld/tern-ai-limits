--!strict
-- Claude usage from the status line and the plan from CLI auth status.

local freshness = require("../freshness")
local plans = require("../plans")
local result = require("../result")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type AccountSpec = types.AccountSpec
type SourceResult = types.SourceResult
type Window = { kind: string, used_pct: number, reset_at: string }

local claude = {}

local MAX_SNAPSHOT_BYTES = 8192
local MAX_AUTH_BYTES = 16384
local AUTH_TIMEOUT_MS = 2000

function claude.directory(deps: Deps, config_dir: string?): string
	return if config_dir ~= nil then util.normalize_path(config_dir) else deps.home .. "/.claude"
end

function claude.auth_status(deps: Deps, config_dir: string?, timeout_ms: number, done: (types.RunResult) -> ())
	-- An explicit override, even to ~/.claude, changes Claude Code's global
	-- configuration file. Without one, launch exactly as the default CLI.
	local timeout = math.min(timeout_ms, AUTH_TIMEOUT_MS)
	if config_dir == nil then
		deps.run({ "env", "-u", "CLAUDE_CONFIG_DIR", "claude", "auth", "status" }, { timeout_ms = timeout }, done)
	else
		deps.run({ "claude", "auth", "status" }, {
			timeout_ms = timeout,
			env = { CLAUDE_CONFIG_DIR = claude.directory(deps, config_dir) },
		}, done)
	end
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

local function read_snapshot(deps: Deps, spec: AccountSpec, now: number): SourceResult
	local directory = claude.directory(deps, spec.config_dir)
	local path = (if directory == "/" then "" else directory) .. "/ai-limits-status.json"
	local text, failure = deps.read_file(path, MAX_SNAPSHOT_BYTES)
	if text == nil then
		return if failure == "missing" then result.make("not-configured", "claude-statusline-missing") else result.make("error", "bad-response")
	end

	local ok, payload = deps.decode_json(text)
	if not ok or not util.is_object(payload) or payload.schema ~= 1 then
		return result.make("error", "bad-response")
	end
	local observed_at = epoch_seconds(payload.observed_at)
	if observed_at == nil or observed_at > now then
		return result.make("error", "bad-response")
	end

	local windows: { Window } = {}
	if not add_window(windows, payload.five_hour, "session") or not add_window(windows, payload.seven_day, "week") then
		return result.make("error", "bad-response")
	end
	return {
		state = if payload.five_hour == nil and payload.seven_day ~= nil then "no-session" else "ok",
		observed_at = observed_at,
		data = { windows = windows },
	}
end

function claude.fetch(
	deps: Deps,
	spec: AccountSpec,
	timeout_ms: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?,
	fallback: { run: () -> (), after: number? }?
)
	if alive ~= nil and not alive() then
		done(result.make("timeout"))
		return
	end
	local now = deps.now()
	local outcome = read_snapshot(deps, spec, now)
	local data = outcome.data
	local observed = outcome.observed_at
	if fallback ~= nil then
		if freshness.needs_claude_reading(outcome.state, observed, if data then data.windows else nil, now)
			or (fallback.after ~= nil and observed ~= nil and observed <= fallback.after) then
			fallback.run()
			return
		end
	end
	if spec.plan ~= nil or observed == nil or data == nil then
		done(outcome)
		return
	end

	-- This lookup is optional: don't turn usable limits into an error when the
	-- CLI or its subscription field is unavailable. Keep only a known label.
	claude.auth_status(deps, spec.config_dir, timeout_ms, function(auth)
		if alive ~= nil and not alive() then
			return
		end
		if auth.status == 0 and not auth.timed_out and #auth.stdout <= MAX_AUTH_BYTES then
			local decoded, status = deps.decode_json(auth.stdout)
			if decoded and util.is_object(status) and status.loggedIn == true and status.authMethod == "claude.ai" then
				data.plan = plans.label("claude", status.subscriptionType)
			end
		end
		done(outcome)
	end)
end

return claude
