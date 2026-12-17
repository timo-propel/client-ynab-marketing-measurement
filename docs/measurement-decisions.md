# YNAB measurement decisions

This file is YNAB's configuration record for the Propel Marketing Measurement Framework. It holds decisions D1–D14, the glossary, and the entity model. JOB-006 to JOB-009 build from it, and YNAB reviews this one page instead of each model.

Everything below was **proposed by Propel on 17 Dec 2026 (JOB-003)** from the source audit (`docs/source-audit.md`), Engine's `ynab` context, and Prosper as a reference for consumer subscriptions. A decision counts only once the person named in its line approves it. Their name and the date then replace "proposed". Questions still open with YNAB are listed at the end and tracked in Engine's `ynab` context.

## Who decides

| Person | Side | Decides here |
|---|---|---|
| Timo Dechau | Propel, owner | Every decision below. Final say on modelling choices (D4–D14) |
| Haley Cemper | YNAB, Head of Marketing | Success metric, channel taxonomy (D3), which conversions marketing is judged on (D1) |
| Jason Hill | YNAB, marketing data lead | Conversion stages and windows (D1, D6), sources of truth, data questions. Out most of January 2027 |
| Reema Al-Zaben | YNAB, Marketing Operations | Paid channels and spend for 2027, journey activities (D2, D12). Point person in January 2027 |

## Glossary

Each term is defined in YNAB's own words, with its source of truth in YNAB's Snowflake. Table names are the loads approved in JOB-002.

| Term | Meaning at YNAB | Source of truth |
|---|---|---|
| User | A person with a YNAB account, on any platform. Deleted accounts stay users for measurement. | `ANALYTICS_CORE.DIM_USERS`, one row per `USER_ID`, deleted users included |
| Trial | The free period (about 34 days) every new account starts with. A trial start is account creation. | `DIM_USERS.CREATED_AT` and `IS_TRIAL`. Store trials are also rows in `ARTIE.PUBLIC.SUBSCRIPTIONS` with `TYPE = 'trial'` |
| Subscriber | A user with an active paid subscription on web (Recurly), Apple, or Google. Gift and group subscriptions count as subscribers but not as paid conversions (D1). | `ARTIE.PUBLIC.SUBSCRIPTIONS` (`SOURCE`, `TYPE`, `ACTIVATED_AT`, `EXPIRES_AT`), `DIM_USERS.IS_SUBSCRIBED` |
| Conversion | A funnel step that attribution credits to marketing: trial start and paid subscription start (D1). Reactivations count as new subscribers (YNAB KPI definition). | `act_user__trial_started` and `act_user__subscription_started` (JOB-006), built from the rows above |
| Active user | YNAB's CUR: active today compared with active in the last 7 days. It is a reporting breakdown, not a conversion. | Amplitude events, `STG_AMPLITUDE_EVENTS`. `DIM_USERS.LAST_ACTIVITY_AT` for the latest activity |
| Channel | A group of marketing activity that behaves the same way, such as paid search or referral (D3). A channel is not a platform. | Mapping rules in the `ref_channel_rules` seed (JOB-008) over UTMs, survey answers, and referrals |
| Campaign | A named ad-platform campaign, which belongs to exactly one channel. | `AGG_DAILY_PAID_AD_CAMPAIGNS`, `GOOGLE_ADS_DAILY`, `FACEBOOK_ADS_DAILY`, and `INITIAL_UTM_CAMPAIGN` where set |
| Initiative | YNAB marketing's planning unit: a time-bound mix of channels, campaigns, and assets aimed at one goal, such as a live-event series. 2027 plans are built around geo- and time-bound live events. | Initiative sheet kept by YNAB marketing (JOB-008). Its name and format wait on the discovery call |

## Entity model (D4, D5)

- **Person: YNAB user.** Identified by the YNAB user ID (`app_user_id`), which is YNAB's core identifier (Engine `decision/identity-scope`). Amplitude IDs and device IDs link events to a user. Subscription IDs link billing rows. All of these are hashed before they reach analytics.
- **Pre-signup visitor.** An anonymous Amplitude device or Amplitude ID with web or app events before an account exists. Its touchpoints are kept even without an account, because cost attribution needs them. When Amplitude merges the ID into a user (`MERGE_IDS_211694`), the visitor's touchpoints join that user (JOB-007). Visitors that never sign up stay anonymous persons.
- **No account entity in v1.** YNAB sells to individuals. Family groups (`FAMILY_ID`) and shared budgets exist, but marketing doesn't report on them, so D5's account pooling doesn't apply. `family_id` is loaded hashed, so a household entity can be added later without a reload.
- **No opportunity entity.** YNAB has no sales stage.

