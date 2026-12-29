# Contributor rules

- Write everything in English: code, comments, UI text, docs and commit
  messages.
- `tern.d.luau` (from `tern plugin types .`) is the source of truth for the
  Tern API; the docs site can lag it.
- Modules under `lib/` start with `--!strict`, require siblings by relative
  path only and never touch the `tern` global, except `lib/deps.luau` (the
  only adapter from `tern.*` to `Deps`), `lib/view.luau` and
  `lib/widgets.luau`. `host.luau` and `window.luau` are the entry points.
- Tests use fakes only: no network, no real Keychain, no vendor hosts. The one
  real process is `tests/curl_test.luau`, which runs `/usr/bin/curl` against a
  Lune server on 127.0.0.1.
- Never put tokens, keys or paths in the cache, logs, UI or a process's
  arguments. Failures travel as fixed codes and log fixed lines, never
  exception text.
- Never read, refresh or write Claude Code, Codex, Antigravity, Kimi Code or omp credentials. Use the
  Claude Code status line when it provides a current reading. The plugin may
  run Claude Code's official `/usage` panel when the user presses Refresh,
  or when opening AI Limits or polling in the background if a configured
  Claude profile has no current reading. Rate-limit background `/usage`
  attempts per profile and never send a prompt to the model. Read Codex
  limits through App Server, Antigravity limits through `agy usage` and Kimi
  limits through `kimi web --json`. Read the Google AI Ultra allowance for
  third-party agents from `omp usage --history`; run a live `omp usage` only
  when the user presses Refresh. Only the user-facing Store API key command
  opens a prompt to store a plugin API key.
- A new endpoint or credential source must be added to the README's
  Permissions & privacy section.
- Run `scripts/check.sh` before committing; it must pass with no luau-lsp
  diagnostics.
- Tables that come from Tern (`tern.json.decode`, `tern.kv.get`,
  `cx.settings:get`) may carry a protected metatable, the JSON array tag.
  `table.clone` and `setmetatable` raise on them: copy element by element.
  Lune's decoder adds no such tag, so the tests only catch this when they tag
  lists themselves (see `tests/payload_test.luau`).
