# API spend and balances

[Back to AI Limits](../README.md)

You don't need API keys for subscription limits or the **View API balance**
links. The optional spend reports and OpenRouter balance use macOS Keychain
and `/usr/bin/curl`.

## Show API spend

Open **AI Limits: Edit settings** and add a `credits` field to the account
you want to track. For example, if your reporting cycle starts on the 10th:

```json
{
  "id": "claude",
  "vendor": "claude",
  "credits": { "cycle_day": 10 }
}
```

Set `cycle_day` to a day of the month (1–31). The cycle starts at midnight UTC;
if the month is shorter, it starts on that month's last day. You no longer
need `grant_usd`. Older configurations still work, and you can remove it.

[Store the provider's Admin API key](#store-api-keys). A regular API key
can't read costs; if the provider rejects the key, the card says so. Use the
default name below or set `credits.admin_key` to a different Keychain key
name. A custom name must be 2–64 characters, start with an uppercase letter,
and contain only uppercase letters, digits and `_`. Each provider needs a key
of its own; see [Keep each provider's key apart](#keep-each-providers-key-apart).

A mistake in `credits` stops only the spend report. The card shows an error,
**Details** names the field, and the account's subscription limits keep
updating.

The card and widget show the costs the provider has reported for the API
organization that owns the key, since the cycle began. Costs can arrive
late; see **Details** for when AI Limits last read them. Accounts may refer
to the same organization, so AI Limits doesn't add their amounts together.

The card in the panel also draws a bar for each day's cost. The current week's
bars sit under the usage lines, on the same time axis. Press Enter on a card to
see the last 31 days too. They take the place of the week's bars when there's
no weekly usage chart.

Hover anywhere above a day's bar for its date, its cost and how much of the
weekly limit went that day. Days are UTC, as the providers count them, and
today's bar can still grow. Gray bars are days before the current reporting
cycle, which the amount leaves out. A day with a net refund uses the warning
color, even before the cycle, and shows a minus sign on hover. There are no
bars while the card shows a last reading. After an update from a version
without them, they appear with the next cost read; press `r` to read now.

## Check remaining credits

⌘-click **View API balance** on the account card or widget. Select the
organization tied to your credits on the provider's billing page:

- **Anthropic:** [Billing → Promotional credits](https://platform.claude.com/spending/billing)
- **OpenAI:** [Billing → Credit grants](https://platform.openai.com/settings/organization/billing/credit-grants)

The providers' cost reports don't show how much credit is left. The spend
shown in Tern doesn't tell you how much has been deducted from a grant or
how much you'll owe.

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

### Keep each provider's key apart

AI Limits never sends a key to more than one provider, so each provider needs
its own key name and Keychain item:

- The default names belong to their providers: `AI_LIMITS_ANTHROPIC_ADMIN_KEY`
  to Anthropic, `AI_LIMITS_OPENAI_ADMIN_KEY` to OpenAI and
  `AI_LIMITS_OPENROUTER_KEY` to OpenRouter. So do their items under
  `tern-ai-limits` and any item you map them to.
- Two providers can't use the same key name, or two names that lead to the
  same item.
- A `keys` entry without `account` stands for any item of its service.
  Providers can share a service only when each entry sets a different
  `account`, so don't map a key to `tern-ai-limits` without one.

Names that differ only in case count as the same. Accounts of the same
provider can share a key. If two providers might get the same item, AI Limits
reads none of the keys involved, before any request. Each affected account's
spend shows the conflict. The OpenRouter balance turns off, with an entry
under **Details**, until you fix the settings.

### Keychain prompts

macOS may prompt if another tool created the item. **Always Allow** permits
unattended reads. When `/usr/bin/security` creates the item with its default
access list, `/usr/bin/security` can also read it without prompting. Other
programs running as your user can invoke the same tool. Creating the item
with `-T ""` makes macOS prompt on every background read.

After a denial or timeout, automatic attempts for that source stop until you
press **Refresh**. See [Permissions & privacy](privacy.md) for what leaves
your Mac.
