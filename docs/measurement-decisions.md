# YNAB measurement decisions

This file is YNAB's configuration record for the Propel Marketing Measurement Framework. It holds decisions D1–D14, the glossary, and the entity model. JOB-006 to JOB-009 build from it, and YNAB reviews this one page instead of each model.

Propel proposed everything below on 17 Dec 2026 (JOB-003). The proposal drew on the source audit (`docs/source-audit.md`), Engine's `ynab` context, and Prosper as a reference for consumer subscriptions. **Timo Dechau approved D1–D14, the glossary and the entity model on 25 Dec 2026.** These decisions apply from then, so the January 2027 work can start. YNAB reviews them later, against the first results (Timo, 25 Dec 2026). Any change goes into the table of changes at the end. Questions still open with YNAB are listed at the end and tracked in Engine's `ynab` context.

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

Decided by: Timo Dechau, 25 Dec 2026.

## D1: Conversion stages

| Stage (ordered) | Attribution target | Source of truth | Re-conversion (D10) |
|---|---|---|---|
| 29 Dec 2026 | D2, website events Jan–May 2025 | "cover the months before page views carried UTMs" → overlap with page views; JOB-006 counts each visit once | JOB-004's report: `[Amplitude] Page Viewed` starts on 1 Jan 2025 |
| `trial_started` | yes | `DIM_USERS.CREATED_AT` (account creation) | once per user |
| `subscription_started` | **yes, main target** | first paid `ACTIVATED_AT` per user, and each reactivation, in `SUBSCRIPTIONS` (`TYPE` paid or web) | again after a lapse |
| `subscription_renewed` | no, reporting only | web and Google: a new period on the same row; Apple: a new row that follows the previous period without a gap | every period |

- `subscription_started` counts web, Apple, and Google paid subscriptions. It doesn't count gift, group, or store-trial rows.
- **An Apple row is not a subscription start.** Apple writes one row per billing period, so most Apple rows are renewals. An Apple start is a user's first paid Apple row, or a row that follows a gap after the previous period ended. Since January 2026 a lapse can't always be seen (the Apple gap below), so Apple reactivations are undercounted. First starts are not affected.
- A trial converts when the paid start falls within **42 days** of the trial start. That is YNAB's agreed trial conversion window.
- **Subscription cancellations are not a conversion in v1.** Per-user Apple cancellations are missing (see the Apple gap below), and the targets are starts. Churn stays a reporting metric where it is recorded.
- A "qualified lead" stage (an early in-app score) waits on YNAB's activation decision. It is not in v1.

Decided by: Timo Dechau, 25 Dec 2026. YNAB reviews later: Jason Hill and Haley Cemper.

## D2: Journey activities

Included as activities (JOB-006), and outside the attribution spine unless a rule qualifies them:

- **Marketing visits: web page views that carry a source.** `[Amplitude] Page Viewed` holds its UTMs, click IDs and referrer as event properties: `utm_source`, `utm_medium`, `utm_campaign`, `utm_content`, `utm_term`, `gclid`, `fbclid`, `ttclid`, `referrer`, `referring_domain`. Over the 30 days to 18 Dec 2026, 31,373 of 694,181 page views had a UTM and 5,945 had a click ID. 183,471 had a referrer property, internal referrers included. 40% of page views have no user ID, so these include visitors before sign-up.
- **Sessions are built in dbt**, not loaded (Timo, 18 Dec 2026). A session starts at a page view with a source, by simple rules such as a new source or 30 minutes without activity. JOB-006 writes the rules.
- Referral redemptions (`FACT_REFERRALS`) and the self-reported source answer.
- Sign-up steps: `Clicked Sign Up`, `Clicked Create User Account`, `Completed Sign Up`, `Started Trial`. These tie anonymous web visits to the new account.
- Early onboarding milestones: `Created New Budget` and `Completed Onboarding Checklist`. These are the behaviours YNAB's proposed qualified-lead score would read. `Approved Transaction` is left out: it has 97 million events in 90 days, too many for one milestone. JOB-006 can derive the first approval later if the score needs it.
- Subscription events from the app: `Purchased Subscription`, `Canceled Subscription`, `Lapsed Apple Subscription`, `Changed Subscription Status`. They may fill the Apple gap per user (see below).

