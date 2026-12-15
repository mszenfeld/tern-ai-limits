# Permissions & privacy

[Back to AI Limits](../README.md)

AI Limits doesn't read or modify Claude Code or Codex login files, tokens, or
Keychain items. It asks those CLIs for subscription data and stores the fields
it needs to display. There is no telemetry.

## Subscription usage

| Source | What AI Limits uses |
| --- | --- |
| Claude Code status line | The optional helper writes `ai-limits-status.json` in the Claude profile directory. The file is owner-only and contains the time, usage percentages, and reset times. It excludes session and project data. AI Limits reads only regular files up to 8 KiB. |
| Claude Code plan | `claude auth status` runs for the selected profile. AI Limits keeps only a recognized plan label, not the email, organization details, or raw output. It skips this lookup if you set `plan`. |
| Claude Code `/usage` | Used when you press Refresh or open the panel without a current reading. After checking the subscription login, AI Limits opens `/usage` in a private, empty directory under its plugin data folder. It disables user hooks, MCP servers, Remote Control startup and prompt history for that process. Claude Code handles authentication and the quota request. AI Limits parses terminal output in memory and keeps only the shared windows, reset times, read time, and recognized plan. |
| Codex | AI Limits starts `codex app-server --listen stdio://` with the selected `CODEX_HOME`. It calls `account/read` without asking for a token refresh, then `account/rateLimits/read` for a ChatGPT login. Codex handles authentication and its network requests. AI Limits does not keep account identifiers or emails from the replies, start a thread, or make model requests. |

To stop automatic Claude Code collection, remove the helper from your status
line and delete `ai-limits-status.json` from the profile directory.

## Optional API features

AI Limits reads only the keys it needs from the `tern-ai-limits` Keychain
service or the explicit items configured in `config.json` under `keys`.
It uses `/usr/bin/security find-generic-password` with `-w`. **Store API key…**
opens a terminal where `security` asks for the key. See
[API keys and Keychain prompts](api-credits.md#store-api-keys) before enabling
these features. **View API balance** opens the provider's billing page in a
browser. AI Limits doesn't read your browser session or send the page your
stored API key.

| GET endpoint | What it sends and reads |
| --- | --- |
| `https://api.anthropic.com/v1/organizations/analytics/cost` | Anthropic Admin key in `x-api-key`; organization costs since the cycle began. |
| `https://api.openai.com/v1/organization/costs` | OpenAI Admin key as Bearer authorization; organization costs since the cycle began. |
| `https://openrouter.ai/api/v1/credits` | OpenRouter Management key as Bearer authorization; credits minus usage. |

Requests run through `/usr/bin/curl -q --config -`. The URL and headers go to
curl on stdin, so credentials don't appear in process arguments. `-q` skips
the user's `.curlrc`. Requests allow HTTPS only, refuse keys that contain
control characters, and never follow redirects. They have a time limit and
stop downloads at 1 MiB. The user agent is `tern-ai-limits/0.1.0`. AI Limits
uses curl instead of `tern.fetch` because `tern.fetch` follows redirects and
would forward `x-api-key`.

## What stays on disk

The plugin's `kv.json` holds its `cache` and `history` entries. The cache
holds display data: usage and balances, names and labels, states, times, and
key names. It doesn't hold tokens, key values, credential paths, or raw
responses. A digest separates readings for different profile directories or
Keychain items. Upgrades from versions that handled CLI logins directly drop
old subscription readings and keep optional API readings if the digests match.

Chart history keeps the main window's kind, model, reset time and length,
plus time and usage samples. It stores one reading per two-hour slot (up to
85 for a week). Subscription readings expire one window length after the
reset. OpenRouter samples keep time and balance, one per two-hour slot, and
expire after a week. Logs use fixed messages instead of raw exceptions.
