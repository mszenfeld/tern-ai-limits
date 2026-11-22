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
- `lib/renew.luau` is the only module that writes credentials: it renews an
  expired Claude Code login and stores it back where Claude Code keeps it,
  changing only the token fields and reading the result back. Everything else
  reads credentials and never writes them.
- A new endpoint or credential source must be added to the README's
  Permissions & privacy section.
- Run `scripts/check.sh` before committing; it must pass with no luau-lsp
  diagnostics.
- `hermes-ai-limits` is a read-only reference for the port: never modify it.
- Tables that come from Tern (`tern.json.decode`, `tern.kv.get`,
  `cx.settings:get`) may carry a protected metatable, the JSON array tag.
  `table.clone` and `setmetatable` raise on them: copy element by element.
  Lune's decoder adds no such tag, so the tests only catch this when they tag
  lists themselves (see `tests/payload_test.luau`).
