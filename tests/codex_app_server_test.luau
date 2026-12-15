--!strict

local t = require("./support/t")
local fake = require("./support/fake")
local codex = require("../lib/sources/codex")
local types = require("../lib/types")

type SourceResult = types.SourceResult
type SpawnOptions = types.SpawnOptions
type ChildHandle = types.ChildHandle

local SPEC: types.AccountSpec = { kind = "account", id = "codex", vendor = "codex", label = "Main" }
local TIMEOUT = 4000
local CHATGPT = {
	account = { type = "chatgpt", planType = "plus", email = "reader@example.invalid", workspaceName = "Example Workspace" },
	requiresOpenaiAuth = true,
	userId = "example-user",
}

-- A local child fake that can reply on write or later. Stopping it can trigger
-- an exit callback too; neither that callback nor late output may finish twice.
local function server(on_write: ((any, SpawnOptions) -> ())?, options: any?)
	local deps = fake.deps(options)
	local results: { SourceResult } = {}
	local writes: { any } = {}
	local launches: { { argv: { string }, opts: SpawnOptions } } = {}
	local stopped = 0
	deps.spawn = function(argv: { string }, opts: SpawnOptions): ChildHandle?
		table.insert(launches, { argv = argv, opts = opts })
		if options ~= nil and options.missing then
			return nil
		end
		return {
			write = function(_, frame)
				t.eq(string.find(frame, "\n", 1, true), #frame, "one LF-terminated frame")
				local ok, message = deps.decode_json(frame)
				t.truthy(ok)
				table.insert(writes, message)
				if on_write ~= nil then
					on_write(message, opts)
				end
			end,
			stop = function(_)
				stopped += 1
				opts.exit(-1)
			end,
		}
	end
	return {
		deps = deps,
		results = results,
		writes = writes,
		launches = launches,
		stopped = function() return stopped end,
		start = function(spec: types.AccountSpec?, alive: (() -> boolean)?)
			codex.fetch(deps, spec or SPEC, TIMEOUT, function(outcome)
				table.insert(results, outcome)
			end, alive)
		end,
		reply = function(message: any): string
			return deps.encode_json(message, false) .. "\n"
		end,
	}
end

local function finish_ok(session: any, outcome: any, stops: number?)
	t.eq(session.results, { outcome })
	t.eq(session.stopped(), stops or 1)
	t.eq(fake.pending_timers(session.deps), 0)
	t.eq(session.deps.calls.warn, {})
	t.eq(session.deps.calls.read, {})
	t.eq(session.deps.calls.run, {})
end

local function failure(state: string, reason: string?): SourceResult
	return { state = state, reason = reason, data = {} }
end

local function methods(session: any): { string }
	local names: { string } = {}
	for _, message in session.writes do
		table.insert(names, message.method)
	end
	return names
end

local function snapshots(body: string)
	local session = server(nil)
	session.start()
	local opts = session.launches[1].opts
	opts.stdout(session.reply({ id = session.writes[1].id, result = { userAgent = "codex-test" } }))
	opts.stdout(session.reply({ id = session.writes[3].id, result = CHATGPT }))
	opts.stdout('{"id":' .. session.writes[4].id .. ',"result":' .. body .. '}\n')
	return session
end

t.test("codex: directory precedence and invalid settings do not fall back", function()
	local deps = fake.deps({ home = "/users/example", env = { CODEX_HOME = "~/custom/../env" } })
	t.eq(codex.directory(deps, "/chosen/./codex"), "/chosen/codex")
	t.eq(codex.directory(deps, ""), "/users/example/env")
	t.eq(codex.directory(deps, "relative"), nil)
	deps.env.CODEX_HOME = "relative"
	t.eq(codex.directory(deps, nil), nil)
	deps.env.CODEX_HOME = ""
	t.eq(codex.directory(deps, nil), "/users/example/.codex")
	local session = server(nil, { env = { CODEX_HOME = "relative" } })
	session.start()
	finish_ok(session, failure("error", "codex-home-invalid"), 0)
	t.eq(session.launches, {})
end)

t.test("codex: an explicit executable bypasses PATH without putting the profile in arguments", function()
	local session = server(nil)
	local spec = table.clone(SPEC)
	spec.codex_bin = "/tools/standalone codex"
	spec.codex_home = "/profiles/selected"
	session.start(spec)
	local launch = session.launches[1]
	t.eq(launch.argv, { "/tools/standalone codex", "app-server", "--listen", "stdio://" })
	t.eq(launch.opts.env, { CODEX_HOME = "/profiles/selected" })
	launch.opts.exit(0)
	finish_ok(session, failure("error", "codex-app-server-error"))
end)

t.test("codex: read-only handshake handles split frames, notifications and wrong IDs", function()
	local session = server(nil, { env = { CODEX_HOME = "~/other" } })
	session.start()
	local launch = session.launches[1]
	t.eq(launch.argv, { "codex", "app-server", "--listen", "stdio://" })
	t.eq(launch.opts.env, { CODEX_HOME = "/home/test/other" })
	t.eq(launch.opts.cwd, "/home/test")
	t.eq(session.deps.timers[1].ms, TIMEOUT)
	local initialize = session.writes[1]
	t.eq(initialize.method, "initialize")
	t.eq(type(initialize.params.clientInfo.name), "string")
	t.eq(initialize.params.clientInfo.version, require("../lib/version"))
	local reply = session.reply({ id = initialize.id, result = { userAgent = "codex-test" } })
	launch.opts.stdout(session.reply({ method = "future/notice", params = { text = "ignored" } })
		.. session.reply({ id = "wrong", error = { code = -32601 } }) .. string.sub(reply, 1, 10))
	t.eq(methods(session), { "initialize" }, "partial reply did not complete the handshake")
	launch.opts.stdout(string.sub(reply, 11) .. session.reply({ id = initialize.id, result = false }))
	t.eq(methods(session), { "initialize", "initialized", "account/read" })
	t.eq(session.writes[2].id, nil)
	t.eq(session.writes[3].params, { refreshToken = false })
	launch.opts.stdout(session.reply({ id = session.writes[3].id, result = CHATGPT }))
	t.eq(methods(session), { "initialize", "initialized", "account/read", "account/rateLimits/read" })
	launch.opts.stdout(session.reply({ method = "account/rateLimits/updated", params = { rateLimits = {} } })
		.. session.reply({ id = session.writes[3].id, result = {} })
		.. session.reply({ id = session.writes[4].id, result = {
			rateLimits = {
				limitId = "codex",
				primary = { usedPercent = 22, windowDurationMins = 10080, resetsAt = 0 },
				secondary = { usedPercent = 101, windowDurationMins = 300 },
				planType = "pro",
				credits = { hasCredits = true, balance = "12.345", unlimited = false },
			},
			rateLimitsByLimitId = {
				codex_z = { limitName = "Z model", primary = { usedPercent = 4, windowDurationMins = 120 } },
				codex = { limitId = "codex", primary = { usedPercent = 22, windowDurationMins = 10080 } },
				codex_a = { limitName = "/private/profile", secondary = { usedPercent = 13 } },
				["/private/path"] = { limitName = "reader@example.invalid", primary = { usedPercent = 0 } },
			},
			rateLimitResetCredits = { availableCount = 2, credits = { { id = "opaque-example-credit" } } },
			accountId = "example-account",
		} }))
	finish_ok(session, { state = "ok", data = {
		plan = "Pro 200",
		windows = {
			{ kind = "week", used_pct = 22, reset_at = "1970-01-01T00:00:00Z" },
			{ kind = "session", used_pct = 100 },
			{ kind = "week", model = "codex_a", used_pct = 13 },
			{ kind = "window", model = "Z model", seconds = 7200, used_pct = 4 },
		},
		banked_resets = 2,
		codex_credits = { balance = 12.35, unlimited = false },
	} })
end)

t.test("codex: reentrant replies finish and clean up exactly once", function()
	local session = server(function(message, opts)
		local id = message.id
		if message.method == "initialize" then
			opts.stdout('{"id":' .. id .. ',"result":{"userAgent":"codex-test"}}\n')
		elseif message.method == "account/read" then
			opts.stdout('{"id":' .. id .. ',"result":{"account":{"type":"chatgpt","planType":"plus"},"requiresOpenaiAuth":true}}\n')
		elseif message.method == "account/rateLimits/read" then
			opts.stdout('{"id":' .. id .. ',"result":{"rateLimits":{"primary":null,"secondary":null}}}\n')
			opts.exit(-1)
		end
	end)
	session.start()
	finish_ok(session, { state = "ok", data = { plan = "Plus", windows = {} } })
	t.eq(methods(session), { "initialize", "initialized", "account/read", "account/rateLimits/read" })
end)

t.test("codex: distinguish the Pro variants returned by the App Server", function()
	for _, case in {
		{ "prolite", "Pro 100" },
		{ "promax", "Pro 500" },
	} do
		finish_ok(snapshots('{"rateLimits":{"planType":"' .. case[1] .. '"}}'), {
			state = "ok", data = { plan = case[2], windows = {} },
		})
	end
end)

t.test("codex: optional snapshot fields do not substitute for the required bucket", function()
	local empty = snapshots('{"rateLimits":{"primary":null,"secondary":null,"planType":"unknown","credits":{"hasCredits":true,"unlimited":true}},"rateLimitResetCredits":{"availableCount":0}}')
	finish_ok(empty, { state = "ok", data = {
		plan = "Plus", windows = {}, banked_resets = 0, codex_credits = { unlimited = true },
	} })
	for _, body in {
		'{}',
		'{"rateLimitsByLimitId":{"codex":{}}}',
		'{"rateLimits":null}',
		'{"rateLimits":[1]}',
		'{"rateLimits":{"primary":{"usedPercent":"22"},"planType":"pro"}}',
		'{"rateLimits":{"primary":false},"rateLimitResetCredits":{"availableCount":0}}',
		'{"rateLimits":{"secondary":{"usedPercent":10,"windowDurationMins":"300"}}}',
		'{"rateLimits":{"secondary":{"usedPercent":10,"resetsAt":253402300800}}}',
		'{"rateLimits":{},"rateLimitResetCredits":{"availableCount":-1}}',
		'{"rateLimits":{"primary":{"usedPercent":10}},"rateLimitsByLimitId":[{}]}',
	} do
		finish_ok(snapshots(body), failure("error", "bad-response"))
	end
end)

t.test("codex: only a ChatGPT account can request rate limits", function()
	for _, case in {
		{ '{"account":null,"requiresOpenaiAuth":true}', failure("not-logged-in") },
		{ '{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}', failure("no-credentials", "api-key-login") },
		{ '{"account":{"type":"amazonBedrock"},"requiresOpenaiAuth":false}', failure("no-credentials", "unsupported-login") },
		{ '{"account":{"type":"gcp"},"requiresOpenaiAuth":false}', failure("no-credentials", "unsupported-login") },
		{ '{"account":{"type":"futureType"},"requiresOpenaiAuth":false}', failure("no-credentials", "unsupported-login") },
		{ '{"account":{"email":"reader@example.invalid"},"requiresOpenaiAuth":true}', failure("error", "bad-response") },
		{ '{}', failure("error", "bad-response") },
	} do
		local session = server(nil)
		session.start()
		local opts = session.launches[1].opts
		opts.stdout(session.reply({ id = session.writes[1].id, result = { userAgent = "codex-test" } }))
		opts.stdout('{"id":' .. session.writes[3].id .. ',"result":' .. case[1] .. '}\n')
		finish_ok(session, case[2])
		t.eq(methods(session), { "initialize", "initialized", "account/read" })
	end
end)

t.test("codex: missing CLI, deadline, cancellation and early exit clean up", function()
	local missing = server(nil, { missing = true })
	missing.start()
	finish_ok(missing, failure("no-credentials", "codex-app-server-missing"), 0)
	t.eq(methods(missing), {})

	local timed_out = server(nil)
	timed_out.start()
	local opts = timed_out.launches[1].opts
	opts.stdout('{"id":')
	t.eq(fake.fire_timers(timed_out.deps), 1)
	opts.stdout(timed_out.reply({ id = timed_out.writes[1].id, result = {} }))
	opts.exit(-1)
	finish_ok(timed_out, failure("timeout"))
	t.eq(methods(timed_out), { "initialize" })

	local alive = true
	local cancelled = server(nil)
	cancelled.start(nil, function() return alive end)
	alive = false
	cancelled.launches[1].opts.stdout(cancelled.reply({ id = cancelled.writes[1].id, result = {} }))
	finish_ok(cancelled, failure("timeout"))
	t.eq(methods(cancelled), { "initialize" })

	local exited = server(nil)
	exited.start()
	exited.launches[1].opts.exit(1)
	finish_ok(exited, failure("error", "codex-app-server-error"))

	for _, status in { 126, 127 } do
		local unavailable = server(nil)
		unavailable.start()
		unavailable.launches[1].opts.exit(status)
		finish_ok(unavailable, failure("no-credentials", "codex-app-server-missing"))
	end
end)

t.test("codex: RPC errors, server requests and excessive frames fail closed", function()
	for _, code in { -32601, -32800 } do
		local session = server(nil)
		session.start()
		session.launches[1].opts.stdout(session.reply({ id = session.writes[1].id, error = { code = code, message = "private@example.invalid" } }))
		finish_ok(session, failure("error", if code == -32601 then "codex-app-server-unsupported" else "codex-app-server-error"))
		t.eq(methods(session), { "initialize" })
	end

	local requested = server(nil)
	requested.start()
	requested.launches[1].opts.stdout(requested.reply({ id = requested.writes[1].id, result = {} })
		.. requested.reply({ method = "account/chatgptAuthTokens/refresh", id = "server-1" }))
	finish_ok(requested, failure("error", "codex-app-server-error"))
	t.eq(methods(requested), { "initialize" }, "no writes after a server request in the same chunk")

	local overflow = server(nil)
	overflow.start()
	local opts = overflow.launches[1].opts
	opts.stdout('{"incomplete":"')
	opts.stdout(string.rep("x", 256 * 1024))
	finish_ok(overflow, failure("error", "bad-response"))
end)
