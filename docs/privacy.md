# Permissions & privacy

[Back to AI Limits](../README.md)

AI Limits doesn't read or modify Claude Code, Codex, Antigravity, Kimi Code or
omp login files, tokens, or Keychain items. It asks those CLIs for subscription
data and stores the fields it needs to display. AI Limits has no telemetry.

## Subscription usage

| Source | What AI Limits uses |
| --- | --- |
| Claude Code status line | The optional helper writes `ai-limits-status.json` in the Claude profile directory. The file is owner-only and contains the time, usage percentages, and reset times. It excludes session and project data. AI Limits reads only regular files up to 8 KiB. |
| Claude Code login and plan | `claude auth status` checks the selected profile before AI Limits shows a current reading, even if you set `plan`. When the CLI returns an email and optional organization ID, AI Limits keeps a local digest to detect a changed login. It does not keep those fields or the raw output. If the CLI confirms a login change, an older status-line snapshot is ignored. The status-line data itself does not identify the account. |
| Claude Code `/usage` | Used when you press Refresh, or when opening the panel or polling in the background if the profile has no current reading. Background attempts are limited per profile. After checking the subscription login, AI Limits opens `/usage` in a private, empty directory under its plugin data folder. It accepts Claude Code's folder-trust prompt for that directory; Claude Code can remember the choice. The probe disables user hooks, MCP servers, Remote Control startup and prompt history. Claude Code handles authentication and the quota request. AI Limits sends no model prompt, parses terminal output in memory, and keeps only the shared windows, reset times, read time, and recognized plan. |
| Codex | AI Limits starts `codex app-server --listen stdio://` with the selected `CODEX_HOME`. It calls `account/read` without asking for a token refresh, then `account/rateLimits/read` for a ChatGPT login. Codex handles authentication and its network requests. AI Limits does not keep account identifiers or emails from the replies, start a thread, or make model requests. |
| Google Antigravity | AI Limits runs `agy usage --json`, which answers without a model request. Antigravity CLI handles authentication and its network requests. AI Limits keeps the model group names, percentages and reset times. If the command fails, `agy login --status` tells whether you're signed in; AI Limits uses only its exit code. Both commands run with `--log-file /dev/null`, so polling doesn't fill the CLI's log folder. |
| Google AI Ultra in other agents | After each Antigravity reading, AI Limits runs `omp usage --history`, which prints the readings omp has recorded. When you press Refresh, it first runs `omp usage`, and omp asks Google for a new one. omp handles authentication and its network requests, and neither command makes a model request. Both run for the `google-ai-ultra` provider only, without omp extensions and with `--redact`, which masks the account's email and ID. AI Limits keeps the percentage, the reset time and the time of the reading. |
| Kimi Code | AI Limits starts `kimi web --port 0 --json`, asks it for `GET /api/v1/oauth/usage` and ends it, which takes a few seconds. The server listens on `127.0.0.1` only and accepts one random token, made for that run. The token can control Kimi Code on this machine, so AI Limits keeps it in memory, passes it to curl on stdin and bypasses any proxy. Kimi Code handles the subscription login and its network requests. No model is called. The run has scheduled tasks, automatic updates and Kimi's telemetry turned off. AI Limits keeps the percentages and reset times. It doesn't read the Extra Usage balance or the account's profile. |

To stop polling a Claude profile, remove it from [the accounts list](setup.md#choose-which-accounts-to-show).
To remove the status line helper or the plugin, see [Remove AI Limits](setup.md#remove-ai-limits).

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
| `https://api.anthropic.com/v1/organizations/analytics/cost` | Anthropic Admin key in `x-api-key`; organization costs per day for the last 31 days. |
| `https://api.openai.com/v1/organization/costs` | OpenAI Admin key as Bearer authorization; organization costs per day for the last 31 days. |
| `https://openrouter.ai/api/v1/credits` | OpenRouter Management key as Bearer authorization; credits minus usage. |

Requests run through `/usr/bin/curl -q --config -`. The URL and headers go to
curl on stdin, so credentials don't appear in process arguments. `-q` skips
the user's `.curlrc`. Requests allow HTTPS only, refuse keys that contain
control characters, and never follow redirects. The one exception to HTTPS is
Kimi Code's server on `127.0.0.1`. Requests have a time limit and
stop downloads at 1 MiB. The user agent uses the plugin version:
`tern-ai-limits/<version>`. AI Limits uses curl instead of `tern.fetch`
because `tern.fetch` follows redirects and would forward `x-api-key`.

## What stays on disk

The plugin's `kv.json` holds its `cache` and `history` entries. The cache
holds display data: usage and balances, API spend per day for the last 31
days, names and labels, states, times, and key names. It doesn't hold tokens,
key values, credential paths, or raw responses. Digests separate readings for
different profile directories, known Claude logins, and Keychain items. An
upgrade from a version that handled CLI login files directly clears the old
unbound readings.

Chart history keeps the main window's kind, model, reset time and length,
plus time and usage samples. It stores one reading per two-hour slot (up to
85 for a week). Subscription readings expire one window length after the
reset. For windows of two days or more, the percentage used on each day stays
for 31 days. OpenRouter samples keep time and balance, one per two-hour slot,
and expire after a week. Logs use fixed messages instead of raw exceptions.
