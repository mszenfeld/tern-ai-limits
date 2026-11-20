--!strict
-- The only adapter from `tern.*` to the `Deps` effects the pure modules use.
-- Works in both halves; the window half uses it for config.json only.
-- Errors come back as fixed codes, never as exception text, so no path or
-- secret can travel from here into logs or the UI.

local types = require("./types")

type Deps = types.Deps
type RunOptions = types.RunOptions
type RunResult = types.RunResult
type TimerHandle = types.TimerHandle

local M = {}

local function exists(path: string): boolean
	local ok, found = pcall(tern.fs.exists, path)
	return ok and found == true
end

local function is_dir(path: string): boolean
	return exists(path) and (pcall(tern.fs.list, path))
end

-- The text of `path`, or nil plus "missing" or "unreadable". tern.fs.read with
-- max_bytes rejects symlinks, non-regular files and files over `max_bytes`.
local function read_file(path: string, max_bytes: number): (string?, string?)
	local ok, found = pcall(tern.fs.exists, path)
	if not ok then
		return nil, "unreadable"
	elseif not found then
		return nil, "missing"
	end
	local read, text = pcall(tern.fs.read, path, max_bytes)
	if not read or type(text) ~= "string" then
		return nil, "unreadable"
	end
	return text, nil
end

-- Writes `text` to `path`, creating the parent directory when it is missing;
-- nil on success, else the fixed code "unwritable".
local function write_file(path: string, text: string): string?
	local parent = string.match(path, "^(.+)/[^/]*$")
	if parent ~= nil and not exists(parent) then
		pcall(tern.fs.mkdir, parent)
	end
	local ok = pcall(tern.fs.write, path, text)
	return if ok then nil else "unwritable"
end

-- The claims of a JWT's payload segment; {} when the token is malformed.
local function jwt_claims(token: string): { [string]: any }
	local parts = string.split(token, ".")
	if #parts ~= 3 then
		return {}
	end
	local decoded, raw = pcall(tern.base64.decode, parts[2])
	if not decoded or type(raw) ~= "string" then
		return {}
	end
	local parsed, claims = pcall(tern.json.decode, raw)
	if parsed and type(claims) == "table" then
		return claims
	end
	return {}
end

local function run(argv: { string }, opts: RunOptions, done: (RunResult) -> ())
	local started = pcall(function()
		tern.process.run(argv, { timeout_ms = opts.timeout_ms, stdin = opts.stdin }, function(result: ProcessResult)
			done({ status = result.status, stdout = result.stdout, timed_out = result.timed_out })
		end)
	end)
	if not started then
		done({ status = -2, stdout = "", timed_out = false })
	end
end

local function after(ms: number, fn: () -> ()): TimerHandle
	local handle = tern.timer(ms, function()
		fn()
	end)
	return {
		cancel = function(_)
			handle:cancel()
		end,
	}
end

-- The Deps of the running plugin half.
function M.real(): Deps
	return {
		now = function(): number
			return os.time()
		end,
		monotonic_ms = function(): number
			return tern.now()
		end,
		localtime = function(t: number): { [string]: any }
			return os.date("*t", t) :: any
		end,
		platform = tern.runtime.os,
		home = tern.getenv("HOME") or "",
		getenv = function(name: string): string?
			return tern.getenv(name)
		end,
		exists = exists,
		is_dir = is_dir,
		read_file = read_file,
		write_file = write_file,
		decode_json = function(text: string): (boolean, any)
			return pcall(tern.json.decode, text)
		end,
		encode_json = function(value: any, pretty: boolean): string
			return tern.json.encode(value, pretty)
		end,
		json_array = function(t: { any }): { any }
			return tern.json.array(t)
		end,
		jwt_claims = jwt_claims,
		sha256_hex = function(s: string): string
			return tern.sha256(s)
		end,
		run = run,
		after = after,
		warn = function(message: string)
			tern.log.warn(message)
		end,
	}
end

return M
