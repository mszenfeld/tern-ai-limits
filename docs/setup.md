# Set up AI Limits

[Back to AI Limits](../README.md)

## Install or update

Follow the [quick start](../README.md#get-started) on the Mac that runs Tern.
AI Limits needs a Tern version with `tern.process.spawn`; it has been tested
with Tern 0.9.56. Use `tern plugin list` to check that `ai-limits` is installed.

To update, add `--force` to the install command. If you linked a local
checkout and want to switch to the installed copy, run
`tern plugin unlink ai-limits` first.

## Claude Code

Sign in to Claude Code with your subscription and make sure Tern can run
`claude` from its `PATH`. When you open the panel, AI Limits checks any Claude
account's login before showing its reading. If it needs a new one, it uses
a fresh status line snapshot or reads Claude Code's `/usage` panel. To check
again, press **Refresh** in the panel or on the widget for that account.

On macOS, reading [`/usage`](https://code.claude.com/docs/en/commands#all-commands)
opens a short-lived Claude Code session using `/usr/bin/expect`.
It doesn't send a prompt to the model. AI Limits shows the shared five-hour
and weekly windows, with reset times to the minute. It doesn't show
per-model limits or extra usage from Claude Code.

### Automatic Claude Code updates

Claude Code sends usage data to its [status line](https://code.claude.com/docs/en/statusline#rate-limit-usage)
after a response. The optional helper needs `jq` and saves a local reading
for AI Limits. AI Limits checks for new readings every minute, even with
the panel closed. On macOS, if a configured Claude profile has no current
reading, AI Limits can read `/usage` in the background. Each profile gets
at most one automatic `/usage` attempt per `windows` interval (five
minutes by default). A fresh status line reading can update the widget
without waiting for that interval.

1. Find the installed helper:

   ```sh
   printf '%s\n' "$(tern plugin dir)/ai-limits/scripts/claude-statusline.sh"
   ```

2. Add `statusLine` to the Claude Code profile's `settings.json`. Replace
   `/absolute/path/to/plugins/ai-limits/scripts/claude-statusline.sh` with the
   path from step 1. Keep your other settings.

   ```json
   {
     "statusLine": {
       "type": "command",
       "command": "sh '/absolute/path/to/plugins/ai-limits/scripts/claude-statusline.sh'"
     }
   }
   ```

3. Use Claude Code as usual. The helper writes `ai-limits-status.json` under
   `CLAUDE_CONFIG_DIR` or `~/.claude`. For a custom profile, point AI Limits'
   `config_dir` at the same directory.

If you already have a status line, pass its executable and arguments after
`--`. For example:

```json
{
  "statusLine": {
    "type": "command",
    "command": "sh '/absolute/path/to/plugins/ai-limits/scripts/claude-statusline.sh' -- bash ~/.claude/statusline.sh"
  }
}
```

Both commands receive the same input, so your existing status line stays
visible. If the original command uses pipes or redirections, put it in a
script and pass the script after `--`.

## Remove AI Limits

If you set up the Claude Code helper, restore your original `statusLine`
command in the profile's `settings.json` before removing the plugin. If
you used `--`, the command after it is your original. If you had no
status line before, remove the `statusLine` setting. Delete the
`ai-limits-status.json` snapshot if you no longer want it.

Remove the installed plugin with `tern plugin remove ai-limits`. For a
linked checkout, use `tern plugin unlink ai-limits` instead. Remove any
AI Limits widgets from the widget bar. To remove keys you no longer use,
delete their `tern-ai-limits` entries in Keychain Access. Leave mapped
entries in place if another tool uses them.

## Codex

Install or update Codex and sign in with ChatGPT. AI Limits starts the
[Codex App Server](https://learn.chatgpt.com/docs/app-server) briefly to read
your plan and limits. API-key logins don't report subscription limits.

Use the same `CODEX_HOME` when you sign in to a custom profile and when you
set its `codex_home` in AI Limits. If Tern can't find the Codex executable on
its daemon or login `PATH`, set `codex_bin` to your executable's full path.

## Google Antigravity

Google AI plans report their coding limits through the
[Antigravity CLI](https://antigravity.google/docs/cli/commands/usage). Gemini
CLI no longer serves these plans. Install version 1.5.22 or later and sign in:

```sh
brew install --cask antigravity-cli
agy login
```

AI Limits runs `agy usage` for you, which doesn't use up quota. Gemini models
share one set of limits, and Claude and GPT models another. Each has a weekly
window and, on paid plans, a five-hour one. A window you haven't used yet has
no reset time, or one that moves with every reading. The chart follows the
weekly Gemini window. Its line stays at the start, at 100%, until you use
Gemini in Antigravity.

The card shows the Gemini windows and folds the others under **Claude and
GPT**, with the lowest percentage left in them. Click the line to open it, or
press Enter for the card preview, where it's open. To always show every
window, add `"fold_models": false` to the account. The widget and the
**Tightest limit** count all the windows either way.

These are Antigravity limits: chats in the Gemini app have their own. `agy`
keeps one login, so add one Antigravity account at most. It doesn't report
your plan; set `plan` if you want a label. A Gemini API key has no
subscription limits to show.

### Google AI Ultra in other agents

Until January 9, 2027, Google AI Ultra includes a separate
[monthly allowance](https://aistudio.google.com/docs/google-ai-plan-in-other-apps)
for third-party coding agents. If you use it in [omp](https://omp.sh), the
Google Antigravity card also shows **Month · Third-party agents**. There is
nothing to set up beyond signing in to Google AI Ultra in omp. It has been
tested with omp 19.8.16.

All the agents you connect share this allowance, and it doesn't affect the
Antigravity limits. The widget and the **Tightest limit** count it too.

omp asks Google for the allowance when you use the plan in omp, and AI Limits
shows the last reading omp recorded. The card says how old it is. After using
the plan in another agent or omp profile, press **Refresh** for a new reading.
The row goes away when the month ends or omp has no reading from the last
seven days, and comes back with the next one.

omp and `agy` have separate logins. Use the same Google account in both, or
the card mixes two accounts. If omp has several Google AI Ultra logins, the
row shows the one it read last. Google reports when the month ends but not
when it began, so the even pace can be off by a few days.

## Kimi Code

Kimi Code comes with a Kimi membership from Plus up, and with the older plans
from Andante up. Install the CLI and sign in:

```sh
brew install kimi-code
kimi login
```

The CLI picks kimi.com or kimi.ai for you. To choose the site yourself, add
`--region mainland-cn` or `--region global`. If AI Limits says the login has no
limits, run `kimi login` again with the account and site of your membership.

The CLI has no command that prints the limits, so AI Limits starts its
[local server](https://www.kimi.com/code/docs/en/kimi-code-cli/reference/kimi-command.html)
for a moment and asks it. See [what that involves](privacy.md#subscription-usage).
It has been tested with Kimi Code CLI 2.11.1.

You see the five-hour window and the month. Kimi removed the weekly limit in
December 2026; AI Limits shows one if your account still reports it. The month
is the quota your whole Kimi membership shares, so chats and other Kimi
products use it up too. Kimi reports when the month ends but not when it
began: some subscriptions renew every 30 days, others on the same day of each
month. AI Limits assumes the longer of the two, so the even pace can be up to
three days off. The chart follows the month. Set `plan` if you want a label.

## Choose which accounts to show

Open **AI Limits: Edit settings** from the palette to edit `config.json`.
On macOS it lives under
`~/Library/Application Support/Tern/plugin-data/ai-limits/`.

With no `accounts` field, AI Limits looks for `CLAUDE_CONFIG_DIR` or
`~/.claude`, `CODEX_HOME` or `~/.codex`, `KIMI_CODE_HOME` or `~/.kimi-code`, and
`~/.gemini/antigravity-cli`. Existing profile directories appear as `Default`.
Remove the field to restore discovery, or use `"accounts": []` to show no
subscription accounts. `"accounts": {}` has the same effect because Tern
decodes empty arrays and objects alike.

To choose accounts yourself, list every login you want to see. This example
tracks a regular Claude Code login, a separate work profile, Codex, Google
Antigravity, and Kimi Code:

```json
{
  "accounts": [
    { "id": "claude", "vendor": "claude", "label": "Personal" },
    { "id": "claude-work", "vendor": "claude", "label": "Work", "config_dir": "~/.claude-work" },
    { "id": "codex", "vendor": "codex", "label": "Codex" },
    { "id": "google", "vendor": "antigravity", "label": "Google" },
    { "id": "kimi", "vendor": "kimi", "label": "Kimi" }
  ]
}
```

| Field | What to set |
| --- | --- |
| `id` | A unique name of 1–32 characters. Start with a lowercase letter; use only lowercase letters, digits and `-`. It also identifies the widget. |
| `vendor` | `claude`, `codex`, `antigravity` or `kimi`. |
| `label` | The name shown in Tern. Defaults to `id`; use 1–40 characters after trimming. |
| `config_dir` | Claude Code profile directory. Leave unset for a login you start with plain `claude`. |
| `codex_home` | Codex profile directory. Defaults to `CODEX_HOME` or `~/.codex`. |
| `codex_bin` | Optional path to the Codex executable. |
| `plan` | Optional display label override. It doesn't change your limits. |
| `fold_models` | For Antigravity, `false` shows the [Claude and GPT windows](#google-antigravity) unfolded. |
| `credits` | Optional [API spend report](api-credits.md#show-api-spend) for Claude and Codex accounts. |

Use an absolute path, `~`, or a path starting with `~/` for the profile
directories. `codex_bin` accepts an absolute path or one starting with `~/`.
AI Limits tracks up to eight accounts and marks later entries as skipped.

The CLIs supply the plan label. If Claude Code returns `Max` without a
multiplier, the panel says Max. Check your subscription before setting an
override: `max-5x` shows Max (5×) and `max-20x` shows Ultra (formerly Max
20×). For Codex, `prolite`, `pro` and `promax` show Pro 100, Pro 200 and Pro
500. For Antigravity, `free`, `plus`, `pro` and `ultra` show Free, AI Plus,
AI Pro and AI Ultra. For Kimi, use the plan's name in lowercase, such as `pro`
or `allegretto`. A missing plan label doesn't prevent usage reads.

## Show more cards in a row

Overview puts two cards side by side. With more accounts, set `columns` to `3`
or `4`:

```json
{
  "columns": 3
}
```

The panel gets wider to match, up to the width of Tern's window. When that
isn't enough, fewer cards share a row. The change shows within a minute, or
when you press `r` in the panel.

## Change polling intervals

`intervals` sets the minimum time between automatic attempts. Set individual
values in seconds from 60 to 86400. These are the defaults:

```json
{
  "intervals": { "windows": 300, "costs": 1800, "balance": 300 }
}
```

`windows` is for subscription limits, `costs` for API spend, and `balance`
for OpenRouter. AI Limits checks which sources are due every minute. A new
Claude Code status line reading can update the widget before the `windows`
interval has elapsed.

If a setting isn't working, open **Details** in the panel to see the field
name and a hint. An unreadable, invalid, or oversized `config.json` (more
than 64 KiB) hides accounts until you fix it. It doesn't erase their readings.
