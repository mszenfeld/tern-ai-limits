--!strict
-- Bounded JSON GET requests through /usr/bin/curl. The URL and headers go on
-- stdin as a curl config, so credentials never appear in argv. There is no
-- `location` option: curl never follows redirects. HTTPS only, except to a
-- port of 127.0.0.1, which no proxy may see. 1 MiB cap.

local types = require("./types")
local version = require("./version")

type Deps = types.Deps
type HttpFailure = types.HttpFailure

export type Header = { name: string, value: string }

local http = {}

http.ARGV = { "/usr/bin/curl", "-q", "--config", "-" }
http.USER_AGENT = "tern-ai-limits/" .. version
http.MAX_RESPONSE_BYTES = 1024 * 1024
-- Extra time for curl to start and report its own max-time before the
-- process timeout kills it.
http.PROCESS_GRACE_MS = 2000

local function has_control(s: string): boolean
	for i = 1, #s do
		local byte = string.byte(s, i)
		if byte < 0x20 or byte == 0x7F then
			return true
		end
	end
	return false
end

local function quote(s: string): string
	local escaped = string.gsub(s, '[\\"]', function(c: string): string
		return "\\" .. c
	end)
	return '"' .. escaped .. '"'
end

-- The curl config for one GET, or nil plus "invalid-header" for a control
-- byte in the URL or headers, or an empty header name or one with ":" or " ".
function http.curl_config(url: string, headers: { Header }, timeout_ms: number): (string?, string?)
	if has_control(url) then
		return nil, "invalid-header"
	end
	local loopback = string.match(url, "^http://127%.0%.0%.1:%d+/") ~= nil
	local lines = {
		"url = " .. quote(url),
		if loopback then 'proto = "=http"\nnoproxy = "*"' else 'proto = "=https"',
		"silent",
		"show-error",
		"max-time = " .. quote(string.format("%.3f", math.max(0, timeout_ms) / 1000)),
		"max-filesize = " .. quote(tostring(http.MAX_RESPONSE_BYTES)),
		"user-agent = " .. quote(http.USER_AGENT),
	}
	for _, header in headers do
		local name, value = header.name, header.value
		if name == "" or has_control(name) or string.find(name, "[: ]") ~= nil or has_control(value) then
			return nil, "invalid-header"
		end
		if string.lower(name) ~= "user-agent" then
			table.insert(lines, "header = " .. quote(name .. ": " .. value))
		end
	end
	-- Verbatim: `\n` here is curl's own newline escape.
	table.insert(lines, 'write-out = "\\n%{http_code}"')
	return table.concat(lines, "\n") .. "\n", nil
end

-- Calls done(value) with the decoded JSON body (nil for JSON null), or
-- done(nil, failure) with a failure that never carries the body.
function http.get_json(
	deps: Deps,
	url: string,
	headers: { Header },
	timeout_ms: number,
	done: (value: any, failure: HttpFailure?) -> ()
)
	local config = http.curl_config(url, headers, timeout_ms)
	if config == nil then
		done(nil, { state = "error", reason = "invalid-header" })
		return
	end
	deps.run(http.ARGV, { timeout_ms = math.ceil(timeout_ms) + http.PROCESS_GRACE_MS, stdin = config }, function(r)
		if r.timed_out or r.status == 28 then
			done(nil, { state = "timeout" })
			return
		end
		if r.status == 63 then
			done(nil, { state = "error", reason = "bad-response" })
			return
		end
		if r.status ~= 0 then
			done(nil, { state = "error", reason = "network" })
			return
		end
		local body, code = string.match(r.stdout, "^(.*)\n(%d+)$")
		local status = if code ~= nil then tonumber(code) else nil
		if body == nil or status == nil or status == 0 then
			done(nil, { state = "error", reason = "network" })
			return
		end
		if status == 429 then
			done(nil, { state = "error", status = 429, reason = "rate-limited" })
			return
		end
		if status < 200 or status > 299 then
			done(nil, { state = "error", status = status, reason = "http" })
			return
		end
		local ok, value = deps.decode_json(body)
		if not ok then
			done(nil, { state = "error", reason = "bad-response" })
			return
		end
		done(value, nil)
	end)
end

return http
