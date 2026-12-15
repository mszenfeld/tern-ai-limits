-- Fake Deps for tests: a settable clock, an in-memory machine, scripted
-- processes and an HTTP router behind the curl argv. No network, no real
-- Keychain, no real processes.

local serde = require("@lune/serde")
local cache = require("../../lib/cache")
local config = require("../../lib/config")
local json = require("./json")

local fake = {}

-- A route or process answer whose callback is held until fake.release().
fake.HANG = table.freeze({ hang = true })
fake.CURL_ARGV = { "/usr/bin/curl", "-q", "--config", "-" }
fake.DATA_DIR = "/data"

function fake.key(argv: { string }): string
	return table.concat(argv, "\0")
end

function fake.secret_argv(name: string): { string }
	return { "/usr/bin/security", "find-generic-password", "-s", "tern-ai-limits", "-a", name, "-w" }
end

local function set_of(values: any): { [string]: boolean }
	local out: { [string]: boolean } = {}
	if type(values) == "table" then
		for key, value in values do
			if type(key) == "number" then
				out[value] = true
			else
				out[key] = value == true
			end
		end
	end
	return out
end

local function unquote(quoted: string): string
	local inner = string.sub(quoted, 2, -2)
	local out = {}
	local i = 1
	while i <= #inner do
		local c = string.sub(inner, i, i)
		if c == "\\" and i < #inner then
			local nextc = string.sub(inner, i + 1, i + 1)
			local mapped = ({ n = "\n", t = "\t", r = "\r", v = "\v" })[nextc]
			table.insert(out, mapped or nextc)
			i += 2
		else
			table.insert(out, c)
			i += 1
		end
	end
	return table.concat(out)
end

-- The URL and headers (name → value) of a curl config.
local function parse_config(text: string): (string?, { [string]: string })
	local url = nil
	local headers = {}
	for line in string.gmatch(text, "[^\n]+") do
		local name, quoted = string.match(line, '^([%w%-]+) = (".*")$')
		if name ~= nil and quoted ~= nil then
			local value = unquote(quoted)
			if name == "url" then
				url = value
			elseif name == "header" then
				local header_name, header_value = string.match(value, "^([^:]+): (.*)$")
				if header_name ~= nil then
					headers[header_name] = header_value
				end
			end
		end
	end
	return url, headers
end

local function auth_of(headers: { [string]: string }): string?
	local api_key = nil
	for name, value in headers do
		local lower = string.lower(name)
		if lower == "authorization" then
			return value
		elseif lower == "x-api-key" then
			api_key = value
		end
	end
	return api_key
end

-- A curl RunResult for a route answer.
function fake.curl_result(answer: any): any
	if answer.timed_out then
		return { status = -1, stdout = "", timed_out = true }
	end
	if answer.curl_exit ~= nil then
		return { status = answer.curl_exit, stdout = "", timed_out = false }
	end
	return { status = 0, stdout = (answer.body or "") .. "\n" .. tostring(answer.status or 200), timed_out = false }
end

function fake.json_body(value: any, status: number?): any
	return { status = status or 200, body = serde.encode("json", value) }
end

