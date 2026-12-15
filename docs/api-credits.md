# API credit estimates and OpenRouter

[Back to AI Limits](../README.md)

You can use AI Limits for subscription limits without doing any of this.
These optional features need macOS Keychain and `/usr/bin/curl`.

## Estimate monthly API credits

Open **AI Limits: Edit settings** and add a `credits` field to the account
you want to track. For example, if you received $100 in API credits and your
cycle starts on the 10th:

```json
{
  "id": "claude",
  "vendor": "claude",
  "credits": { "grant_usd": 100, "cycle_day": 10 }
}
```

Set `grant_usd` to the amount you actually received (greater than 0 and at
most 100000). The first grant may be prorated. New Anthropic subscribers can
claim their credits after seven days. Set `cycle_day` to your monthly billing
day (1–31). The cycle starts at midnight UTC; if the month is shorter, it
starts on that month's last day.

[Store the provider's Admin API key](#store-api-keys). Use the default name
below or set `credits.admin_key` to a different Keychain key name. A custom
name must be 2–64 characters, start with an uppercase letter, and contain
only uppercase letters, digits and `_`.

AI Limits subtracts organization spend since the start of the cycle from
your grant and stops at zero. This is an estimate: costs can arrive late,
so the plugin may show more than you have left. Anthropic says costs usually
arrive within four hours but can take up to 24; OpenAI doesn't publish a lag
guarantee. Spending that your grant doesn't cover lowers the estimate, and
purchased credits aren't included.

## Show your OpenRouter balance

[Store an OpenRouter Management key](#store-api-keys) as
`AI_LIMITS_OPENROUTER_KEY`. A regular `OPENROUTER_API_KEY` won't work for this.
By default AI Limits shows setup instructions until it finds the key. Set
`"openrouter": false` to hide the section or `"openrouter": true` to flag a
missing key in **Details**.

The panel shows seven days of balance readings. After a day of readings it
can estimate how long the balance will last. It uses balance decreases,
ignoring top-ups, so a single large request can move the estimate.

## Store API keys

Use **AI Limits: Store API key…** from Tern's palette and pick the key you
want to add. The terminal on your Mac runs `security` and asks for the key
twice. AI Limits reads it on the next refresh (press `r` to refresh now).
Don't put a key value in `config.json`.

| Key | Keychain account name under service `tern-ai-limits` |
| --- | --- |
| Anthropic Admin API key | `AI_LIMITS_ANTHROPIC_ADMIN_KEY`, or your `credits.admin_key` |
| OpenAI Admin API key | `AI_LIMITS_OPENAI_ADMIN_KEY`, or your `credits.admin_key` |
| OpenRouter Management key | `AI_LIMITS_OPENROUTER_KEY` |

You can also store a key directly; the `-w` flag with no value prompts for
it instead of putting it on the command line:

```sh
security add-generic-password -U -s tern-ai-limits -a AI_LIMITS_ANTHROPIC_ADMIN_KEY -w
```

### Use an existing Keychain item

Map the key name to its `service` in `config.json`. Add `account` if you
need to pick one of several items under the same service.

```json
{
  "keys": {
    "AI_LIMITS_ANTHROPIC_ADMIN_KEY": { "service": "api/anthropic-admin" }
  }
}
```

**Store API key…** skips names you've mapped; manage those items in Keychain.
**Details** names the source and shows a hint if the item is missing. This
includes a missing item mapped to `AI_LIMITS_OPENROUTER_KEY`, even if you
haven't set `openrouter`. If the mapping itself is invalid, AI Limits reports
it and looks under `tern-ai-limits` instead.

### Keychain prompts

macOS may prompt if another tool created the item. **Always Allow** permits
unattended reads. When `/usr/bin/security` creates the item with its default
access list, `/usr/bin/security` can also read it without prompting. Other
programs running as your user can invoke the same tool. Creating the item
with `-T ""` makes macOS prompt on every background read.

After a denial or timeout, automatic attempts for that source stop until you
press **Refresh**. See [Permissions & privacy](privacy.md) for what leaves
your Mac.
