--!strict
-- Shared types. Type-only: no `tern` global, no side effects, safe to
-- require from Lune tests and from both plugin halves.

-- A finished process. `status` is -2 when the program could not be spawned
-- and -1 when it was killed by the timeout or a signal.
export type RunResult = { status: number, stdout: string, timed_out: boolean }

export type RunOptions = { timeout_ms: number, stdin: string?, env: { [string]: string }? }

export type ChildHandle = {
	write: (self: ChildHandle, data: string) -> (),
	stop: (self: ChildHandle) -> (),
	-- Asks the child to end, so it can finish writing its files, and stops
	-- it when it hasn't within a few seconds.
	quit: (self: ChildHandle) -> (),
}

export type SpawnOptions = {
	env: { [string]: string },
	cwd: string?,
	stdout: (chunk: string) -> (),
	exit: (status: number) -> (),
}

export type TimerHandle = { cancel: (any) -> () }

-- Every effect the pure modules need. `lib/deps.luau` implements it with
-- `tern.*`; `tests/support/fake.luau` implements it with fakes.
export type Deps = {
	now: () -> number, -- UTC epoch seconds (os.time())
	monotonic_ms: () -> number, -- tern.now()
	localtime: (t: number) -> { [string]: any }, -- os.date("*t", t)
	platform: string, -- tern.runtime.os: "macos", "linux", "windows", "ios"
	home: string,
	plugin_dir: string,
	plugin_data: string,
	getenv: (name: string) -> string?,
	exists: (path: string) -> boolean,
	is_dir: (path: string) -> boolean,
	-- nil plus "missing" or "unreadable" on failure
	read_file: (path: string, max_bytes: number) -> (string?, string?),
	-- error text, or nil on success
	write_file: (path: string, text: string) -> string?,
	decode_json: (text: string) -> (boolean, any),
	encode_json: (value: any, pretty: boolean) -> string,
	sha256_hex: (s: string) -> string,
	run: (argv: { string }, opts: RunOptions, done: (RunResult) -> ()) -> (),
	spawn: (argv: { string }, opts: SpawnOptions) -> ChildHandle?,
	after: (ms: number, fn: () -> ()) -> TimerHandle,
	-- Diagnostics without secrets or paths (tern.log.warn in the plugin).
	warn: (message: string) -> (),
}

-- A settings problem: the field path and a fixed reason code.
export type Issue = { field: string, reason: string }

-- Where an API key lives in the macOS Keychain: a generic password by
-- service, and by account when the service holds several.
export type KeyRef = { service: string, account: string? }

-- `keychain` is the item named for `key_name` in config.json's `keys`; nil
-- means service "tern-ai-limits", account `key_name`.
export type Credits = { cycle_day: number, key_name: string, keychain: KeyRef? }

export type AccountSpec = {
	kind: "account",
	id: string,
	vendor: string, -- "claude" | "codex" | "antigravity" | "kimi"
	label: string,
	plan: string?, -- canonical display label, when manually specified
	config_dir: string?,
	codex_home: string?,
	codex_bin: string?,
	-- Antigravity: false shows every model group's windows, not the first's alone.
	fold_models: boolean?,
	credits: Credits?,
	-- Why the spend settings can't be used, with `credits` nil: an invalid
	-- credits block ("invalid-config") or a key another provider may share
	-- ("key-conflict"). Only the spend report stops; the limits still update.
	credits_issue: Issue?,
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

export type Settings = {
	entries: { Entry },
	-- nil is auto mode. false also when the OpenRouter key may share a
	-- Keychain item with another provider's key (a "key-conflict" issue).
	openrouter: boolean?,
	intervals: Intervals,
	-- The most cards side by side in Overview; nil when unset.
	columns: number?,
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
	observed_at: number?, -- Source observation time when a refresh reads an existing snapshot.
	data: { [string]: any },
}

export type HttpFailure = { state: string, status: number?, reason: string? }

-- Display records by source key, each bound to the configuration it was read with.
export type Cache = { schema: number, sources: { [string]: { [string]: any } } }

-- Engine persistence port.
export type Store = {
	load_settings: () -> Settings,
	-- An absent store gives an empty cache; a failure gives nil plus a fixed error code.
	load_cache: () -> (Cache?, string?),
	-- nil on success, a fixed error code on failure
	save_cache: (cache: Cache) -> string?,
}

-- Plugin status payload (kind "ai-limits/status", schema 1).
export type Payload = { [string]: any }

export type RefreshMode = "due" | "force" | "usage" | "panel"

return nil
