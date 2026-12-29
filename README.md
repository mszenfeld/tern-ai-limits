# AI Limits for Tern

See how much Claude Code, Codex, Google Antigravity or Kimi Code usage you
have left, when it resets, and whether you're on pace to run out. Open the
panel in [Tern](https://docs.stencil.so/tern) or keep a small gauge in your
widget bar.

## Get started

On the Mac that runs Tern, with `git` installed, run:

```sh
tern plugin install github.com/mszenfeld/tern-ai-limits
```

Open **AI Limits: Show limits** from Tern's palette (⌥⇧⌘U by default).
The panel runs in local sessions. AI Limits looks for your default profiles;
sign in to the provider CLI with your subscription first. You don't need an
API key to see subscription limits.

- **Claude Code:** AI Limits reads limits in the background, even when Claude Code is closed.
  The [optional status line](docs/setup.md#automatic-claude-code-updates) supplies updates as you work.
- **Codex:** Sign in with ChatGPT in the Codex CLI. AI Limits reads your
  limits automatically.
- **Google AI (Antigravity):** Install the Antigravity CLI and run `agy login`.
  AI Limits reads the limits of [each model group](docs/setup.md#google-antigravity).
  If you use Google AI Ultra in omp, the card also shows that
  [monthly allowance](docs/setup.md#google-ai-ultra-in-other-agents).
- **Kimi Code:** Install Kimi Code CLI and run `kimi login`. AI Limits reads your
  [five-hour and monthly limits](docs/setup.md#kimi-code).

Run **AI Limits: Add widgets to the widget bar** to keep an eye on your limits
without opening the panel. Each gauge shows the lowest percentage left for
that account. Hover for reset times, or click to open the panel.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/overview-dark.webp">
  <img src="docs/screenshots/overview.webp" alt="AI Limits in Tern: subscription limits and reset times, API spend by day, and the OpenRouter balance">
</picture>

*Sample data.*

## Setup and help

- [Update the plugin, set up automatic Claude updates, or add more accounts](docs/setup.md)
- [Use the widgets and panel, or troubleshoot a reading](docs/using-ai-limits.md)
- [See API spend and find your provider's balance](docs/api-credits.md)

## Permissions & privacy

AI Limits uses the provider CLIs for subscription limits, and omp for the
Google AI Ultra allowance in other agents. It doesn't read or change their
login files or tokens, and it has no telemetry. The optional API
features read keys from your macOS Keychain. See
[what the plugin reads, sends, and stores](docs/privacy.md).

[Report a problem](docs/using-ai-limits.md#report-a-problem) ·
[Development setup](CONTRIBUTING.md) · [MIT license](LICENSE)
