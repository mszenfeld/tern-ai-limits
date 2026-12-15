# AI Limits for Tern

A [Tern](https://docs.stencil.so/tern) plugin that shows how much you can
still use on every AI account you pay for:

- subscription limits (Claude Code, Codex) for each login, including several
  logins of the same vendor;
- the monthly API credits that come with those subscriptions (an estimate);
- the OpenRouter pay-as-you-go balance.

⌥⇧⌘U opens a panel over the current tab from anywhere in Tern, and one ring
per account sits in the widget bar at the foot of the window.

Subscription usage comes from the vendor CLIs.

## Requirements

- Tern with `tern.process.spawn` support (tested with 0.9.56).
- A Claude Code subscription login and `jq` for the status line helper, or a
  ChatGPT subscription login in Codex and a working executable on Tern's
  daemon or login `PATH`, or configured in `codex_bin`.
  Set up only the providers you use.
- macOS Keychain and `/usr/bin/curl` for the optional API credit estimates
  and OpenRouter balance. Subscription windows do not require API keys.

## Install

On the Mac where you run Tern, make sure `git` is on your `PATH`, then run:

```sh
tern plugin install github.com/mszenfeld/tern-ai-limits
tern plugin list
```

Look for `ai-limits` in the list, then run **AI Limits: Show limits** from
Tern's palette. The plugin runs locally; its panel isn't available in
sessions on remote hosts.

If you previously linked a checkout, run `tern plugin unlink ai-limits`
before installing. To update an installed copy, add `--force` to the
install command.

## Configure

Settings live in `config.json` in the plugin's data directory:

```text
~/Library/Application Support/Tern/plugin-data/ai-limits/config.json
```

Run **AI Limits: Edit settings** in the palette to open it. If the file is
missing, the plugin creates it with the default intervals and leaves account
discovery on. For example, to select specific accounts:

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
  `~/.claude` and Codex `CODEX_HOME` or `~/.codex`.
- `codex_bin` optionally selects an absolute or `~/…` path to the Codex
  executable for that account. Use it when Tern's `PATH` does not find the
  installation you use in your terminal.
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

Problems show in the panel's Details tab: an invalid account entry names its
field, and an unknown or invalid setting is reported and ignored. A
`config.json` that cannot be read, is larger than 64 KiB or does not contain
a valid JSON object shows no accounts until it is fixed. The panel
distinguishes a read failure from invalid contents and keeps the cached
readings in either case.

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

Complete a response in Claude Code, then refresh AI Limits. Claude Code
provides the [status line input](https://code.claude.com/docs/en/statusline#rate-limit-usage)
after a response; a Tern refresh can read the latest snapshot but cannot
make Claude Code generate one. The snapshot's own timestamp is shown as
the last read. The status line supplies the shared five-hour and weekly
windows, not Claude plan names, per-model windows or extra usage.

### Codex

Install or update Codex and sign in with ChatGPT in the profile you want
to track. For a custom profile, use the same `CODEX_HOME` when you sign in
and as `codex_home` in the plugin. AI Limits starts the
[Codex App Server](https://learn.chatgpt.com/docs/app-server) briefly to
read its account and limits. API-key logins do not report subscription
limits; you can still configure API credit estimates separately.

## API keys

API keys are generic passwords in the login Keychain. By default the service
is `tern-ai-limits` and the account is the key name:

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

**Keys you already keep in the Keychain** need no copy: name their items in
`config.json`'s `keys` (**AI Limits: Edit settings**), for example
`"AI_LIMITS_ANTHROPIC_ADMIN_KEY": { "service": "api/anthropic-admin" }`. The
plugin then reads that item with `/usr/bin/security find-generic-password -s
<service> [-a <account>] -w`, the Details tab names it as the key's source, a
missing item says so in its hint, and **Store API key…** no longer offers that
key. With `openrouter` left out, a named OpenRouter item that is missing shows
as missing credentials rather than hiding OpenRouter.

AI Limits reads keys at the next refresh (press `r` in the panel). There is
no `OPENROUTER_API_KEY` fallback; OpenRouter's `/credits` endpoint wants a
Management key.

**Keychain trust.** An item that `/usr/bin/security` creates gets the default
access list, which trusts the creating tool. AI Limits reads keys with that
same tool, so it can poll unattended without a dialog. The other side: any
program running as your user that invokes `/usr/bin/security` can read these
keys without a prompt too. Creating the items with `-T ""` would prevent
unattended reads, so every background poll would raise a Keychain dialog.
An item you created with another tool may not trust `/usr/bin/security`: the
first read then shows a macOS dialog (choose **Always Allow** for unattended
polling, with the same trade-off).

After a Keychain denial or timeout on an API key read, automatic attempts
stop for that source until you press Refresh.

## Use

- **⌥⇧⌘U** (Ctrl+Alt+Shift+M elsewhere), or **AI Limits: Show limits** in the
  palette, opens the panel as a glimpse over the current tab; a click outside
  it closes it, and ⌥⇧⌘U again does too.
- The glimpse is centered and up to 1120 px wide. Its height is capped at
  1000 px in Overview with three or more cards, and at 760 px otherwise.
  It shrinks and scrolls inside shorter Tern windows. Its head shows the
  account count and when it last updated. **Overview** opens with a compact summary of
  the tightest limit, next reset, API credits and OpenRouter balance when
  available. Hover a summary item for its source or breakdown. Below it are
  cards for each account and the OpenRouter balance. An account card shows
  each usage window's value and bar, with a tick
  where even use would leave the bar by now. Under the bar are the local
  date and time of the reset and a separate countdown. An amber
  `Runs out in ~14 h` badge flags a limit projected to run out before the
  reset. Open **Reset details** on an account to see how much is projected
  to remain in its other windows at reset. The account card also shows API
  credits, with the same tick for the billing cycle, and when they expire.
  A failed read shows its state in the card's head. The OpenRouter card
  adds what the balance went down by and, after a day of readings, how
  long it lasts at that rate (`$2.40 spent in 2 d · lasts ~8 d at this rate`).
  Overview shows at most two cards per row and switches to one column
  when the panel is too narrow for two.
  Below the limits and reset details, each account's chart shows its main
  window (its week, else its longest window) beside even pace, from 100%
  at the start to 0 at the reset. The OpenRouter chart follows its spend
  summary and shows the balance over the last 7 days. With multiple rows of
  cards, the plots grow as the Tern window gets taller.
  **Details** is a table of every source with its state, when it was read
  and when it is read next, beside the selected source's card: what it reads,
  when it was read and last tried, how often it is checked, its plan or its
  billing cycle and spend, and the hint for anything that needs you (a
  setting's card has Edit settings). Until you pick a source, the first that
  needs you is selected; the tab's count says how many do. The card moves
  under the table when the panel is too narrow for both.
- In **Overview**, ← or ↑ selects the previous card and → or ↓ selects the
  next one in reading order. The panel scrolls to the selected card. Enter
  gives that card and its larger chart the full width of the same popup.
  The arrow keys still switch cards; Esc returns to Overview with the same
  card selected.
- Tab and ⇧Tab (or `[` and `]`) switch tabs, `p` opens or closes all Reset
  details sections in Overview, ↑ and ↓ pick a source in Details, and `r`
  refreshes. Esc outside the preview or `q` closes the panel.
- **Widgets.** Each valid account offers a widget `ai-limits/<account id>`: a
  ring with the account's tightest window, its label and percentage left
  (styles `bar` and `text` are there too). Hover it for every window, the API
  credits, the status and a Refresh button; click it to open the panel. Run
  **AI Limits: Add widgets to the widget bar** to append the missing ones, or
  place them from palette › Edit widgets….
- To change the shortcut, bind `plugin.ai-limits.toggle` in `settings.json`:
  `"keybinds": { "cmd+alt+l": "plugin.ai-limits.toggle", "cmd+alt+shift+u": "unbind" }`.
  Tern leaves out a plugin's default chord that its own keymap already binds.
  Before Tern 0.9.54 the default was ⇧⌘U, which is now Tern's **Peek next
  waiting**; `"cmd+shift+u": "plugin.ai-limits.toggle"` in `keybinds` takes it
  back for this panel, in place of Peek next waiting.

The host refreshes sources that are due a second after loading and then every
minute. Refresh (`r`, the button, a widget's Refresh) asks for a manual
update, but each source keeps a 30-second minimum between attempts. If the
clock moves back, the next attempt starts that interval again. One refresh
has a 25-second budget, and a slow or failing source does not hide the
others. After a timeout, HTTP failure, rate limit or network error, the last
successful reading is shown as historical data. Once a window resets, its
old reading no longer counts toward the current limits or pace projections.
The panel shows the time of its latest successful reading; each widget
shows when its account's usage was last read.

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

Subscription usage uses two local interfaces:

- Claude Code's opt-in status line helper writes an owner-only
  `ai-limits-status.json` under the selected Claude configuration directory.
  It keeps the observation time, percentages and reset times only. Nothing
  else from the status line input (including session or project data) is
  written or logged. The plugin reads this file only if it is regular and
  no larger than 8 KiB. Remove the helper from your status line and delete
  the file to stop collecting Claude Code usage.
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

The cache is the `cache` entry of `tern.kv`, in `kv.json` in the plugin's data
directory. It holds whitelisted display data only: numbers, model labels,
plan and source names, states, times and key names. It never holds tokens,
key values, credential paths or raw responses. The cache and charts store
a digest of each configured source so a changed profile directory or Keychain
selection does not inherit old readings. Upgrading from an older version
that used the CLI logins directly discards the old subscription readings
without dropping API credit or OpenRouter readings with a matching digest.
The `history` entry beside the cache feeds the charts.
For each account it keeps the main window's kind, model, reset time, length and at most 85
readings of when the window was read and the percentage used, one per
2-hour slot of a week; for the OpenRouter balance, when it was read and the
amount, one per 2-hour slot. A window's readings are dropped once it has
been over for as long again, a balance reading once it is a week old. Log
lines are fixed texts such as `ai-limits: cache not saved`, never exception
messages. There is no telemetry.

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
- `no session` means the Claude Code status line reported a weekly limit but
  no five-hour limit. If the status line stops supplying rate limits, the
  helper leaves the last snapshot untouched; it remains dated and its windows
  stop counting as current after their reported reset. A missing snapshot
  shows setup instructions. An invalid snapshot or App Server reply is an
  error.
- `Runs out in ~…` and `~…% left at reset` assume the average rate since
  the window opened, so a burst early in the window weighs as much as the
  last hour. They show once a tenth of the window has gone and something has
  been used.
- A chart starts at the first reading the plugin took in that window (or,
  for the balance, in the last week) and draws a straight line across the
  time Tern was not running. Before the second reading it is a single point.
- `lasts ~…` divides the balance by what it went down by over the readings
  of the last week, top-ups left out, so a single large request moves it.

## Development

```sh
scripts/check.sh
```

runs the Lune tests (`lune run tests/run`), then luau-lsp over `host.luau`,
`window.luau` and `lib/**/*.luau`. It uses the installed Tern's API types
unless you pass `scripts/check.sh /path/to/tern.d.luau`. The checker adjusts
the duplicate `PaneEvent` in affected SDK versions in a temporary copy.
Any luau-lsp diagnostic fails the check, and so does a missing tool:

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
