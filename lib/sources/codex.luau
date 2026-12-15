--!strict
-- Read-only Codex account usage over the App Server's local JSONL transport.

local decimal = require("../decimal")
local result = require("../result")
local types = require("../types")
local util = require("../util")

type Deps = types.Deps
type AccountSpec = types.AccountSpec
type SourceResult = types.SourceResult

local codex = {}

local MAX_FRAME_BYTES = 256 * 1024

-- The only messages this client sends. Stdin and client metadata contain
-- no account or credential data.
local INITIALIZE = '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"tern_ai_limits","title":"AI Limits","version":"0.1.0"}}}\n'
local INITIALIZED = '{"method":"initialized"}\n'
local READ_ACCOUNT = '{"id":2,"method":"account/read","params":{"refreshToken":false}}\n'
local READ_LIMITS = '{"id":3,"method":"account/rateLimits/read"}\n'

-- Public PlanType values. Ignore unknown values rather than persist arbitrary
-- strings from the child. In particular "unknown" is not a plan to display.
local PLANS: { [string]: string } = {
	free = "Free",
	go = "Go",
	plus = "Plus",
	pro = "Pro",
	prolite = "Prolite",
	promax = "Promax",
	team = "Team",
	self_serve_business_prolite = "Self_Serve_Business_Prolite",
	self_serve_business_usage_based = "Self_Serve_Business_Usage_Based",
	business = "Business",
	ent26 = "Ent26",
	hc_consumption = "Hc_Consumption",
	law = "Law",
	finserv = "Finserv",
	enterprise_cbp_automation = "Enterprise_Cbp_Automation",
	enterprise_cbp_usage_based = "Enterprise_Cbp_Usage_Based",
	enterprise = "Enterprise",
	edu = "Edu",
	edu_plus = "Edu_Plus",
	edu_pro = "Edu_Pro",
	sci = "Sci",
	sci_plus = "Sci_Plus",
}

local function plan_type(value: any): string?
	return if type(value) == "string" then PLANS[value] else nil
end

local function is_object(value: any): boolean
	-- Tern preserves the array tag even when the array has no elements.
	return util.is_object(value) and getmetatable(value) ~= "json array"
end

-- Resolves codex_home, CODEX_HOME or ~/.codex without touching the filesystem.
-- An invalid explicit or environment value does not fall back.
function codex.directory(deps: Deps, codex_home: string?): string?
	local configured = codex_home
	if configured == nil or configured == "" then
		local env = deps.getenv("CODEX_HOME")
		configured = if env ~= nil and env ~= "" then env else nil
	end
	return if configured ~= nil then util.expand_home(configured, deps.home) else deps.home .. "/.codex"
end

local function add_window(windows: { { [string]: any } }, raw: any, kind: string, model: string?): boolean
	if raw == nil then
		return true
	end
	if not is_object(raw) then
		return false
	end
	local used = util.finite(raw.usedPercent)
	local minutes = util.finite(raw.windowDurationMins)
	local reset_at = util.finite(raw.resetsAt)
	if used == nil
		or (raw.windowDurationMins ~= nil and (minutes == nil or minutes <= 0 or minutes % 1 ~= 0))
		or (raw.resetsAt ~= nil and (reset_at == nil or reset_at < 0 or reset_at % 1 ~= 0 or not util.in_time_range(reset_at)))
	then
		return false
	end
	local seconds = nil
	if minutes == 300 then
		kind = "session"
	elseif minutes == 10080 then
		kind = "week"
	elseif minutes ~= nil then
		kind, seconds = "window", util.finite(minutes * 60)
		if seconds == nil then
			return false
		end
	end
	table.insert(windows, {
		kind = kind,
		model = model,
		seconds = seconds,
		used_pct = util.round(math.clamp(used, 0, 100), 1),
		reset_at = if reset_at ~= nil then util.iso_utc(reset_at) else nil,
	})
	return true
end

