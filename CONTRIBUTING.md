# Development

[Back to AI Limits](README.md)

Install Lune 0.11.1 or later (`brew install lune`) and luau-lsp 1.70.1:

```sh
mkdir -p .tools
curl -fsSL -o .tools/luau-lsp.zip https://github.com/JohnnyMorganz/luau-lsp/releases/download/1.70.1/luau-lsp-macos.zip
unzip -o .tools/luau-lsp.zip -d .tools && chmod +x .tools/luau-lsp
```

Run the checks before committing:

```sh
scripts/check.sh
```

The script runs the Lune tests (`lune run tests/run`) and checks `host.luau`,
`window.luau` and `lib/**/*.luau` with luau-lsp. It uses the installed Tern's
API types unless you pass `scripts/check.sh /path/to/tern.d.luau`. With an
affected SDK version it adjusts the duplicate `PaneEvent` in a temporary
copy. The check fails if a tool is missing or luau-lsp reports a diagnostic.

GitHub Actions runs the same check for pull requests and pushes to `main`
using pinned tools and a public Tern SDK revision. It needs neither Tern nor
provider credentials installed.

Run `tern plugin types .` to generate `tern.d.luau` for editor diagnostics.
That file is the source of truth for the Tern API; the docs site can lag it.

`host.luau` runs the engine, panel, and widgets. `window.luau` handles palette
commands. Modules in `lib/` use `--!strict`; only `deps.luau`, `view.luau` and
`widgets.luau` touch the `tern` global.

Tests use fakes: no vendor hosts, no Keychain. The one real process is
`tests/curl_test.luau`, which runs `/usr/bin/curl` against a Lune server on
`127.0.0.1`.
