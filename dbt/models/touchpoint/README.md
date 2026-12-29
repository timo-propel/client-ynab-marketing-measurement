# Touchpoints

Every marketing touch on the way to a trial or subscription, its channel and initiative, and the portable touchpoint spine (JOB-008). Builds into `core`. Follows Prosper's `models/touchpoint/` layout, with Propel Data v2's rule and condition seeds.

| Model | Grain | Holds |
|---|---|---|
| `touchpoints` | one row per touch | the evidence as the source gave it: web sessions, first-touch UTMs, survey answers, referral redemptions |
| `touchpoint_classification` | one row per touchpoint | its channel (D3) and initiative from the rule seeds, with the deciding rule and the raw values |
| `touchpoint_spine` | one row per marketing or conversion touchpoint | contract `touchpoint-spine/1.0`: identity state, timestamp validity, provenance; conversions are `trial_started` and `subscription_started` (D1) |

## Channel rules

The rules are seeds in `dbt/seeds`, so changing a channel means editing a CSV that someone reviews, not SQL.

- `ref_channels`: the D3 taxonomy.
- `ref_channel_rules` and `ref_channel_rule_conditions`: a touchpoint takes the channel of the lowest-priority active rule of its rule set whose conditions all hold. Priorities are unique per rule set, so exactly one rule decides. Web rules check click IDs first, then UTMs, then the referrer (D13).
- **Unmatched evidence falls back to `direct`** (D13) with `channel_status = unmapped`, so `reporting.channel_mapping_monthly` still counts it as a gap.
- `ad_platform` on a rule names the `ad_spend_daily` platform (`google_ads`, `meta`) whose spend belongs to that rule's touchpoints. `tests/assert_spend_platforms_have_a_channel_rule.sql` fails when spend arrives from a platform no rule names.
- `ref_initiatives`: YNAB marketing's initiatives, matched on `utm_campaign` while they run. It holds one inactive placeholder until YNAB shares its initiative sheet.

The first rules are drafts from common UTM conventions and likely survey wording. They haven't seen YNAB's values yet; `channel_mapping_monthly` shows which values go unmapped once data lands.

## Known gaps

- **App installs have no source.** YNAB has no mobile attribution partner (JOB-002), so an app sign-up has a channel only through its first-touch UTMs, its survey answer, a referral, or an earlier web session that JOB-007 links to the user. `no_observed_touch_count` in `channel_mapping_monthly` sizes this per month and platform.
- **Anonymous web sessions** count towards a conversion only once identity resolution (JOB-007) sets their `customer`.