-- Keep display labels, not arbitrary strings such as paths or addresses.
local function safe_label(raw: string?): string?
	if raw == nil or #raw > 64 then
		return nil
	end
	local label = util.trim(raw)
	return if string.match(label, "^[%w][%w ._+%-]*$") ~= nil then label else nil
end

local function add_windows(windows: { { [string]: any } }, bucket: any, model: string?): boolean
	return add_window(windows, bucket.primary, "session", model) and add_window(windows, bucket.secondary, "week", model)
end

local function parse_snapshot(payload: { [string]: any }, account_plan: string?): { [string]: any }?
	-- rateLimits is required even if both window slots are null. A plan or
	-- credits alone do not turn an unrecognized RPC result into a reading.
	local base = payload.rateLimits
	if not is_object(base) or (base.limitId ~= nil and type(base.limitId) ~= "string") then
		return nil
	end
	local windows: { { [string]: any } } = {}
	if not add_windows(windows, base, nil) then
		return nil
	end

	local additional = payload.rateLimitsByLimitId
	if additional ~= nil then
		if not is_object(additional) then
			return nil
		end
		-- The backward-compatible bucket is also present in the map.
		local base_id = base.limitId or "codex"
		local ids: { string } = {}
		for id in additional do
			if type(id) ~= "string" then
				return nil
			end
			if id ~= base_id then
				table.insert(ids, id)
			end
		end
		table.sort(ids)
		for _, id in ids do
			local bucket = additional[id]
			if not is_object(bucket) or (bucket.limitName ~= nil and type(bucket.limitName) ~= "string") then
				return nil
			end
			local model = safe_label(bucket.limitName) or safe_label(id)
			if model ~= nil and not add_windows(windows, bucket, model) then
				return nil
			end
		end
	end

	local banked_resets = nil
	local reset_credits = payload.rateLimitResetCredits
	if reset_credits ~= nil then
		banked_resets = if is_object(reset_credits) then util.finite(reset_credits.availableCount) else nil
		if banked_resets == nil or banked_resets < 0 or banked_resets % 1 ~= 0 then
			return nil
		end
	end

	local codex_credits = nil
	local credits = base.credits
	if credits ~= nil then
		if not is_object(credits) or type(credits.hasCredits) ~= "boolean" or type(credits.unlimited) ~= "boolean"
			or (credits.balance ~= nil and type(credits.balance) ~= "string")
		then
			return nil
		end
		if credits.hasCredits then
			local raw = credits.balance
			local balance = if decimal.parse(raw) ~= nil then util.finite(tonumber(util.trim(raw))) else nil
			codex_credits = {
				balance = if balance ~= nil then util.round(balance, 2) else nil,
				unlimited = credits.unlimited,
			}
		end
	end

	return {
		plan = plan_type(base.planType) or account_plan,
		windows = windows,
		banked_resets = banked_resets,
		codex_credits = codex_credits,
	}
end

