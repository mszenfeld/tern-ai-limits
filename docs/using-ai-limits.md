# Use AI Limits

[Back to AI Limits](../README.md)

## Widgets

Run **AI Limits: Add widgets to the widget bar** from Tern's palette to add
any missing widgets. To place them yourself, use **Edit widgets…** and look
for `ai-limits/<account id>`. The default is a ring; choose `bar` or `text` if
you prefer.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="screenshots/widget-hover-dark.webp">
  <img src="screenshots/widget-hover.webp" width="330" alt="Claude Code widget hover card with usage percentages, reset times, and a Refresh button">
</picture>

*Sample data.*

Hover over the widget to see which limit is tightest, when each window resets,
and when that account was last read. Press **Refresh** there to check that
account, or click the widget to open the panel.

## Panel

Open **AI Limits: Show limits** or press ⌥⇧⌘U (Ctrl+Alt+Shift+M elsewhere).
In **Overview**, the tick on a usage bar shows where you'd be at an even pace.
Open **Reset details** to see how much you might have left in the other
windows at the next reset. `Runs out in ~…` and `~…% left at reset` use your
average pace since the window opened. They appear once you've used some of the
limit and at least a tenth of the window has passed.

The usage chart tracks the weekly window, or your longest window if there's
no weekly limit. It starts with the first reading AI Limits took and connects
readings across time Tern wasn't running.

In **Details**, pick a source to see its state, when AI Limits last tried to
read it, and when the next check is due. If there's a problem, the selected
source shows a hint. The tab's count shows how many sources need attention.

| Key | Action |
| --- | --- |
| `r` | Refresh all accounts and enabled sources. |
| Tab / ⇧Tab or `[` / `]` | Switch between Overview and Details. |
| ← ↑ / → ↓ | Move between account cards in Overview. |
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

- **Claude shows a last reading.** A Claude reading stops counting as current
  after five minutes or at its reported reset, whichever comes first. Click
  **Refresh** for an immediate `/usage` reading, or let Claude Code write a
  new [status line reading](setup.md#automatic-claude-code-updates). If Claude
  Code stops supplying usage, the helper leaves the last snapshot untouched.
- **Claude says `no session`.** Claude Code reported a weekly limit but no
  five-hour limit.
- **Codex doesn't show limits.** Check that the CLI is signed in with ChatGPT
  and that Tern can find it. See [Codex setup](setup.md#codex) for custom
  profiles and executable paths.
- **A refresh failed.** Check **Details** for the failure and next step. AI
  Limits keeps the last successful reading as historical data; a slow or
  failing source doesn't hide the others. Manual attempts for the same source
  are at least 30 seconds apart. A status line poll doesn't delay a manual
  Claude `/usage` check.

If you're still stuck, [open an issue](https://github.com/mszenfeld/tern-ai-limits/issues/new)
with your macOS, Tern, and provider CLI versions and the first step that failed.
Leave out keys, tokens and full configuration files. Hide any account names
in screenshots that you don't want to share.
