# AI Limits for Tern

Check your remaining Claude Code and Codex usage in
[Tern](https://docs.stencil.so/tern). See when each limit resets and whether
you're on pace to run out. Press ⌥⇧⌘U to open the panel, or add a ring for
each login to your widget bar.

AI Limits reads subscription usage from the vendor CLIs and can track several
logins for either provider. It can also estimate monthly API credits and
show your OpenRouter pay-as-you-go balance.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/overview-dark.webp">
  <img src="docs/screenshots/overview.webp" alt="AI Limits overview in Tern: Claude Ultra and Codex Pro 500 plan badges, usage charts, estimated API credits, and the OpenRouter balance">
</picture>

*The screenshots use sample data.*

## Requirements

AI Limits needs Tern with `tern.process.spawn`. Tested on one Mac with
Tern 0.9.56.

Set up only the providers you use:

- [Claude Code](#claude-code) needs a subscription login and `jq` for the
  status line helper.
- [Codex](#codex) needs a ChatGPT subscription login and a working executable
  on Tern's daemon or login `PATH`. If Tern can't find it, set `codex_bin`.
- The optional API credit estimates and OpenRouter balance use macOS Keychain
  and `/usr/bin/curl`. You don't need API keys for subscription limits.

## Install

Run this on the Mac that runs Tern, with `git` on your `PATH`:

```sh
tern plugin install github.com/mszenfeld/tern-ai-limits
tern plugin list
```

Look for `ai-limits` in the list, then open **AI Limits: Show limits** from
Tern's palette. The panel is available in local sessions only.

If you linked a checkout before, run `tern plugin unlink ai-limits` before
installing. To update an installed copy, add `--force` to the install command.

### Widget bar

Run **AI Limits: Add widgets to the widget bar** from the palette to add
the missing widgets. To place them yourself, use **Edit widgets…**. Each
valid account has a widget named `ai-limits/<account id>`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/widget-hover-dark.webp">
  <img src="docs/screenshots/widget-hover.webp" width="330" alt="Claude Code widget hover card in Tern showing the Ultra plan, five-hour and weekly resets, estimated API credits, and Refresh">
</picture>

Each ring shows the account's tightest limit and the percentage left.
Choose `bar` or `text` if you prefer. Hover for the subscription plan, usage
windows, API credits, status and a Refresh button. Click the widget to open
the panel.

## Configure

Settings live in `config.json` in the plugin's data directory:

```text
~/Library/Application Support/Tern/plugin-data/ai-limits/config.json
```

Open **AI Limits: Edit settings** from the palette. If the file is missing,
AI Limits writes the default intervals and keeps looking for accounts.
To pick specific accounts, list them like this:

```json
{
  "accounts": [
    {
      "id": "claude",
      "vendor": "claude",
      "label": "Work",
      "config_dir": "~/.claude-work",
      "credits": { "grant_usd": 100, "cycle_day": 10, "admin_key": "AI_LIMITS_ANTHROPIC_ADMIN_KEY" }
    },
    {
      "id": "codex",
      "vendor": "codex",
      "label": "Main",
      "codex_home": "~/.codex",
      "credits": { "grant_usd": 100, "cycle_day": 1 }
    }
  ],
  "openrouter": true,
  "keys": {
    "AI_LIMITS_OPENAI_ADMIN_KEY": { "service": "api/openai-admin", "account": "me" }
  },
  "intervals": { "windows": 300, "costs": 1800, "balance": 300 }
}
```

- Omit `accounts` to use the default directories that exist: `CLAUDE_CONFIG_DIR`
  or `~/.claude`, and `CODEX_HOME` or `~/.codex`, each labeled `Default`. If
  an older starter file already has an `accounts` list, remove that field to
  restore discovery. Set `"accounts": []` to show no subscription accounts.
  `"accounts": {}` also reads as an empty list because Tern decodes `[]` and
  `{}` alike.
- List each login separately, up to 8 accounts; later entries are shown as
  skipped. Each `id` must be unique, 1–32 characters, start with a lowercase
  letter and contain only lowercase letters, digits and `-` (ids double as
  widget ids). `vendor` is `claude` or `codex`. `label` defaults to the id and
  may have 1–40 characters after trimming.
- `config_dir` is for Claude Code and `codex_home` for Codex. A path is `~`,
  `~/…` or absolute; relative paths are invalid. Without one, Claude uses
  its normal default configuration and Codex uses `CODEX_HOME` or `~/.codex`.
  Leave `config_dir` unset for a login you normally start with plain `claude`.
- `codex_bin` optionally selects an absolute or `~/…` path to the Codex
  executable for that account. Use it when Tern's `PATH` does not find the
  installation you use in your terminal.
- `plan` is an optional label override for an account whose CLI doesn't
  report the exact tier. For example, set `"plan": "max-5x"` for Claude Max
  (5×) or `"plan": "max-20x"` for Ultra (formerly Max 20×). For Codex Pro,
  `prolite`, `pro` and `promax` show Pro 100, Pro 200 and Pro 500,
  respectively. The override only changes the label.

- `credits` is optional. `grant_usd` is the subscription API grant you
  actually received, greater than 0 and at most 100000. `cycle_day` is the
  monthly billing day, 1–31; cycles start at midnight UTC, and days missing
  from a month use its last day. The estimate is the grant minus organization
  spend since that date, with a floor of zero.
- `credits.admin_key` names the Keychain item that holds the key, not the key
  itself. Defaults: `AI_LIMITS_ANTHROPIC_ADMIN_KEY` for Claude and
  `AI_LIMITS_OPENAI_ADMIN_KEY` for Codex. Other names are 2–64 characters of
  uppercase letters, digits and `_`, starting with a letter.
- `keys` points key names at Keychain items you already keep, so the plugin
  reads them there instead of under service `tern-ai-limits` (see
  [API keys](#api-keys)). Each entry is `{ "service": …, "account": … }`;
  `account` is optional and picks one item when the service has several. An
  invalid entry is reported and that key falls back to `tern-ai-limits`.
- Omit `openrouter` to read the balance once `AI_LIMITS_OPENROUTER_KEY` is
  stored; until then the panel shows OpenRouter as not configured, with the
  command that stores the key. `true` reports a missing key as missing
  credentials, which counts as needing attention; `false` hides OpenRouter.
- `intervals` sets the minimum seconds between automatic attempts: `windows`
  for subscription usage, `costs` for credit estimates and `balance` for
  OpenRouter. Each is an integer from 60 to 86400.

Details names the field in each invalid account entry. AI Limits reports and
ignores unknown or invalid settings. If it can't read `config.json`, the file
exceeds 64 KiB, or it isn't a valid JSON object, the panel shows no accounts
until you fix it. Read errors and invalid contents have separate messages.
Neither discards the cached readings.

## Subscription usage

### Claude Code

Find the installed status line helper:

```sh
printf '%s\n' "$(tern plugin dir)/ai-limits/scripts/claude-statusline.sh"
```

Add `statusLine` to the Claude Code profile's `settings.json`, replacing the
example path with the one printed above:

```json
{
  "statusLine": {
    "type": "command",
    "command": "sh '/absolute/path/to/plugins/ai-limits/scripts/claude-statusline.sh'"
  }
}
```

If you already use a status line, add its executable and arguments after
`--`. For example, use `"command": "sh '/absolute/path/to/plugins/ai-limits/scripts/claude-statusline.sh' -- bash ~/.claude/statusline.sh"`.
Both commands get the same JSON input; the helper keeps the existing display
and writes `ai-limits-status.json` under `CLAUDE_CONFIG_DIR` or `~/.claude`.
Point the plugin's `config_dir` at the same profile if you use a custom
directory. For an existing inline command with shell pipes or redirections,
put that command in a script and pass the script after `--`.

The status line is optional and supplies automatic readings. Claude Code sends
the [status line input](https://code.claude.com/docs/en/statusline#rate-limit-usage)
after a response. After five minutes without a new reading, the panel and
widget show the percentages as last readings rather than current values.

On macOS, press **Refresh** to read the official Claude Code
[`/usage` panel](https://code.claude.com/docs/en/commands#all-commands).
The widget refreshes its account; the main panel refreshes all accounts.
This uses `claude` on `PATH` and `/usr/bin/expect` to open a short-lived
terminal. It sends `/usage`, not a prompt to the model. If the panel is
unavailable or its output changes, AI Limits keeps the last reading and
shows the failure. Automatic polling never opens a terminal.

AI Limits shows the shared five-hour and weekly windows, not per-model
limits or extra usage. Reset times shown by `/usage` have minute precision.

AI Limits calls [`claude auth status`](https://code.claude.com/docs/en/cli-reference#cli-commands)
for the same profile to read its subscription type. If Claude Code returns
`Max` without a multiplier, the panel just says Max. Check your subscription
on claude.ai and use the `plan` setting if you want to show the exact tier.
If the command fails or doesn't report a known plan, the limits still work.

### Codex

Install or update Codex and sign in with ChatGPT in the profile you want
to track. For a custom profile, use the same `CODEX_HOME` when you sign in
and as `codex_home` in the plugin. AI Limits starts the
[Codex App Server](https://learn.chatgpt.com/docs/app-server) briefly to
read its account and limits. The panel shows the plan reported by the App
Server, including the Pro variant when available. API-key logins do not
report subscription limits; you can still configure API credit estimates
separately.

## API keys

Store API keys as generic passwords in your login Keychain. By default the
service is `tern-ai-limits` and the account is the key name:

| Key | Name |
|-----|------|
| Anthropic Admin API key | `AI_LIMITS_ANTHROPIC_ADMIN_KEY`, or the account's `admin_key` |
| OpenAI Admin API key | `AI_LIMITS_OPENAI_ADMIN_KEY`, or the account's `admin_key` |
| OpenRouter Management key | `AI_LIMITS_OPENROUTER_KEY` |

Run **AI Limits: Store API key…** and pick a name: a terminal tab opens on
this Mac running `security`, which asks for the key twice. Or run it yourself:

```sh
security add-generic-password -U -s tern-ai-limits -a AI_LIMITS_ANTHROPIC_ADMIN_KEY -w
```

To use a key you already keep in the Keychain, name the item in
`config.json`'s `keys` (**AI Limits: Edit settings**), for example
`"AI_LIMITS_ANTHROPIC_ADMIN_KEY": { "service": "api/anthropic-admin" }`. AI Limits
reads that item with `/usr/bin/security find-generic-password -s
<service> [-a <account>] -w`. Details names it as the source and shows a hint
if the item is missing. **Store API key…** no longer offers keys with an item
specified. If you leave out `openrouter` and specify a missing OpenRouter item,
the panel reports missing credentials instead of hiding OpenRouter.

AI Limits reads keys at the next refresh (press `r` in the panel). There is
no `OPENROUTER_API_KEY` fallback; OpenRouter's `/credits` endpoint wants a
Management key.

The Keychain's default access list trusts the tool that created an item.
AI Limits reads keys with `/usr/bin/security`, so when the same tool creates
the item, it can read the key without prompting. Any other program running
as your user can also invoke `/usr/bin/security` to read it. Creating the
item with `-T ""` would prompt on every background poll. If a different
tool created your item, macOS may prompt on the first read. Choosing
**Always Allow** allows unattended reads with the same trade-off.

After a Keychain denial or timeout on an API key read, automatic attempts
stop for that source until you press Refresh.

## Use

Open **AI Limits: Show limits** from the palette or press ⌥⇧⌘U
(Ctrl+Alt+Shift+M elsewhere). The panel opens over the current tab. Click
outside it or press the shortcut again to close it.

### Overview

The header shows your account count and the last successful read. Each
account card shows a plan badge when the plan is known. Below the header,
the summary shows your tightest limit, next reset, estimated API credits and
OpenRouter balance when available. Hover over a value for its source or
breakdown. Each window has a usage bar, a reset time in your local time zone
and a countdown. The tick on the bar marks where you'd be at an even pace.
An amber `Runs out in ~14 h` badge means the current pace would exhaust the
limit before it resets.

Open **Reset details** to see how much you might have left in the other
windows at reset. The usage chart compares the main window (the week, or the
longest window if there is no week) with an even pace from 100% to 0%. Each
card also shows estimated API credits with a billing-cycle pace tick and
expiry date. If a read failed, the card header shows its state. OpenRouter
shows a seven-day balance chart and, after a day of readings, an estimate of
how long the balance will last (`$2.40 spent in 2 d · lasts ~8 d at this rate`).

The centered panel is up to 1120 px wide and shows up to two cards per row.
Its height is capped at 1000 px in Overview with three or more cards and
760 px otherwise. In a smaller window, cards stack in one column when
needed and the panel scrolls. Plots in multi-row layouts grow with the window.

### Details

The source table shows each read's state, last read and next check. Select a
source to see what it reads, when it last tried, how often it runs, and its
plan or billing cycle and spend. If it needs attention, the card tells you
what to do. Setting errors have an Edit settings action. Details initially
selects the first source that needs attention, and the tab count shows how
many there are. In a narrow panel the selected card moves below the table.

### Keys and refresh

- In Overview, ← and ↑ go to the previous card, and → and ↓ go to the next.
  The panel scrolls to the selected card. Enter opens it at full width with a
  larger chart. The arrow keys still switch cards, and Esc returns to Overview
  with the same card selected.
- Tab and ⇧Tab (or `[` and `]`) switch tabs. Press `p` to open or close all
  Reset details in Overview. In Details, ↑ and ↓ pick a source.
- Press `r` to refresh. Esc outside the card preview or `q` closes the panel.

To change the shortcut, bind `plugin.ai-limits.toggle` in `settings.json`:
`"keybinds": { "cmd+alt+l": "plugin.ai-limits.toggle", "cmd+alt+shift+u": "unbind" }`.
Tern skips a plugin's default shortcut if Tern already uses it. Before Tern
0.9.54, AI Limits used ⇧⌘U by default. Tern now uses it for **Peek next
waiting**. Add `"cmd+shift+u": "plugin.ai-limits.toggle"` to `keybinds` to use
that shortcut for AI Limits instead.

AI Limits checks which sources are due a second after loading, then every
minute. Use `r`, the panel button or a widget's Refresh to check manually.
Manual attempts for the same source are at least 30 seconds apart. An
automatic Claude snapshot read does not delay a manual Claude `/usage` check.
If the clock moves backwards, the next attempt starts that interval again.
A refresh has a 25-second budget. A slow or failing source doesn't hide the
others.

After a timeout, HTTP failure, rate limit or network error, AI Limits shows
the last successful reading as historical data. After a window resets, its
old reading doesn't count toward current limits or pace projections. The
panel shows the latest successful read, and each widget shows when its own
account was last read.

## Permissions & privacy

The plugin makes GET requests to these endpoints for the optional API
features:

| Endpoint | Credential and purpose |
|----------|------------------------|
| `https://api.anthropic.com/v1/organizations/analytics/cost` | The account's Anthropic Admin key, sent in `x-api-key`; organization cost since the billing-cycle start. |
| `https://api.openai.com/v1/organization/costs` | The account's OpenAI Admin key, sent as Bearer authorization; organization cost since the billing-cycle start. |
| `https://openrouter.ai/api/v1/credits` | `AI_LIMITS_OPENROUTER_KEY`, sent as Bearer authorization; credits minus usage. |

Each of these requests runs `/usr/bin/curl -q --config -`. The URL and headers
go to curl on stdin as a config file, so credentials never appear in a process's
arguments; `-q` keeps curl from reading a `.curlrc`. The config allows HTTPS
only (`proto = "=https"`), has no `location` option, so curl never follows a
redirect and never forwards a credential to another host (a redirect is
reported as an HTTP error), stops a body larger than 1 MiB while it
downloads, bounds each request's time and identifies itself as
`tern-ai-limits/0.1.0`. A key holding control characters is
refused before anything runs. Tern's own `tern.fetch` is not used because it
follows redirects and would forward `x-api-key` with them.

Subscription usage goes through the official CLIs:

- Claude Code's opt-in status line helper writes an owner-only
  `ai-limits-status.json` under the selected Claude configuration directory.
  It keeps the observation time, percentages and reset times only. Nothing
  else from the status line input (including session or project data) is
  written or logged. The plugin reads this file only if it is regular and
  no larger than 8 KiB. Remove the helper from your status line and delete
  the file to stop collecting Claude Code usage.
  To label the subscription, the plugin runs `claude auth status` with
  `CLAUDE_CONFIG_DIR` set for that profile. It keeps only a recognized plan
  name from the JSON response, never the email address, organization details
  or raw output. It skips the plan lookup when you set the `plan` override.
- Manual Claude refresh checks the subscription login with `claude auth
  status`, then opens the CLI in a private, empty directory under the
  plugin's data folder. It disables user hooks, MCP servers, Remote Control
  startup and prompt history for that process. Claude Code handles its own
  authentication and quota request. AI Limits parses the rendered terminal
  output in memory and keeps only the shared windows, reset times, read time
  and recognized plan, never the terminal output or credentials.
- The plugin launches `codex app-server --listen stdio://`, with the profile
  directory set through the child process's `CODEX_HOME`. It calls
  `account/read` without asking for a token refresh, then
  `account/rateLimits/read` for a ChatGPT login. Codex handles authentication
  and any network requests made by the App Server. The plugin does not keep
  account identifiers or email addresses from its replies, and does not
  start a thread or make model requests.

The plugin does not read or modify Claude Code or Codex login files, tokens
or Keychain items. For the optional API features, it reads only the keys
under Keychain service `tern-ai-limits` or the explicit overrides in
`config.json`'s `keys`, via `/usr/bin/security find-generic-password … -w`.
Key values never go in `config.json`. **Store API key…** opens a terminal
tab where `security` asks you for the key.

AI Limits stores its `cache` entry in `tern.kv`, in `kv.json` in the plugin's
data directory. The cache only holds display fields: numbers, model labels,
plan and source names, states, times and key names. It never holds tokens,
key values, credential paths or raw responses. The cache and charts keep a
digest for each source so a different profile directory or Keychain item
doesn't inherit the old readings. An upgrade from a version that used CLI
logins directly drops the old subscription readings. It keeps API credit and
OpenRouter readings if their digests still match.

The `history` entry feeds the charts. For each account it keeps the main
window's kind, model, reset time and length. It stores at most 85 readings
of the time and percentage used, one per 2-hour slot of a week. For
OpenRouter it stores the time and balance, also one per 2-hour slot. Window
readings expire one window length after the reset. Balance readings expire
after a week. Logs use fixed messages such as `ai-limits: cache not saved`
instead of raw exceptions. There is no telemetry.

## Known limits

- API credits are an estimate, not a provider balance. Cost data arrives
  late: Anthropic says usually within 4 hours, sometimes up to 24 hours;
  OpenAI publishes no lag guarantee. Until costs arrive the remainder can read
  too high.
- Organization spend includes costs the subscription credits may not cover,
  which can only lower the estimate. Purchased API credits are not visible.
  The first grant may be prorated, so enter the grant you actually received.
  New Anthropic subscribers can claim their credits after 7 days.
- API keys are macOS-only (Keychain).
- `"accounts": {}` reads as an empty list, not as an invalid setting.
- `no session` means Claude Code reported a weekly limit but no five-hour
  limit. If the status line stops supplying limits, the helper leaves the
  last snapshot untouched. A reading stops counting as current after five
  minutes or at its reported reset, whichever comes first. A missing
  snapshot shows the options for a manual or automatic reading. An invalid
  snapshot, unreadable `/usage` panel or invalid App Server reply is an error.
- `Runs out in ~…` and `~…% left at reset` assume the average rate since
  the window opened, so a burst early in the window weighs as much as the
  last hour. They show once a tenth of the window has gone and something has
  been used.
- A chart starts at the first reading the plugin took in that window (or,
  for the balance, in the last week) and draws a straight line across the
  time Tern was not running. Before the second reading it is a single point.
- `lasts ~…` divides the balance by what it went down by over the readings
  of the last week, top-ups left out, so a single large request moves it.

## Report a problem

[Open an issue](https://github.com/mszenfeld/tern-ai-limits/issues/new) with
your macOS, Tern and provider CLI versions, plus the first step that failed.
If you include a screenshot, hide any account names you don't want to share.
Leave out keys, tokens and full configuration files.

## Development

Run the repository checks:

```sh
scripts/check.sh
```

The script runs the Lune tests (`lune run tests/run`) and checks `host.luau`,
`window.luau` and `lib/**/*.luau` with luau-lsp. It uses the installed Tern's
API types unless you pass `scripts/check.sh /path/to/tern.d.luau`. On
affected SDK versions, it adjusts the duplicate `PaneEvent` in a temporary
copy. The script fails if a tool is missing or luau-lsp reports a diagnostic.
Install the tools first:

- Lune 0.11.1 or later: `brew install lune`.
- luau-lsp 1.70.1 in `.tools/` (gitignored):

  ```sh
  mkdir -p .tools
  curl -fsSL -o .tools/luau-lsp.zip https://github.com/JohnnyMorganz/luau-lsp/releases/download/1.70.1/luau-lsp-macos.zip
  unzip -o .tools/luau-lsp.zip -d .tools && chmod +x .tools/luau-lsp
  ```

GitHub Actions runs the same check on macOS for pull requests and pushes to
`main`. It uses pinned Lune, luau-lsp and a public Tern SDK revision; it does
not need Tern installed or any provider credentials.

`tern plugin types .` writes `tern.d.luau` (gitignored) for an editor's
luau-lsp. That file is the source of truth for the Tern API; the docs site
can lag it.

`host.luau` runs the engine, the panel block and the widgets; `window.luau`
holds the palette commands. `lib/` holds `--!strict` modules; only
`deps.luau`, `view.luau` and `widgets.luau` touch the `tern` global. Tests use
fakes: no network, no Keychain and no vendor hosts. The one real process is
`tests/curl_test.luau`, which runs `/usr/bin/curl` against a Lune server on
127.0.0.1.

## License

[MIT](LICENSE).
