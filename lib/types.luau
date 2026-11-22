--!strict
-- Shared types. Type-only: no `tern` global, no side effects, safe to
-- require from Lune tests and from both plugin halves.

-- A finished process. `status` is -2 when the program could not be spawned
-- and -1 when it was killed by the timeout or a signal.
export type RunResult = { status: number, stdout: string, timed_out: boolean }

export type RunOptions = { timeout_ms: number, stdin: string? }

export type TimerHandle = { cancel: (any) -> () }

-- Every effect the pure modules need. `lib/deps.luau` implements it with
-- `tern.*`; `tests/support/fake.luau` implements it with fakes.
export type Deps = {
	now: () -> number, -- UTC epoch seconds (os.time())
	monotonic_ms: () -> number, -- tern.now()
	localtime: (t: number) -> { [string]: any }, -- os.date("*t", t)
	platform: string, -- tern.runtime.os: "macos", "linux", "windows", "ios"
	home: string,
	getenv: (name: string) -> string?,
	exists: (path: string) -> boolean,
	is_dir: (path: string) -> boolean,
	-- nil plus "missing" or "unreadable" on failure
	read_file: (path: string, max_bytes: number) -> (string?, string?),
	-- error text, or nil on success
	write_file: (path: string, text: string) -> string?,
	decode_json: (text: string) -> (boolean, any),
	encode_json: (value: any, pretty: boolean) -> string,
	json_array: (t: { any }) -> { any },
	jwt_claims: (token: string) -> { [string]: any },
	sha256_hex: (s: string) -> string,
	run: (argv: { string }, opts: RunOptions, done: (RunResult) -> ()) -> (),
	after: (ms: number, fn: () -> ()) -> TimerHandle,
	-- Diagnostics without secrets or paths (tern.log.warn in the plugin).
	warn: (message: string) -> (),
}

-- Where an API key lives in the macOS Keychain: a generic password by
-- service, and by account when the service holds several.
export type KeyRef = { service: string, account: string? }

-- `keychain` is the item named for `key_name` in config.json's `keys`; nil
-- means service "tern-ai-limits", account `key_name`.
export type Credits = { grant_usd: number, cycle_day: number, key_name: string, keychain: KeyRef? }

export type AccountSpec = {
	kind: "account",
	id: string,
	vendor: string, -- "claude" | "codex"
	label: string,
	config_dir: string?,
	codex_home: string?,
	credits: Credits?,
}

export type InvalidAccount = {
	kind: "invalid",
	id: string,
	vendor: string?,
	label: string,
	field: string?,
	reason: string, -- "invalid-config" | "too-many-accounts"
}

export type Entry = AccountSpec | InvalidAccount

export type Intervals = { windows: number, costs: number, balance: number }

export type Issue = { field: string, reason: string }

export type Settings = {
	entries: { Entry },
	openrouter: boolean?,
	intervals: Intervals,
	issues: { Issue },
	-- Key name → Keychain item, from config.json's `keys`.
	keys: { [string]: KeyRef }?,
	-- true when config.json exists but could not be used (see config.load)
	failed: boolean?,
}

export type SourceResult = {
	state: string,
	reason: string?,
	http_status: number?,
	data: { [string]: any },
}

export type HttpFailure = { state: string, status: number?, reason: string? }

-- Hermes K5: { schema = 1, updated_at = iso?, sources = { [key] = record } }
export type Cache = { schema: number, updated_at: string?, sources: { [string]: { [string]: any } } }

-- Engine persistence port.
export type Store = {
	load_settings: () -> Settings,
	-- An absent store gives an empty cache; a failure gives nil plus a fixed error code.
	load_cache: () -> (Cache?, string?),
	-- nil on success, a fixed error code on failure
	save_cache: (cache: Cache) -> string?,
}

-- Hermes K4 status payload (kind "ai-limits/status", schema 1).
export type Payload = { [string]: any }

export type RefreshMode = "due" | "force"

return nil
