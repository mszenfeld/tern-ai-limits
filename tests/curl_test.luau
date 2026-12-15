-- R1: the real /usr/bin/curl against a Lune server on 127.0.0.1. The only
-- real process in the suite; no vendor host is contacted. The config's
-- `proto = "=https"` line is swapped for "=http" to reach the local server.

local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local t = require("./support/t")
local http = require("../lib/http")
local version = require("../lib/version")

local function start_server(handler: (any) -> any): any
	local base = 41000 + (os.time() % 9000)
	for offset = 0, 40 do
		local ok, handle = pcall(net.serve, base + offset, { address = "http://127.0.0.1", handleRequest = handler })
		if ok then
			return handle
		end
	end
	error("no free loopback port")
end

local function plain_http(config: string): string
	local swapped, count = string.gsub(config, 'proto = "=https"\n', 'proto = "=http"\n')
	assert(count == 1, "proto line not found")
	return swapped
end

local function curl(config: string): any
	return process.exec("/usr/bin/curl", { "-q", "--config", "-" }, { stdio = { stdin = plain_http(config) } })
end

-- Deps whose run() executes the real curl (proto swapped) synchronously.
local function real_deps(): any
	return {
		run = function(argv: { string }, opts: any, done: (any) -> ())
			assert(argv[1] == "/usr/bin/curl", "only curl may run")
			local r = curl(opts.stdin)
			done({ status = r.code, stdout = r.stdout, timed_out = false })
		end,
		decode_json = function(text: string)
			return pcall(serde.decode, "json", text)
		end,
	}
end

t.test("curl: a 302 is not followed and quoted header values arrive intact", function()
	local seen = {}
	local server = start_server(function(request)
		table.insert(seen, request)
		if request.path == "/redirect" then
			return { status = 302, headers = { Location = "/landed" }, body = "" }
		end
		return { status = 200, body = "{}" }
	end)
	local ok, err = pcall(function()
		local url = "http://127.0.0.1:" .. server.port .. "/redirect"
		local config = http.curl_config(url, { { name = "x-api-key", value = 'synthetic-"key\\' } }, 5000) :: string
		local r = curl(config)
		t.eq(r.code, 0, "curl exit")
		t.truthy(string.sub(r.stdout, -4) == "\n302", r.stdout)
		t.eq(#seen, 1, "requests seen by the server")
		t.eq(seen[1].path, "/redirect")
		t.eq(seen[1].headers["x-api-key"], 'synthetic-"key\\')
		t.eq(seen[1].headers["user-agent"], "tern-ai-limits/" .. version)
	end)
	server:stop()
	if not ok then
		error(err, 0)
	end
end)

t.test("curl: http.get_json classifies real curl results", function()
	local big = string.rep("x", 1200 * 1024)
	local server = start_server(function(request)
		if request.path == "/ok" then
			return { status = 200, body = '{"ok": true, "n": [1, 2]}' }
		elseif request.path == "/limited" then
			return { status = 429, body = "slow down" }
		elseif request.path == "/big" then
			return { status = 200, body = big }
		elseif request.path == "/moved" then
			return { status = 301, headers = { Location = "/ok" }, body = "" }
		end
		return { status = 200, body = "not json" }
	end)
	local ok, err = pcall(function()
		local base = "http://127.0.0.1:" .. server.port
		local function get(path: string): (any, any)
			local value, failure = nil, nil
			http.get_json(real_deps(), base .. path, { { name = "Accept", value = "application/json" } }, 5000, function(v, f)
				value, failure = v, f
			end)
			return value, failure
		end
		t.eq({ get("/ok") }, { { ok = true, n = { 1, 2 } } })
		t.eq({ get("/limited") }, { nil, { state = "error", status = 429, reason = "rate-limited" } })
		t.eq({ get("/moved") }, { nil, { state = "error", status = 301, reason = "http" } })
		t.eq({ get("/text") }, { nil, { state = "error", reason = "bad-response" } })
		t.eq({ get("/big") }, { nil, { state = "error", reason = "bad-response" } })
	end)
	server:stop()
	if not ok then
		error(err, 0)
	end
	-- Nothing listens on the port any more: connection refused is a network error.
	local value, failure = nil, nil
	http.get_json(real_deps(), "http://127.0.0.1:" .. server.port .. "/ok", {}, 2000, function(v, f)
		value, failure = v, f
	end)
	t.eq({ value, failure }, { nil, { state = "error", reason = "network" } })
end)