**`session_start` carries no source of its own.** It has no event properties. Its UTMs are user properties, which Amplitude copies onto every event a user sends, so they can't say which visit brought the user. YNAB's `"UTM Source"` user property held one value per user across all their session starts in the last 30 days (310,576 users with one value, 24 with two). App sign-ups still get their source from the first-touch UTMs in `DIM_USERS` and from the survey.

**YNAB's `EVENT_UTM_SOURCE` column has been empty since June 2025.** YNAB's model reads it from an event property `"UTM Source"`, which YNAB's own website events set: `Viewed Home`, `Viewed Pricing`, `Completed Sign Up` and a few landing pages. Sample days show it filled on 15 May 2025 and empty from 15 June 2025 on. The website most likely moved to Amplitude's own page-view tracking, the Tag Manager SDK JOB-002 found, which uses the `utm_*` keys above.

What JOB-004 loads from `STG_AMPLITUDE_EVENTS`:

- **`[Amplitude] Page Viewed` only where an event property holds a UTM or click ID, or the referring domain is not YNAB's own.** From `EVENT_PROPERTIES` it takes only `utm_source`, `utm_medium`, `utm_campaign`, `utm_content`, `utm_term`, `referring_domain`, `[Amplitude] Page Domain` and `[Amplitude] Page Path`. It never takes the full URL, the full referrer, or the page title. Click IDs load as flags (`has_gclid`, `has_fbclid`, `has_ttclid`), because no ad platform data links to them.
- **For January to May 2025, YNAB's website events** (`Viewed Home`, `Viewed Pricing`, `Viewed 34 Day Trial`, `Viewed Prospect Landing Page`) where `EVENT_UTM_SOURCE` is set. Filtered page views also exist from 1 Jan 2025 (JOB-004 report, 29 Dec 2026), so the two overlap for these five months: `Viewed Home` alone is 650,000–910,000 rows a month, against 280,000–540,000 filtered page views. JOB-006 counts one visit once, preferring the page view, and uses a website event only when no page view with a source falls in the same visit.
- **The 10 low-volume funnel events above,** in full: about 400,000 events a month.
- **No `session_start`, `session_end` or `[Amplitude] Application Installed`.** That drops about 20 million events a month.
- **History from 1 Jan 2025.** The longest lookback is 72 days (D6), and the Apple gap counts start in January 2025.
- **No advertising IDs.** YNAB has no attribution partner.
- **An email-like UTM value is set to null and counted.** It doesn't fail the load (Timo, 25 Dec 2026). Logs carry only the count. Page paths are masked to `:token` wherever a segment could identify a person.

Excluded, and why:

- **Email opens and clicks (Braze).** No Braze events have arrived since 2 May 2025. Email-tagged web visits still count through their UTMs. Email events come back only if YNAB names a current source.
- **Experiment exposures, transaction events, app opens, session starts and ends.** These are high-volume product signals that carry no source of their own.
- **Off-app activities** (live events, workshops, the book, the magazine, Typeform, support). Marketing wants them for a "true fan" view, but none is in Snowflake yet. They are added when YNAB names where each lives (open question to Haley and Reema).

Decided by: Timo Dechau, 25 Dec 2026, including touchpoint-level sources from page-view properties (JOB-003 open decision 5, option b). Reema Al-Zaben reviews the off-app activities when YNAB answers.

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

Decided by: Timo Dechau, 25 Dec 2026. YNAB reviews later: Haley Cemper.

## D6: Lookback windows

| Target | Window | Why |
|---|---|---|
| `trial_started` | 30 days | Web visits before sign-up. Most journeys start on the web |
| `subscription_started` | 30 days before the trial start, plus the trial up to 42 days | Credit stays with what brought the trial |

Decided by: Timo Dechau, 25 Dec 2026. YNAB reviews later: Jason Hill.

## D7: Synthetic touchpoint placement

The self-reported "how did you hear about us" answer (`DIM_USERS.SELF_REPORTED_SOURCE`) is placed **just before the trial start** it was collected with. This is the framework default. Before September 2025, YNAB deleted user data on cancellation, so older survey history is incomplete.

Decided by: Timo Dechau, 25 Dec 2026.

## D8: Re-attribution rules

