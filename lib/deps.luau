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
type ChildHandle = types.ChildHandle

local M = {}
local children: { [Child]: boolean } = {}
local QUIT_GRACE_MS = 3000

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

local function stop(child: Child)
	if children[child] then
		children[child] = nil
		pcall(function()
			child:kill("kill")
		end)
	end
end

-- Use the daemon PATH when it finds the CLI, but retain the child's login
-- PATH: a GUI-launched daemon may not know where the user's shell installs it.
-- The shell sees a fixed program; arguments are never interpolated into it.
local LAUNCH = [=[
if [ -n "$TERN_AI_LIMITS_DAEMON_PATH" ]; then
	PATH="$TERN_AI_LIMITS_DAEMON_PATH${PATH:+:$PATH}"
	export PATH
fi
exec "$@"
]=]

local function launch(argv: { string }, env: { [string]: string }?): ({ string }, { [string]: string }?)
	if tern.runtime.os == "windows" or string.sub(argv[1], 1, 1) == "/" then
		return argv, env
	end
	local child_env: { [string]: string } = if env ~= nil then table.clone(env) else {}
	child_env.TERN_AI_LIMITS_DAEMON_PATH = tern.getenv("PATH") or ""
	return { "/bin/sh", "-c", LAUNCH, "ai-limits", table.unpack(argv) }, child_env
end

local function run(argv: { string }, opts: RunOptions, done: (RunResult) -> ())
	local command, env = launch(argv, opts.env)
	local started = pcall(function()
		tern.process.run(command, { timeout_ms = opts.timeout_ms, stdin = opts.stdin, env = env }, function(result: ProcessResult)
			done({ status = result.status, stdout = result.stdout, timed_out = result.timed_out })
		end)
	end)
	if not started then
		done({ status = -2, stdout = "", timed_out = false })
	end
end

local function spawn(argv: { string }, opts: types.SpawnOptions): ChildHandle?
	local child: Child? = nil
	local command, env = launch(argv, opts.env)
	local spawn_options: SpawnOptions = {
		cwd = opts.cwd,
		env = env,
		split = "chunks",
		stdout = opts.stdout,
		stderr = function() end,
		exit = function(exited)
			if child ~= nil and children[child] then
				children[child] = nil
				opts.exit(exited.status)
			end
		end,
	}
	local ok, started = pcall(tern.process.spawn, command, spawn_options)
	if not ok then
		return nil
	end
	child = started
	children[started] = true
	return {
		write = function(_, data)
			started:write(data)
		end,
		stop = function(_)
			stop(started)
		end,
		quit = function(_)
			if children[started] then
				pcall(function()
					started:kill("terminate")
				end)
				tern.timer(QUIT_GRACE_MS, function()
					stop(started)
				end)
			end
		end,
	}
end

function M.stop_children()
	for child in children do
		stop(child)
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
		plugin_dir = tern.plugin.dir,
		plugin_data = tern.plugin.data,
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
		sha256_hex = function(s: string): string
			return tern.sha256(s)
		end,
		run = run,
		spawn = spawn,
		after = after,
		warn = function(message: string)
			tern.log.warn(message)
		end,
	}
end

return M