Decided by: proposed, Timo.

## D1: Conversion stages

| Stage (ordered) | Attribution target | Source of truth | Re-conversion (D10) |
|---|---|---|---|
| `trial_started` | yes | `DIM_USERS.CREATED_AT` (account creation) | once per user |
| `subscription_started` | **yes, main target** | first paid `ACTIVATED_AT` per user, and each reactivation, in `SUBSCRIPTIONS` (`TYPE` paid or web) | again after a lapse |
| `subscription_renewed` | no, reporting only | a new paid period on an existing subscription | every period |

- `subscription_started` counts web, Apple, and Google paid subscriptions. It doesn't count gift, group, or store-trial rows.
- A trial converts when the paid start falls within **42 days** of the trial start. That is YNAB's agreed trial conversion window.
- **Subscription cancellations are not a conversion in v1.** Per-user Apple cancellations are missing (see the Apple gap below), and the targets are starts. Churn stays a reporting metric where it is recorded.
- A "qualified lead" stage (an early in-app score) waits on YNAB's activation decision. It is not in v1.

Decided by: proposed, Timo with Jason Hill and Haley Cemper. This settles Engine's question "Which conversion stages do we model…".

## D2: Journey activities

Included as activities (JOB-006), and outside the attribution spine unless a rule qualifies them:

- Web and app sessions with event-level UTMs (`STG_AMPLITUDE_EVENTS`). These are the session-start touchpoints.
- Referral redemptions (`FACT_REFERRALS`) and the self-reported source answer.
- Early onboarding milestones: budget created and first transaction approved. These are the behaviours YNAB's proposed qualified-lead score would read. Their exact event names are fixed in JOB-006 from the top event types.

What JOB-004 loads from `STG_AMPLITUDE_EVENTS` for these:

- **Event types:** the session start, every event type that carries an event-level UTM, and the two onboarding milestones. The exact `event_type` names come from the same counts-only run as the Apple gap (names and counts only), and are listed here once Timo approves D2.
- **History from 1 Jan 2025.** The longest lookback is 72 days (D6), and the Apple gap counts start in January 2025.
- **No advertising IDs and no nested properties in v1.** YNAB has no attribution partner and captures no click IDs. The in-app browser rule (D8) would need the user agent from a nested property, so it waits until that rule is approved.

Excluded, and why:

- **Email opens and clicks (Braze).** No Braze events have arrived since 2 May 2025. Email-tagged web sessions still count through their UTMs. Email events come back only if YNAB names a current source.
- **Experiment exposures, transaction events, app opens.** These are high-volume product signals with no marketing intent.
- **Off-app activities** (live events, workshops, the book, the magazine, Typeform, support). Marketing wants them for a "true fan" view, but none is in Snowflake yet. They are added when YNAB names where each lives (open question to Haley and Reema).

Decided by: proposed, Timo with Reema Al-Zaben.

## D3: Channel taxonomy

The taxonomy groups channels by behaviour. Paid search and paid social are included even though their spend is paused. YNAB paused both on purpose and restarts paid ads "quite significantly" in January 2027 (Timo, 16 Dec 2026).

| Key | Label | Category | Evidence today |
|---|---|---|---|
| `paid_search` | Paid search | paid | Google Ads spend to 19 Nov 2026, UTMs |
| `paid_social` | Paid social | paid | Meta spend to 31 Dec 2025, UTMs |
| `paid_other` | Other paid media | paid | placeholder for 2027 platforms YNAB adds |
| `affiliate` | Affiliates (Impact) | partner | UTMs, survey |
| `creator` | Creators and influencers | partner | survey free text, UTMs |
| `referral_programme` | Gift and referral redemptions | referral | `FACT_REFERRALS` |
| `word_of_mouth` | Word of mouth | referral | survey |
| `live_events` | Live events and workshops | offline | survey; event lists once loaded |
| `press` | Press and podcasts | earned | survey, UTMs |
| `organic_social` | Organic social and community | organic | UTMs, survey |
| `organic_search` | Organic search | organic | UTMs, survey |
| `email` | Email and newsletter | owned | email UTMs |
| `app_store` | App stores (organic) | organic | signup source, survey |
| `direct` | Direct or unknown | direct | fallback |

The rules start from YNAB's `ANALYTICS.UTM_SOURCES` grouping and the survey's answer options. Every rule keeps the raw value next to the channel. Creators and affiliates are separate channels because Jason and Barbara expect affiliates to be undercounted when the two blur together.