- Adopt the standard library's in-app browser rule (Instagram, Facebook, TikTok) once user agents are confirmed in Amplitude.
- No TV rule in v1. Add live-event windows by geography once YNAB shares its 2027 event calendar.
- Clean up internal referrers: ynab.com and app.ynab.com don't count as a source.

Decided by: Timo Dechau, 25 Dec 2026.

## D9: Attribution rule chain (model `ynab_v1`)

For each target, the winning touchpoint is chosen in this order:

1. The first paid touchpoint in the window.
2. A referral redemption.
3. The survey answer, when it names a channel.
4. The first UTM-tagged non-paid touchpoint.
5. App store (organic) for app sign-ups with no other evidence.
6. Direct.

This order keeps YNAB's current model as a second model, `ynab_legacy` (gift → survey → UTM → store → organic → unattributed), so both run side by side. Paid comes first because 2027 spend decisions need it. YNAB's current model favours word of mouth.

Decided by: Timo Dechau, 25 Dec 2026. YNAB reviews later: Jason Hill.

## D10–D14

- **D10, re-conversion:** as in the D1 table.
- **D11, attributability:** standard. A conversion is attributable when a non-fallback rule (steps 1–5) picks its winner. Apple conversions are not affected, because starts are recorded.
- **D12, cost grain:** ad platforms at campaign × day, from `GOOGLE_ADS_DAILY` and `FACEBOOK_ADS_DAILY`. Spend from January 2027 loads through JOB-010. Event, creator, and affiliate costs at channel × month, from an invoice sheet if YNAB provides one (open question).
- **D13, normalisation:** rules live in a dbt seed in this repo. Signal precedence is click ID > UTM > referrer > survey. Click IDs exist only as flags on page views. Visits are normalised from page-view UTMs and referrers, and users from their first-touch UTMs. Malformed or missing UTMs keep their raw value and map to `direct`.
- **D14, winner logic:** a single rule-based winner.

Decided by: Timo Dechau, 25 Dec 2026.

## Apple cancellation gap

**Since January 2026, a growing share of Apple subscriptions has no end date in YNAB's data, so they can never be seen to cancel.** By December 2026 this covers 76,288 of the 110,149 Apple paid subscriptions open at the start of the month, or 69%. The share has grown by about 6,000 subscriptions a month since January 2026. Apple accounts for 2.07 million of the 2.77 million subscriptions ever recorded, so this is most of YNAB's subscriber base.

How Apple subscriptions are recorded, from one counts-only run on 18 Dec 2026 (no row values read):

- **Apple rows in `SUBSCRIPTIONS` have never carried a cancellation**, not just since October 2025. Each Apple billing period is its own row: 21,000 to 35,000 Apple paid rows start each month and about as many reach their end date. A subscription that stops shows up only as a period that ends with no next row. No Apple row records a renewal on the same row.
- **Until December 2025, every open Apple row had an end date** (13 or fewer without one). From January 2026, new Apple rows arrive without `EXPIRES_AT` and with status 1. Today 93,001 Apple paid rows are in that state, and `DIM_USERS` shows 92,753 of those users as subscribed. Whether they still pay is unknown.
- **`BILLING_APPLE_SUBSCRIPTIONS` stopped in October 2025.** Its last rows were created on 15 Oct 2025. Even while it ran, it recorded only 300 to 530 cancellations a month. In September 2025, for example, it recorded 306 while Apple's own aggregate reported 21,222 `Cancel` events. Apple's `Cancel` means auto-renew was switched off, not that access ended.
- **Web and Google are complete.** Their rows stay open with no end date while they renew, and a cancellation sets both `CANCELED_AT` and `EXPIRES_AT`. Every month, recorded cancellations roughly match the periods that end.
- **Amplitude has a per-user lead.** The app sends `Lapsed Apple Subscription` (36,312 events in the last 90 days) and `Canceled Subscription` (40,343, on all four platforms). JOB-006 should check whether these fill the gap per user.

