# Development

[Back to AI Limits](README.md)

On macOS, install Lune 0.11.1 or later and `jq` (`brew install lune jq`).
The helper checks use `tclsh` from the system. If it is missing, run
`brew install tcl-tk@8` and add `$(brew --prefix tcl-tk@8)/bin` to `PATH`.
Install luau-lsp 1.70.1:

```sh
mkdir -p .tools
curl -fsSL -o .tools/luau-lsp.zip https://github.com/JohnnyMorganz/luau-lsp/releases/download/1.70.1/luau-lsp-macos.zip
unzip -o .tools/luau-lsp.zip -d .tools && chmod +x .tools/luau-lsp
```

Run the checks before committing:

```sh
scripts/check.sh
```

The script checks that `plugin.toml` and `lib/version.luau` agree. It checks
the two Claude helpers without running Claude Code: the status line writer
gets synthetic input in a temporary profile, and the Expect script is parsed
for Tcl completeness without being executed. It then runs `lune run tests/run`
and checks `host.luau`, `window.luau` and `lib/**/*.luau` with luau-lsp.

The script uses the installed Tern's API types unless you pass
`scripts/check.sh /path/to/tern.d.luau`. With an affected SDK version it adjusts
the duplicate `PaneEvent` in a temporary copy. It fails on missing tools or
luau-lsp diagnostics.

Run `tern plugin types .` to generate `tern.d.luau` for editor diagnostics and
regenerate it after every Tern update. That file is the source of truth for the
installed Tern API; the docs site can lag it.

`host.luau` runs the engine, panel, and widgets. `window.luau` handles palette
commands. Modules in `lib/` use `--!strict`; only `deps.luau`, `view.luau` and
`widgets.luau` touch the `tern` global.

The Lune tests use fakes: no vendor hosts or real Keychain access. The only
external process they start is `/usr/bin/curl` in `tests/curl_test.luau`,
against a Lune server on `127.0.0.1`.

## Compatibility and release smoke test

AI Limits targets local Tern sessions on macOS. The existing Tern baseline is
0.9.56 (81db04d). GitHub Actions runs `scripts/check.sh` on macOS 26 with
Lune 0.11.1, luau-lsp 1.70.1 and public Tern SDK revision `62e3b485`, which
matches that Tern build. These checks do not run Tern or any provider CLI.
Minimum supported Claude Code, Codex and Kimi Code CLI versions have not been established;
Antigravity CLI needs 1.5.22, the first version with `agy usage`.

Before releasing a build, update `plugin.toml` and `lib/version.luau` together
and run the checks. On a Mac with a local Tern session, use the latest stable
Tern, Claude Code, Codex, Antigravity CLI and Kimi Code CLI versions available
when you run the smoke test. Record the macOS version and the output of
`tern --version`, `claude --version`, `codex --version`, `agy --version` and
`kimi --version`. Use subscription test profiles with optional API features
turned off.

1. In the release checkout, run `tern plugin link .`, then
   `tern plugin reload ai-limits`. An installed copy with the same ID must be
   removed before linking; use a test setup if you need to keep your usual
   install. Check that the `ai-limits` line in `tern plugin list` says `ready`
   and matches the candidate version. Record the line and the checkout commit
   (`git rev-parse HEAD`); note any local changes. If testing a Git-installed
   copy instead, record its installed commit from the install output or
   `ai-limits/.tern-origin.json` under `tern plugin dir`.
2. Add widgets for two Claude subscription test profiles. With no current
   readings, leave the panel closed and let AI Limits refresh in the
   background. Confirm that both widgets show fresh `/usage` readings.
3. Set up the [status line helper](docs/setup.md#automatic-claude-code-updates).
   For a link, use the helper in the checkout, not under `tern plugin dir`.
   With the panel closed, let Claude Code finish a response. Confirm that
   the widget picks up the new status line reading on the next background
   check, without waiting for the `windows` interval.
4. Sign in to Codex with ChatGPT and confirm that the panel shows its reported
   subscription limits and reset times. Sign in with `agy login` and confirm
   that an Antigravity account shows the numbers `agy usage` prints. With
   Google AI Ultra in omp, press Refresh and compare the third-party agents
   row with `omp usage --provider google-ai-ultra`. Sign in
   with `kimi login` and confirm that a Kimi account shows the numbers of
   `/usage` in `kimi`, and that no `kimi web` process stays behind.
5. Press `r` in the panel. Add the account widgets, hover a widget and use its
   **Refresh** button. Confirm that the selected account updates and that
   clicking the widget opens the panel.

Record the build, exact versions and pass/fail for each step in the release
notes or PR. If anything failed, include the first failure and a short,
redacted description. Do not include tokens, keys, private paths, account
details, raw provider output or full configuration files.