Decided by: proposed, Timo with Haley Cemper.

## D6: Lookback windows

| Target | Window | Why |
|---|---|---|
| `trial_started` | 30 days | Web visits before sign-up. Most journeys start on the web |
| `subscription_started` | 30 days before the trial start, plus the trial up to 42 days | Credit stays with what brought the trial |

Decided by: proposed, Timo with Jason Hill.

## D7: Synthetic touchpoint placement

The self-reported "how did you hear about us" answer (`DIM_USERS.SELF_REPORTED_SOURCE`) is placed **just before the trial start** it was collected with. This is the framework default. Before September 2025, YNAB deleted user data on cancellation, so older survey history is incomplete.

Decided by: proposed, Timo.

## D8: Re-attribution rules

- Adopt the standard library's in-app browser rule (Instagram, Facebook, TikTok) once user agents are confirmed in Amplitude.
- No TV rule in v1. Add live-event windows by geography once YNAB shares its 2027 event calendar.
- Clean up internal referrers: ynab.com and app.ynab.com don't count as a source.

Decided by: proposed, Timo.

## D9: Attribution rule chain (model `ynab_v1`)

For each target, the winning touchpoint is chosen in this order:

1. The first paid touchpoint in the window.
2. A referral redemption.
3. The survey answer, when it names a channel.
4. The first UTM-tagged non-paid touchpoint.
5. App store (organic) for app sign-ups with no other evidence.
6. Direct.

This order keeps YNAB's current model as a second model, `ynab_legacy` (gift → survey → UTM → store → organic → unattributed), so both run side by side. Paid comes first because 2027 spend decisions need it. YNAB's current model favours word of mouth.

Decided by: proposed, Timo with Jason Hill.

## D10–D14

- **D10, re-conversion:** as in the D1 table.
- **D11, attributability:** standard. A conversion is attributable when a non-fallback rule (steps 1–5) picks its winner. Apple conversions are not affected, because starts are recorded.
- **D12, cost grain:** ad platforms at campaign × day, from `GOOGLE_ADS_DAILY` and `FACEBOOK_ADS_DAILY`. Spend from January 2027 loads through JOB-010. Event, creator, and affiliate costs at channel × month, from an invoice sheet if YNAB provides one (open question).
- **D13, normalisation:** rules live in a dbt seed in this repo. Signal precedence is click ID > UTM > referrer > survey. No click IDs are captured today. Malformed or missing UTMs keep their raw value and map to `direct`.
- **D14, winner logic:** a single rule-based winner.

Decided by: proposed, Timo.

## Apple cancellation gap

Since October 2025, Apple cancellations aren't recorded per user. Apple accounts for 2.07 million of the 2.77 million subscriptions ever recorded (about 75%). No Apple row in `SUBSCRIPTIONS` has `CANCELED_AT`. `BILLING_APPLE_SUBSCRIPTIONS` stops on 15 Oct 2025, and Apple's own event summary carries no user IDs.

**Effect on these decisions:** trial and subscription starts are unaffected, so attribution is too. Cancellations, churn, and Apple "active subscriber" counts after Oct 2025 are unknown or estimated. The gap stays flagged here and in reporting until YNAB closes it.

**Size per month:** waiting on one counts-only run in Snowflake (JOB-003). For each month from Jan 2025 to Dec 2026, by platform, the run counts:

- Apple subscriptions active at the start of the month
- subscriptions whose period ended with no cancellation recorded
- cancellations recorded
- renewals recorded

It sets these next to web and Google, and next to Apple's own aggregate cancellation events. The table goes here once Timo has run it.

Decided by: Timo asked for the gap to be sized and kept flagged (16 Dec 2026). How to fill it is open decision 2 in JOB-003.

## Open with YNAB

These are tracked in Engine's `ynab` context. Each one settles a line above.

- Which conversion stages to model, and whether the trial window is 42 days (Jason): D1, D6.
- Which metric judges success: trials, subscriptions, blended CAC, or cost per true fan (Haley): D1.
- Which paid channels run from January 2027, and whether Fivetran resumes (Jason, Reema): D3, D12.
- Which off-app activities count, and where they live (Haley, Reema): D2.
- Whether Braze still sends, and where its events are (Reema): D2.
- Where per-user Apple subscription status lives since October 2025 (Jason): the Apple gap.
- Click IDs, `utm_content` and `utm_term`, and the HTTP referrer in Amplitude (Jason): D13.

## Changes after sign-off

| Date | Decision | Old → new | Reason |
|---|---|---|---|