| Month | Apple paid, active at month start | of them with no end date | Share | Apple's own Cancel events (aggregate) | Web: periods ended / cancellations recorded | Google paid: periods ended / cancellations recorded |
|---|---:|---:|---:|---:|---:|---:|
| 2025-07 | 83,678 | 1 | 0% | not reported | 933 / 1,024 | 260 / 345 |
| 2025-08 | 87,639 | 1 | 0% | 9,853 | 930 / 1,130 | 259 / 399 |
| 2025-09 | 92,260 | 2 | 0% | 21,222 | 969 / 1,322 | 263 / 413 |
| 2025-10 | 98,620 | 3 | 0% | 19,742 | 1,077 / 1,324 | 275 / 464 |
| 2025-11 | 104,701 | 6 | 0% | 19,163 | 1,093 / 1,694 | 270 / 570 |
| 2025-12 | 109,618 | 13 | 0% | 17,751 | 2,332 / 3,442 | 712 / 1,132 |
| 2026-01 | 112,385 | 1,861 | 2% | 20,024 | 4,763 / 4,641 | 1,423 / 1,428 |
| 2026-02 | 111,423 | 7,039 | 6% | 23,914 | 6,173 / 3,403 | 1,574 / 1,219 |
| 2026-03 | 109,604 | 13,937 | 13% | 16,381 | 5,379 / 3,136 | 1,332 / 1,183 |
| 2026-04 | 109,336 | 19,274 | 18% | 16,236 | 4,504 / 3,256 | 1,463 / 1,279 |
| 2026-05 | 108,876 | 24,281 | 22% | 15,832 | 4,224 / 2,931 | 1,348 / 1,186 |
| 2026-06 | 109,273 | 29,252 | 27% | 16,312 | 4,156 / 3,627 | 1,304 / 1,164 |
| 2026-07 | 109,711 | 34,538 | 31% | 15,232 | 4,475 / 3,610 | 1,225 / 1,198 |
| 2026-08 | 110,415 | 40,740 | 37% | 16,225 | 4,662 / 3,893 | 1,338 / 1,241 |
| 2026-09 | 110,984 | 47,329 | 43% | 15,099 | 4,661 / 3,459 | 1,370 / 1,126 |
| 2026-10 | 112,148 | 54,951 | 49% | 13,249 | 4,686 / 3,651 | 1,350 / 1,053 |
| 2026-11 | 111,369 | 61,556 | 55% | 11,394 | 4,483 / 3,938 | 1,252 / 1,056 |
| 2026-12 (to 18 Dec) | 110,149 | 76,288 | 69% | 5,796 | 2,634 / 2,601 | 750 / 710 |

**Effect on these decisions:** trial and subscription starts are still recorded, so attribution to starts is unaffected. Apple churn, Apple active-subscriber counts and Apple renewals from January 2026 are unknown, and the share grows each month. Reporting flags them as unknown, not as zero.

**Recommendation for open decision 2:** keep (c), with no cancellations in the v1 conversions. Don't infer Apple churn from end dates, because most open Apple rows no longer have one. JOB-006 tests the Amplitude `Lapsed Apple Subscription` and `Canceled Subscription` events against Apple's monthly aggregate. If they match, they become the per-user Apple churn source. A warning test in JOB-006 tracks the no-end-date share, so we notice if YNAB fixes it.

Decided by: Timo asked for the gap to be sized and kept flagged (16 Dec 2026). Sized 18 Dec 2026. How to fill it is open decision 2 in JOB-003.

## Open with YNAB

These are tracked in Engine's `ynab` context. Each one settles a line above.

- Which conversion stages to model, and whether the trial window is 42 days (Jason): D1, D6.
- Which metric judges success: trials, subscriptions, blended CAC, or cost per true fan (Haley): D1.
- Which paid channels run from January 2027, and whether Fivetran resumes (Jason, Reema): D3, D12.
- Which off-app activities count, and where they live (Haley, Reema): D2.
- Whether Braze still sends, and where its events are (Reema): D2.
- Where per-user Apple subscription status lives since October 2025 (Jason): the Apple gap.
- Click IDs, `utm_content` and `utm_term`, and the HTTP referrer in Amplitude (Jason): D13.

## Sign-off

| Role | Name | Date |
|---|---|---|
| Propel lead | Timo Dechau | 25 Dec 2026 |
| YNAB marketing | Haley Cemper | after first results: success metric, D1, D3 |
| YNAB marketing data | Jason Hill | after first results: D1, D6, D9 |
| YNAB marketing operations | Reema Al-Zaben | after first results: D2 off-app activities, D12 |

## Changes after sign-off

| Date | Decision | Old → new | Reason |
|---|---|---|---|