-- Fake deps. opts: now, mono, home, platform, env, dirs, files, unreadable,
-- run (argv key → answer), http (list of { url, auth, answer }),
-- claude_auth (CLAUDE_CONFIG_DIR → auth status response),
-- codex (CODEX_HOME → rate limits response or HANG; no entry means logged out),
-- write_error.
function fake.deps(opts: any?): any
	local o = opts or {}
	local deps: any = {}
	deps.clock = { now = o.now or 0, mono = o.mono or 1000 }
	deps.files = o.files or {}
	deps.dirs = set_of(o.dirs)
	deps.unreadable = set_of(o.unreadable)
	deps.env = o.env or {}
	deps.answers = o.run or {}
	deps.routes = o.http or {}
	deps.claude_auth = o.claude_auth or {}
	deps.codex = o.codex or {}
	deps.write_error = o.write_error
	deps.calls = { run = {}, spawn = {}, http = {}, warn = {}, unexpected = {}, read = {} }
	deps.timers = {}
	deps.hung = {}

	deps.now = function()
		return deps.clock.now
	end
	deps.monotonic_ms = function()
		return deps.clock.mono
	end
	deps.localtime = function(t: number)
		return os.date("!*t", t)
	end
	deps.platform = o.platform or "linux"
	deps.home = o.home or "/home/test"
	deps.plugin_dir = "/plugin"
	deps.plugin_data = fake.DATA_DIR
	deps.getenv = function(name: string): string?
		return deps.env[name]
	end
	deps.exists = function(path: string): boolean
		return deps.files[path] ~= nil or deps.dirs[path] == true
	end
	deps.is_dir = function(path: string): boolean
		return deps.dirs[path] == true
	end
	deps.read_file = function(path: string, max_bytes: number): (string?, string?)
		table.insert(deps.calls.read, path)
		if deps.unreadable[path] then
			return nil, "unreadable"
		end
		local text = deps.files[path]
		if text == nil then
			return nil, "missing"
		end
		if #text > max_bytes then
			return nil, "unreadable"
		end
		return text, nil
	end
	deps.write_file = function(path: string, text: string): string?
		if deps.write_error ~= nil then
			return deps.write_error
		end
		deps.files[path] = text
		return nil
	end
	deps.decode_json = function(text: string): (boolean, any)
		return pcall(serde.decode, "json", text)
	end
	deps.encode_json = function(value: any, pretty: boolean): string
		return json.encode(value, pretty)
	end
	deps.sha256_hex = function(s: string): string
		return serde.hash("sha256", s)
	end
	deps.warn = function(message: string)
		table.insert(deps.calls.warn, message)
	end
	deps.after = function(ms: number, fn: () -> ())
		local timer = { ms = ms, fn = fn, cancelled = false, fired = false }
		table.insert(deps.timers, timer)
		return {
			cancel = function(_self: any)
				timer.cancelled = true
			end,
		}
	end
	deps.spawn = function(argv: { string }, opts: any)
		local path = opts.env.CODEX_HOME
		local call = { argv = table.clone(argv), home = path, stopped = false }
		table.insert(deps.calls.spawn, call)
		if table.concat(argv, " ") ~= "codex app-server --listen stdio://" then
			table.insert(deps.calls.unexpected, "spawn " .. table.concat(argv, " "))
			error("unexpected spawn")
		end
		local limits = deps.codex[path]
		return {
			stop = function()
				call.stopped = true
			end,
			write = function(_, line)
				assert(not call.stopped, "write after stop")
				local request = serde.decode("json", line)
				local function reply(outcome)
					opts.stdout(deps.encode_json({ id = request.id, result = outcome }, false) .. "\n")
				end
				if request.method == "initialize" then
					reply({ userAgent = "codex/fake" })
				elseif request.method == "account/read" then
					reply({
						account = if limits ~= nil then { type = "chatgpt", planType = "pro" } else nil,
						requiresOpenaiAuth = true,
					})
				elseif request.method == "account/rateLimits/read" then
					if limits == fake.HANG then
						table.insert(deps.hung, { kind = "rpc", done = reply })
					else
						reply(limits)
					end
				elseif request.method ~= "initialized" then
					table.insert(deps.calls.unexpected, "rpc " .. tostring(request.method))
					error("unexpected RPC method")
				end
			end,
		}
	end
	deps.run = function(argv: { string }, run_opts: any, done: (any) -> ())
		local call = { argv = table.clone(argv), stdin = run_opts.stdin, timeout_ms = run_opts.timeout_ms, env = run_opts.env }
		table.insert(deps.calls.run, call)
		local key = fake.key(argv)
		if key == fake.key(fake.CURL_ARGV) then
			local url, headers = parse_config(run_opts.stdin or "")
			table.insert(
				deps.calls.http,
				{ url = url, headers = headers, config = run_opts.stdin, timeout_ms = run_opts.timeout_ms }
			)
			local auth = auth_of(headers)
			local best = nil
			for _, route in deps.routes do
				if url ~= nil and string.sub(url, 1, #route.url) == route.url and route.auth == auth then
					if best == nil or #route.url > #best.url then
						best = route
					end
				end
			end
			if best == nil then
				table.insert(deps.calls.unexpected, "http " .. tostring(url))
				error("unexpected HTTP request: " .. tostring(url), 0)
			end
			local answer = best.answer
			if type(answer) == "function" then
				answer = answer(url, headers)
			end
			if answer == fake.HANG then
				table.insert(deps.hung, { kind = "http", argv = call.argv, done = done })
				return
			end
			done(fake.curl_result(answer))
			return
		end
		local answer = deps.answers[key]
		if key == "claude\0auth\0status" or key == "env\0-u\0CLAUDE_CONFIG_DIR\0claude\0auth\0status" then
			local directory = if run_opts.env ~= nil then run_opts.env.CLAUDE_CONFIG_DIR else deps.home .. "/.claude"
			answer = deps.claude_auth[directory] or (if o.claude_auth == nil
				then { status = 0, stdout = '{"loggedIn":true,"authMethod":"claude.ai"}' }
				else { status = 1, stdout = '{"loggedIn":false,"authMethod":"none"}' })
		end
		if answer == nil then
			table.insert(deps.calls.unexpected, "run " .. table.concat(argv, " "))
			error("unexpected argv: " .. table.concat(argv, " "), 0)
		end
		if type(answer) == "function" then
			answer = answer(run_opts.stdin)
		end
		if answer == fake.HANG then
			table.insert(deps.hung, { kind = "run", argv = call.argv, done = done })
			return
		end
		done({ status = answer.status or 0, stdout = answer.stdout or "", timed_out = answer.timed_out == true })
	end
	return deps
end

function fake.on_run(deps: any, argv: { string }, answer: any)
	deps.answers[fake.key(argv)] = answer
end

-- Adds or replaces the route for (url prefix, auth value).
function fake.route(deps: any, url: string, auth: string?, answer: any)
	for _, route in deps.routes do
		if route.url == url and route.auth == auth then
			route.answer = answer
			return
		end
	end
	table.insert(deps.routes, { url = url, auth = auth, answer = answer })
end

function fake.set_now(deps: any, t: number)
	deps.clock.now = t
end

function fake.advance(deps: any, ms: number)
	deps.clock.mono += ms
end

-- Runs every armed, uncancelled timer (including ones armed meanwhile).
function fake.fire_timers(deps: any): number
	local fired = 0
	for _ = 1, 100 do
		local ran = false
		for _, timer in deps.timers do
			if not timer.cancelled and not timer.fired then
				timer.fired = true
				fired += 1
				ran = true
				timer.fn()
			end
		end
		if not ran then
			break
		end
	end
	return fired
end

function fake.pending_timers(deps: any): number
	local count = 0
	for _, timer in deps.timers do
		if not timer.cancelled and not timer.fired then
			count += 1
		end
	end
	return count
end

-- Delivers a held HTTP reply, local RPC result, or RunResult.
function fake.release(deps: any, index: number, answer: any)
	local held = deps.hung[index]
	assert(held ~= nil, "no held callback " .. index)
	if held.kind == "http" then
		held.done(fake.curl_result(answer))
	elseif held.kind == "rpc" then
		held.done(answer)
	else
		held.done({ status = answer.status or 0, stdout = answer.stdout or "", timed_out = answer.timed_out == true })
	end
end

function fake.count_runs(deps: any, program: string): number
	local count = 0
	for _, call in deps.calls.run do
		if call.argv[1] == program then
			count += 1
		end
	end
	return count
end

-- Fails when any process or request had no scripted answer.
function fake.check(deps: any)
	if #deps.calls.unexpected > 0 then
		error("unexpected calls: " .. table.concat(deps.calls.unexpected, "; "), 2)
	end
end

-- An in-memory store that keeps the cache as JSON text, like kv.json.
-- Settings come from <DATA_DIR>/config.json in the fake files.
function fake.store(deps: any): any
	local store: any = { text = nil, saves = 0, loads = 0 }
	store.load_settings = function()
		return config.load(deps, fake.DATA_DIR)
	end
	store.load_cache = function()
		store.loads += 1
		if store.text == nil then
			return cache.empty(), nil
		end
		return cache.safe(serde.decode("json", store.text)), nil
	end
	store.save_cache = function(c: any): string?
		store.saves += 1
		store.text = json.encode(cache.safe(c), false)
		return nil
	end
	-- The stored cache, decoded.
	store.saved = function(): any
		if store.text == nil then
			return nil
		end
		return serde.decode("json", store.text)
	end
	return store
end

-- Writes settings as <DATA_DIR>/config.json.
function fake.write_config(deps: any, raw: any)
	deps.files[config.path(fake.DATA_DIR)] = json.encode(raw, true)
end

return fake