function codex.fetch(
	deps: Deps,
	spec: AccountSpec,
	timeout_ms: number,
	done: (SourceResult) -> (),
	alive: (() -> boolean)?
)
	if timeout_ms <= 0 or (alive ~= nil and not alive()) then
		done(result.make("timeout"))
		return
	end
	local directory = codex.directory(deps, spec.codex_home)
	if directory == nil then
		done(result.make("error", "codex-home-invalid"))
		return
	end

	local child: types.ChildHandle? = nil
	local timer: types.TimerHandle? = nil
	local finished = false
	local expected_id: number? = nil
	local account_plan: string? = nil
	local parts: { string } = {}
	local frame_bytes = 0

	local function finish(outcome: SourceResult)
		if finished then
			return
		end
		-- A fake can invoke exit synchronously inside stop().
		finished = true
		table.clear(parts)
		if timer ~= nil then
			pcall(timer.cancel, timer)
			timer = nil
		end
		if child ~= nil then
			pcall(child.stop, child)
			child = nil
		end
		done(outcome)
	end

	local function can_continue(): boolean
		if finished then
			return false
		end
		if alive ~= nil and not alive() then
			finish(result.make("timeout"))
			return false
		end
		return true
	end

	local function app_server_error()
		finish(result.make("error", "codex-app-server-error"))
	end

	local function bad_response()
		finish(result.make("error", "bad-response"))
	end

	local function send(frame: string, id: number?)
		local handle = child
		if handle ~= nil and can_continue() then
			expected_id = id
			if not pcall(handle.write, handle, frame) then
				app_server_error()
			end
		end
	end

	-- Returns the next request ID. Don't write it while still processing a
	-- chunk: writes may synchronously deliver more stdout in the test port.
	local function receive(frame: string): number?
		local decoded, message = deps.decode_json(frame)
		if not decoded or not is_object(message) then
			bad_response()
			return nil
		end
		if message.method ~= nil then
			if message.id ~= nil then
				-- Never respond to a server request, including auth refresh.
				app_server_error()
			elseif type(message.method) ~= "string" or message.method == "" then
				bad_response()
			end
			return nil
		end
		local id = expected_id
		if id == nil or message.id ~= id then
			return nil
		end
		expected_id = nil
		local payload = message.result
		if message.error ~= nil then
			if payload == nil and is_object(message.error) and message.error.code == -32601 then
				finish(result.make("error", "codex-app-server-unsupported"))
			else
				app_server_error()
			end
			return nil
		end
		if not is_object(payload) then
			bad_response()
			return nil
		end
		if id == 1 then
			return 2
		elseif id == 2 then
			local account = payload.account
			if type(payload.requiresOpenaiAuth) ~= "boolean" then
				bad_response()
			elseif account == nil then
				finish(result.make("not-logged-in"))
			elseif not is_object(account) or type(account.type) ~= "string" or account.type == "" then
				bad_response()
			elseif account.type == "apiKey" then
				finish(result.make("no-credentials", "api-key-login"))
			elseif account.type ~= "chatgpt" then
				finish(result.make("no-credentials", "unsupported-login"))
			else
				account_plan = plan_type(account.planType)
				return 3
			end
		else
			local snapshot = parse_snapshot(payload, account_plan)
			if snapshot == nil then
				bad_response()
			else
				finish(result.make("ok", nil, nil, snapshot))
			end
		end
		return nil
	end

	local function stdout(chunk: string)
		if not can_continue() then
			return
		end
		local next_id: number? = nil
		local first = 1
		while first <= #chunk and not finished do
			local lf = string.find(chunk, "\n", first, true)
			local last = if lf ~= nil then lf - 1 else #chunk
			frame_bytes += last - first + 1
			if frame_bytes > MAX_FRAME_BYTES then
				bad_response()
				return
			end
			if lf == nil then
				table.insert(parts, string.sub(chunk, first, last))
				break
			end
			if frame_bytes > 0 then
				local frame = string.sub(chunk, first, last)
				if #parts > 0 then
					table.insert(parts, frame)
					frame = table.concat(parts)
					table.clear(parts)
				end
				frame_bytes = 0
				next_id = receive(frame) or next_id
			end
			first = lf + 1
		end
		if next_id == 2 then
			send(INITIALIZED, nil)
			send(READ_ACCOUNT, 2)
		elseif next_id == 3 then
			send(READ_LIMITS, 3)
		end
	end

	child = deps.spawn({ spec.codex_bin or "codex", "app-server", "--listen", "stdio://" }, {
		env = { CODEX_HOME = directory },
		cwd = deps.home,
		stdout = stdout,
		exit = function(status)
			if can_continue() then
				if status == 126 or status == 127 then
					finish(result.make("no-credentials", "codex-app-server-missing"))
				else
					app_server_error()
				end
			end
		end,
	})
	if child == nil then
		finish(result.make("no-credentials", "codex-app-server-missing"))
	else
		timer = deps.after(timeout_ms, function()
			finish(result.make("timeout"))
		end)
		send(INITIALIZE, 1)
	end
end

return codex
