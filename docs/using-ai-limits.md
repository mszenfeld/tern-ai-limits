# Use AI Limits

[Back to AI Limits](../README.md)

## Widgets

Run **AI Limits: Add widgets to the widget bar** from Tern's palette to add
any missing widgets. To place them yourself, use **Edit widgets…** and look
for `ai-limits/<account id>`. The default is a ring; choose `bar` or `text` if
you prefer.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="screenshots/widget-hover-dark.webp">
  <img src="screenshots/widget-hover.webp" width="330" alt="Claude Code widget hover card showing limits, API spend, a balance link, and Refresh">
</picture>

*Sample data.*

Hover over the widget to see which limit is tightest, when each window resets,
and when that account was last read. Press **Refresh** there to check that
account, or click the widget to open the panel. ⌘-click **View API balance**
to open the provider's billing page. If you've enabled [API spend](api-credits.md),
the widget and card also show your organization's reported costs.

## Panel

Open **AI Limits: Show limits** or press ⌥⇧⌘U (Ctrl+Alt+Shift+M elsewhere).
Pulsing dots mark limits that are being read. Any windows that still have
a current reading stay visible.
In **Overview**, the tick on a usage bar shows where you'd be at an even pace.
Open **Reset details** to see how much you might have left in the other
windows at the next reset. `Runs out in ~…` and `~…% left at reset` use your
average pace since the window opened. They appear once you've used some of the
limit and at least a tenth of the window has passed.

The usage chart tracks the weekly window, or your longest window if there's
no weekly limit. It starts with the first reading AI Limits took and connects
readings across time Tern wasn't running.

Hover over a weekly chart to see how much was left at that point and how much
of the limit went that day. Days are UTC, and a day's use is what the readings
rose by, so it can pass 100% when a limit resets early. A day says
`no readings` when AI Limits wasn't reading yet at its start. Use is kept for
31 days.

Overview shows two cards in a row. To fit three or four, set
[`columns`](setup.md#show-more-cards-in-a-row).

If you've enabled [API spend](api-credits.md#show-api-spend), the weekly chart
has a second section under its lines, with a bar for each day's reported costs.
Both sections share the time axis and the tooltip. Press Enter on a card to see
the last 31 days of costs as well. Hover over a day there to mark it on the
weekly chart.

In **Details**, pick a source to see its state, when AI Limits last tried to
read it, and when the next check is due. If there's a problem, the selected
source shows a hint. The tab's count shows how many sources need attention.

| Key | Action |
| --- | --- |
| `r` | Refresh all accounts and enabled sources. |
| Tab / ⇧Tab or `[` / `]` | Switch between Overview and Details. |
| ← ↑ → ↓ | Move to the card in that direction in Overview. If there's no card there, the selection stays put. |
| Enter | Open the selected card at full width. Use the arrows to switch cards or Esc to return to Overview. |
| `p` | Toggle all Reset details in Overview. |
| ↑ / ↓ | Choose a source in Details. |
| `q` or Esc outside the card preview | Close the panel. |

You can also click outside the panel or run **AI Limits: Show limits** again
to close it. To change the shortcut, bind `plugin.ai-limits.toggle` in Tern's
`settings.json`. For example:

```json
{
  "keybinds": {
    "cmd+alt+l": "plugin.ai-limits.toggle",
    "cmd+alt+shift+u": "unbind"
  }
}
```

Tern skips the default if another action already uses it. Tern 0.9.54 and
later use the old ⇧⌘U shortcut for **Peek next waiting**. To use it for this
panel instead, set `"cmd+shift+u": "plugin.ai-limits.toggle"` in `keybinds`.

## Troubleshoot a reading

- **Claude is waiting for a reading.** AI Limits checks accounts in the
  background and when you open the panel. The widget bar and Overview
  hide Claude percentages after five minutes or after the window resets.
  For updates while you work, set up the
  [status line helper](setup.md#automatic-claude-code-updates).
- **Claude says `no session`.** Claude Code reported a weekly limit but no
  five-hour limit.
- **The session percentage has no reset time.** Claude Code can show both
  percentages but only the weekly reset. AI Limits shows both readings and
  leaves the session reset and its forecast blank.
- **Codex doesn't show limits.** Check that the CLI is signed in with ChatGPT
  and that Tern can find it. See [Codex setup](setup.md#codex) for custom
  profiles and executable paths.
- **Antigravity doesn't show limits.** Run `agy usage` in a terminal. If it asks
  you to sign in, run `agy login`. See
  [Antigravity setup](setup.md#google-antigravity).
- **Third-party agents are missing from the Google card.** Run
  `omp usage --provider google-ai-ultra` in a terminal. If it shows the
  monthly allowance, press **Refresh**. See
  [Google AI Ultra in other agents](setup.md#google-ai-ultra-in-other-agents).
- **Kimi doesn't show limits.** Run `kimi login` if **Details** says you're not
  logged in. If the local server doesn't start, update Kimi Code CLI. See
  [Kimi Code setup](setup.md#kimi-code).
- **A refresh failed.** Check **Details** for the failure and next step.
  Claude timeouts can occur during the login check, while waiting for the
  prompt, or while reading `/usage`. AI Limits keeps the last successful
  reading but doesn't show it as current.
  A slow or failing source doesn't hide the others. Claude `/usage` attempts
  for the same account are at least 30 seconds apart; background attempts
  wait for the [windows interval](setup.md#change-polling-intervals).

## Report a problem

[Open an issue](https://github.com/mszenfeld/tern-ai-limits/issues/new) with:

- The `ai-limits` line from `tern plugin list`. For a Git install, include the
  commit printed at install time, or the `commit` field from
  `ai-limits/.tern-origin.json` inside `tern plugin dir`. For a linked checkout,
  include `git rev-parse HEAD` and say if it has local changes.
- Your macOS version, `tern --version` and the version of the affected provider
  CLI (`claude --version`, `codex --version`, `agy --version` or
  `kimi --version`).
- The first step that failed, what you expected and what you saw in
  **Details**, if available.

Leave out keys, tokens, private paths, full configuration files and raw
provider output. Hide account names and email addresses in any screenshots
or copied error messages.
