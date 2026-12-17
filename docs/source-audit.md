# YNAB Snowflake source audit

YNAB's Snowflake runs in **AWS `us-east-2` (Ohio)**. It holds what measurement needs for users, trials, subscriptions, app and web events, UTMs, and **Google Ads and Meta ad spend**. It holds **no mobile attribution partner data** (no AppsFlyer, Adjust or Branch) and no spend from other ad platforms. Spend ends on 31 Dec 2025 for Meta and 19 Nov 2026 for Google Ads because YNAB paused paid advertising on purpose. Paid ads restart in January 2027, significantly, so current spend has to be loaded again from then (Timo, 16 Dec 2026).

This audit (JOB-002) decides what JOB-004 loads, feeds JOB-003's measurement decisions, and sets JOB-010's scope. The facts come from one read-only metadata run on 15 Dec 2026: `CURRENT_REGION()`, `SHOW WAREHOUSES`, `SHOW DATABASES`, and each database's `INFORMATION_SCHEMA.TABLES` and `COLUMNS`. The test role read all 14 databases (8,406 tables and views, 80,913 columns) without an error. A second aggregate-only run the same day added `COUNT(*)`, first and last dates for 19 tables, and last-30-day event volumes. No row values were read.

## Account, region and warehouses

- **Cloud and region:** AWS `us-east-2` (`CURRENT_REGION()` = `AWS_US_EAST_2`). The closest Google Cloud region with everything the setup needs is `us-east4` (Northern Virginia). `us-east5` (Columbus, Ohio) is nearer, but it doesn't offer Cloud Scheduler, which the scheduled jobs use. Data crosses clouds either way.
- **Network:** Snowflake accepts logins only from YNAB's tailnet (error 390422 from anywhere else). The audit ran on the YNAB legacy runner through YNAB's Tailscale exit node.
- **Warehouses:** four, all X-Small: `COMPUTING` (multi-cluster 1–2, 60 s auto-suspend), Timo's contractor warehouse (1 cluster, 60 s), `SNOWFLAKE_LEARNING_WH` and `SYSTEM$STREAMLIT_NOTEBOOK_WH`. An X-Small warehouse suits JOB-004's recommended load method (connector, Arrow batches, daily windows). Backfilling the 13-billion-row event table on X-Small would be slow, so JOB-004 should bound that backfill.

## Where the data lives

| Database | What it is | Owner | Relevant |
|---|---|---|---|
| `ARTIE` | Replica of YNAB's app database (Artie CDC): users, subscriptions, budgets, transactions, referrals, promotions | `ACCOUNTADMIN` | users, subscriptions, referrals |
| `AMPLITUDE_DB` | Amplitude's native export: raw events and ID merges for two projects | `AMPLITUDE` | events, identity |
| `ANALYTICS` | YNAB's dbt project (role `TRANSFORMER`): staging, core, marketing and product models, plus developer schemas `DBT_*` | `TRANSFORMER` | modelled users, events, ad spend, attribution |
| `PC_FIVETRAN_DB` | Fivetran connectors: Google Ads, Facebook Ads, App Store Connect, Google Play, GA4, organic social, support tools | `LOADER_FIVETRAN` | ad spend, store data |
| `RECURLY_DB` | Recurly's data share (web billing) | share | web subscriptions and churn |
| `DEV` | AI experiments and payee enrichment work | `AI_DEV` | no |
| `GOV`, `STATIC`, `VANTA_READONLY`, `SNOWFLAKE`, `COST_MGMT_DB`, `SNOWFLAKE_LEARNING_DB`, `TC_POLICIES`, personal database | governance tags, static lookups, compliance, account usage, empty | various | no |

Every schema of every database is listed in the appendix.

## Tables relevant to measurement

Rows from `COUNT(*)` and dates from `MIN` and `MAX` of the named column, both on 15 Dec 2026. Grain comes from table comments and names. "Current" means the last date is 15 Dec 2026.

| Table | Rows | Date column | First | Last | Grain |
|---|---:|---|---|---|---|
| `ANALYTICS.ANALYTICS_CORE.DIM_USERS` | 9,268,761 | `CREATED_AT` | 2014-06-10 | current | one row per user, incl. deleted |
| `ARTIE.PUBLIC.USERS` | 2,659,059 | `CREATED_AT` | 2014-06-10 | current | one row per current user account |
| `ARTIE.PUBLIC.DELETED_USERS` | 8,224,427 | `CREATED_AT` | 2015-08-13 | current | one row per deleted user |
| `ARTIE.PUBLIC.SUBSCRIPTIONS` | 2,767,592 | `CREATED_AT` | 2015-10-30 | current | one row per subscription (web, Apple, Google, gift, group) |
| `ARTIE.PUBLIC.BILLING_APPLE_SUBSCRIPTIONS` | 659,126 | `CREATED_AT` | 2023-05-15 | **2025-10-15** | one row per Apple subscription |
| `RECURLY_DB.CLASSIC.SUBSCRIPTIONS` | 869,458 | `CREATED_AT` | 2015-09-25 | current | one row per Recurly subscription |
| `AMPLITUDE_DB.AMPLITUDE.EVENTS_211694` | 13,393,458,178 | `EVENT_TIME` | 1970 (outliers) | 2255 (outliers) | one row per event, main project |
| `AMPLITUDE_DB.AMPLITUDE.EVENTS_288306` | 226,621,447 | `EVENT_TIME` | 2020-04-28 | **2025-05-02** | one row per event, second project |
| `AMPLITUDE_DB.AMPLITUDE.MERGE_IDS_211694` | 18,360,860 | `MERGE_SERVER_TIME` | 2021-01-01 | current | one row per Amplitude ID merge |
| `ANALYTICS.ANALYTICS_STAGING.STG_AMPLITUDE_EVENTS` | 13,381,270,373 | `EVENT_TIME` | 1970 (outliers) | current | one row per event, flattened UTMs |
| `ANALYTICS.ANALYTICS_MARKETING.FACT_BRAZE_EVENTS` | 226,524,016 | `EVENT_TIME` | 2020-04-28 | **2025-05-02** | one row per Braze message event |
| `ANALYTICS.ANALYTICS_MARKETING.FACT_REFERRALS` | 195,224 | `RECORDED_AT` | 2017-05-16 | current | one row per referral |
| `ANALYTICS.ANALYTICS_INTERMEDIATE.INT_ACQUISITION_CHANNEL_SURVEY` | 315,879 | `LATEST_EVENT_TIME` | 2022-01-18 | **2025-04-08** | one row per user's latest survey answer |
| `ANALYTICS.ANALYTICS_MARKETING.AGG_DAILY_PAID_AD_CAMPAIGNS` | 7,096 | `DATE` | 2022-12-01 | **2026-11-19** | campaign × day, Google and Meta |
| `PC_FIVETRAN_DB.GOOGLE_AD.GOOGLE_ADS_DAILY` | 55,962 | `DATE` | 2004-08-25 | **2026-11-19** | campaign × day |
| `PC_FIVETRAN_DB.FACEBOOK_ADS.FACEBOOK_ADS_DAILY` | 4,194 | `DATE` | 2022-02-12 | **2026-01-07** | campaign × day |
| `PC_FIVETRAN_DB.APP_STORE_CONNECT_SUBSCRIBER_LEVEL_REVENUE.APPLE_SUBSCRIPTION_EVENT_SUMMARY` | 797,741 | `EVENT_DATE` | 2025-08-19 | current | day × subscription event × offer (aggregate) |
| `PC_FIVETRAN_DB.GOOGLE_PLAY.STATS_STORE_PERFORMANCE_TRAFFIC_SOURCE` | 5,288 | `DATE` | 2025-06-01 | 2026-12-08 | day × traffic source × UTM (aggregate) |
| `PC_FIVETRAN_DB.GOOGLE_ANALYTICS_4.DAILY_TRAFFIC_CONVERSIONS` | 2,234 | `DATE` | 2022-05-24 | **2026-03-11** | day × stream (aggregate) |

Bold dates are more than a week old. Both Amplitude event tables hold timestamps from 1970 to 2255, and one `ynab` subscription is dated 2123, so loads must filter dates to a sane window. `RECURLY_DB.CLASSIC.CHURNED_SUBSCRIPTIONS` (579,505 rows) and the other Google Ads tables were not ranged.

## How users, trials, subscriptions and cancellations are recorded

- **A user** is a row in `ARTIE.PUBLIC.USERS` (`ID`, `CREATED_AT`, `SIGNUP_SOURCE`). Deleted users move to `ARTIE.PUBLIC.DELETED_USERS`. YNAB's model `ANALYTICS_CORE.DIM_USERS` covers both, keyed by `USER_ID`, and adds the Amplitude ID, initial UTMs, signup source, self-reported source and YNAB's own `MARKETING_ATTRIBUTION_SOURCE`.
- **A trial start** is account creation: every new account starts a trial. `USERS.CREATED_AT` and `USERS.TRIAL_EXPIRES_ON`; `DIM_USERS.CREATED_AT` and `IS_TRIAL`. Web trials also appear in Recurly (`RECURLY_DB.CLASSIC.SUBSCRIPTIONS.TRIAL_STARTED_AT`). Apple trials appear as `IS_TRIAL_PERIOD` in `ARTIE.PUBLIC.BILLING_APPLE_SUBSCRIPTIONS` and as aggregate events in `APPLE_SUBSCRIPTION_EVENT_SUMMARY`.
- **A subscription start** is `ARTIE.PUBLIC.SUBSCRIPTIONS.ACTIVATED_AT`, one row per subscription with `USER_ID`, `PLAN_CODE`, `SOURCE` and `TYPE` across web, Apple and Google. `USERS.FIRST_SUBSCRIBED_AT` and `DIM_USERS.FIRST_SUBSCRIBED_AT` hold the first one per user.
- **A cancellation** is `ARTIE.PUBLIC.SUBSCRIPTIONS.CANCELED_AT` for web (`ynab`: 144,989 of 516,838 rows) and Google (paid: 45,140 of 76,973; trial: 62,750 of 69,059), with `EXPIRES_AT` for when access ends. Recurly adds `RECURLY_DB.CLASSIC.CHURNED_SUBSCRIPTIONS`, and YNAB's exit survey is in `ANALYTICS_PRODUCT.FACT_EXIT_SURVEY_RESPONSES`.
- **Apple cancellations aren't recorded per user since October 2025.** No Apple row in `SUBSCRIPTIONS` has `CANCELED_AT` (paid: 1,560,605 rows; trial: 508,837). `BILLING_APPLE_SUBSCRIPTIONS` has `CANCELED_AT` but stops on 15 Oct 2025. `APPLE_SUBSCRIPTION_EVENT_SUMMARY` has cancellations from 19 Aug 2025, but only as daily aggregates without user IDs. JOB-003 counts the gap per month (`docs/measurement-decisions.md`); if Apple churn per user is wanted, it would have to come from `EXPIRES_AT` with no renewal, which JOB-006 builds only if JOB-003 decides so.
- **Subscriptions by source** (all time): Apple paid 1,560,605, web (`ynab`) 516,838, Apple trial 508,837, Google paid 76,973, Google trial 69,059, older Apple rows without a type 25,343, gift 5,245, group 4,692.

## App and web event streams

- **Amplitude, main project (211694):** about **19 million events per day** over the last 30 days (15 Nov–15 Dec 2026): iOS 10.43 million, Web 4.27 million, Android 3.81 million, no platform 0.50 million. That's 589 million events in 31 days. The most frequent are experiment exposures and assignments, transaction events, app opens and session starts and ends. YNAB's `STG_AMPLITUDE_EVENTS` flattens the project and adds event-level UTM source and medium and experiment fields.
- **Amplitude, second project (288306), and Braze:** both hold about 226.6 million events from 28 Apr 2020 to 2 May 2025, and project 288306 never sets a platform. So 288306 is most likely Braze's message events (sends, opens, clicks) sent into Amplitude, which `FACT_BRAZE_EVENTS` models. **Neither has had an event since May 2025.** YNAB confirms whether messaging data moved elsewhere.
- **App audit log:** `ARTIE.PUBLIC.USER_ACTIVITY_AUDITS`, 55.7 million rows (not ranged).
- **GA4:** only a daily aggregate (users, sessions, trial signups per stream), and it stops on 11 Mar 2026. No GA4 event export.

## Can web visitors be linked to YNAB users?

**Yes, through Amplitude.** Over the last 30 days, 2.79 million events had no user ID, about 0.5% of all events. The largest anonymous group is Web events from Amplitude's Google Tag Manager SDK (`amplitude-ts-gtm`: 854,095 events from 156,837 devices), which suggests YNAB's marketing website sends events through Tag Manager. Web `amplitude-ts` adds 201,064 events from 181,826 devices. These anonymous events carry device IDs, and `MERGE_IDS_211694` (current) records when anonymous Amplitude IDs merge into a known user. `DIM_USERS` already holds each user's Amplitude ID and initial UTMs. These counts don't measure the match rate: what share of new users have pre-signup web events. JOB-007 measures it. GA4 can't link anyone, since only aggregates are in Snowflake.

## Marketing data

- **UTMs:** first-touch `INITIAL_UTM_SOURCE`, `_MEDIUM` and `_CAMPAIGN` per user (`DIM_USERS`, from Amplitude user properties). Of the 785,225 users created in the last year, 650,075 have a UTM source but only 7,718 have a UTM campaign, so campaign-level attribution from UTMs is mostly unavailable and event-level `EVENT_UTM_SOURCE` and `_MEDIUM` (`STG_AMPLITUDE_EVENTS`). No `utm_content` or `utm_term`, and no click IDs on the user side. `ANALYTICS.ANALYTICS.UTM_SOURCES` maps raw sources to YNAB's groups.
- **Referrers:** no HTTP referrer column exists. The referral programme is in `FACT_REFERRALS` (referrer and referee user IDs) and `ARTIE.PUBLIC.USERS.REFERRAL_CODE`.
- **Self-reported source:** `DIM_USERS.SELF_REPORTED_SOURCE`, filled for 695,266 of last year's 785,225 users. The older acquisition survey model (`INT_ACQUISITION_CHANNEL_SURVEY`, 315,879 answers) stops on 8 Apr 2025.
- **YNAB's own attribution:** `DIM_USERS.MARKETING_ATTRIBUTION_SOURCE`, one value per user, filled for all 785,225 of last year's users. Signup sources are web (2,854,134 users), iOS (2,557,003), Android (1,450,720), YNAB 4 (8,506) and none (2,398,398).
- **Attribution partners:** none. No AppsFlyer, Adjust or Branch database, schema or table exists. The raw Amplitude events carry `IDFA`, `ADID`, `AMPLITUDE_ATTRIBUTION_IDS` and `IS_ATTRIBUTION_EVENT`, so some attribution data reaches Amplitude.
- **Ad spend:** **Google Ads and Meta are in Snowflake**, loaded by Fivetran. Google Ads has 63 tables down to keyword, search term and click (`GOOGLE_ADS_DAILY`: spend as `COST_MICROS` per campaign and day). Facebook Ads has 11 tables (`FACEBOOK_ADS_DAILY`: `SPEND` per campaign and day). YNAB's model `AGG_DAILY_PAID_AD_CAMPAIGNS` combines them with `AD_PLATFORM`, `SPEND_USD`, clicks and platform-reported trial conversions. **Both end because YNAB paused paid advertising on purpose; it restarts in January 2027** (Timo, 16 Dec 2026). In the combined model, Meta (`facebook`, 2,773 rows) runs from 1 Dec 2022 to 31 Dec 2025 and Google (4,323 rows) from 25 Dec 2022 to 19 Nov 2026. Fivetran's `FACEBOOK_ADS_DAILY` ends on 7 Jan 2026 and `GOOGLE_ADS_DAILY` on 19 Nov 2026. The loads cover both the history and the spend from January onwards. Whether the Fivetran connectors pick up again when ads restart, and which other platforms come back, is for JOB-010. No other ad platform's spend is in Snowflake: no TikTok Ads, Apple Search Ads, Microsoft Ads, Reddit, Snapchat, YouTube paid, podcast or affiliate spend.
- **Store data:** App Store Connect subscriber-level revenue and subscription events, Google Play earnings, installs and store traffic by UTM; all aggregate or store-level, not linked to YNAB user IDs.

## What JOB-004 loads

Timo approved these eight loads on 16 Dec 2026.

Each has a draft field list in `pipelines/snowflake/field_lists/`, checked by `pipelines/snowflake/tests` against the column lists in `pipelines/snowflake/source_schemas.json`.

| Table | Field list | Why | Person IDs (hashed) |
|---|---|---|---|
| `ANALYTICS_CORE.DIM_USERS` | `dim_users.yml` | users, trial start, first subscription, initial UTMs, YNAB's attribution | user, Amplitude, device, subscription, family, support user |
| `ARTIE.PUBLIC.SUBSCRIPTIONS` | `subscriptions.yml` | subscription starts and cancellations on every platform | user, subscription |
| `ANALYTICS_STAGING.STG_AMPLITUDE_EVENTS` | `stg_amplitude_events.yml` | app and web events with event-level UTMs; event types limited by JOB-003 | user, Amplitude, device |
| `AMPLITUDE.MERGE_IDS_211694` | `amplitude_merge_ids.yml` | anonymous-to-known identity for JOB-007 | Amplitude IDs |
| `ANALYTICS_MARKETING.FACT_REFERRALS` | `fact_referrals.yml` | referral channel | referrer and referee user IDs |
| `ANALYTICS_MARKETING.AGG_DAILY_PAID_AD_CAMPAIGNS` | `agg_daily_paid_ad_campaigns.yml` | spend across platforms in one table | none |
| `GOOGLE_AD.GOOGLE_ADS_DAILY` | `google_ads_daily.yml` | Google Ads spend at source | none |
| `FACEBOOK_ADS.FACEBOOK_ADS_DAILY` | `facebook_ads_daily.yml` | Meta spend at source (ends 7 Jan 2026) | none |

Choices in the drafts that JOB-003 or Timo may change:

- **YNAB's dbt models over raw tables** for users and events, because they already resolve deleted users, Amplitude IDs and UTMs. The cost is a dependency on YNAB's dbt project. Subscriptions come raw from `ARTIE`, the app database table that YNAB's `STG_SUBSCRIPTIONS` view appears to build on; switching to that view is a small change if JOB-003 prefers its decoded `STATUS` and `PLATFORM`.
- **The staged events drop all nested JSON** (event, user and group properties) until JOB-003 names the properties it needs, which then get a per-path contract. The staged events also lack `IDFA` and `ADID`; if JOB-003 wants advertising IDs, load the raw `EVENTS_211694` with those hashed as `advertising_id`.
- **Dropped everywhere:** emails, names on cards, ZIP codes, payment and purchase tokens, receipts, IPs, city, and device carrier, model, brand and OS version. `ARTIE.PUBLIC.USERS` isn't proposed: it holds passwords, tokens and sign-in IPs, and `DIM_USERS` covers what measurement needs from it.
- **ID types** are `app_user_id`, `amplitude_id`, `device_id`, `subscription_id`, `family_id` and `support_user_id`. Amplitude IDs are `NUMBER` in events but `TEXT` in the merge table, so the hashing job must normalise them to the same string before hashing.
- **Numbers map to `NUMERIC`** for now; the audit didn't record precision and scale, so JOB-004 can narrow ID-like and count columns to `INT64`.

## Gaps

| Missing for measurement | Who could provide it |
|---|---|
| Mobile attribution partner data (installs and their ad source; AppsFlyer, Adjust or similar) | YNAB marketing: whether they use one at all, which one, and whether it can export to Snowflake or Propel reads its API |
| Spend on platforms other than Google Ads and Meta | YNAB marketing: the list of paid channels; then JOB-010 loads only those |
| Click IDs (GCLID, FBCLID) and `utm_content` / `utm_term` on users or events | YNAB engineering: capture them in Amplitude, or JOB-003 accepts campaign-level attribution |
| HTTP referrer for organic and referral traffic | YNAB engineering, via Amplitude's referrer properties if collected (check `USER_PROPERTIES` paths in JOB-003) |
| Per-user Apple cancellations since Oct 2025. Apple is about three quarters of all subscriptions ever (2.07 million of 2.77 million), so this gap is large; JOB-003 sizes it per month, and JOB-006 infers cancellations from expiry only if JOB-003 decides so | YNAB engineering: where Apple subscription status lives now, or App Store Server Notifications into Snowflake |
| Messaging events (Braze) since May 2025, if Braze still runs | YNAB marketing |
| Event-level GA4 data | YNAB: GA4's BigQuery export, if wanted |
| Confirmation that Amplitude project 288306 is the Braze feed | YNAB analytics team |

## Appendix: every database and schema the test role reads

Relevant schemas (Timo, 16 Dec 2026): those named for users, accounts, subscriptions, billing, events, marketing, attribution or ads are described above; the rest are listed here by name and size only.

Developer schemas (`DBT_*`) in `ANALYTICS` are YNAB analysts' dbt sandboxes and aren't sources.

### AMPLITUDE_DB

Standard database, owner `AMPLITUDE`, 6 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `AMPLITUDE` | 6 | 0 | 13,648,907,564 | 2026-12-15 |

### ANALYTICS

Standard database, owner `TRANSFORMER`, 2,197 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `ANALYTICS` | 60 | 44 | 8,304,462 | 2026-12-15 |
| `ANALYTICS_APPLE_STORE_SOURCE` | 1 | 0 | 249 | 2026-11-22 |
| `ANALYTICS_CORE` | 16 | 1 | 137,501,217 | 2026-12-15 |
| `ANALYTICS_DATA` | 4 | 0 | 266,722,514 | 2026-12-15 |
| `ANALYTICS_DBT_ARTIFACTS` | 16 | 5 | 801 | 2026-11-22 |
| `ANALYTICS_ENGINEERING` | 4 | 0 | 45,322 | 2026-12-15 |
| `ANALYTICS_ENGINEERING_LEADERSHIP` | 3 | 0 | 206,741 | 2026-12-15 |
| `ANALYTICS_EXPERIAN` | 1 | 0 | 3,728 | 2026-12-15 |
| `ANALYTICS_FINANCE` | 1 | 0 | 319 | 2026-12-15 |
| `ANALYTICS_INTERMEDIATE` | 94 | 14 | 3,261,545,034 | 2026-12-15 |
| `ANALYTICS_IN_DEVELOPMENT` | 27 | 0 | 634,654,670 | 2026-12-15 |
| `ANALYTICS_MARKETING` | 8 | 1 | 226,742,346 | 2026-12-15 |
| `ANALYTICS_PRODUCT` | 36 | 1 | 1,056,539,371 | 2026-12-15 |
| `ANALYTICS_PRODUCT_AMPLITUDE` | 2 | 0 | 58,029,073 | 2026-12-15 |
| `ANALYTICS_PRODUCT_RUBY` | 2 | 1 | 27,520 | 2026-12-15 |
| `ANALYTICS_SNAPSHOTS` | 16 | 0 | 1,303,488,523 | 2026-12-15 |
| `ANALYTICS_STAGING` | 64 | 264 | 15,684,732,003 | 2026-12-15 |
| `ANALYTICS_SUPPORT` | 26 | 0 | 68,311,411 | 2026-12-15 |
| `ANALYTICS_SUPPORT_AI` | 1 | 0 | 78,365 | 2026-12-15 |
| `DBT_BUFFY` | 31 | 0 | 431,529 | 2026-12-11 |
| `DBT_BUFFY_CORE` | 6 | 0 | 9,060,884 | 2026-12-11 |
| `DBT_BUFFY_ENGINEERING` | 11 | 1 | 44,468 | 2026-12-06 |
| `DBT_BUFFY_ENGINEERING_LEADERSHIP` | 2 | 0 | 143,825 | 2026-12-05 |
| `DBT_BUFFY_ENGINEERING_RESTRICTED` | 1 | 0 | 36,613 | 2026-11-22 |
| `DBT_BUFFY_INTERMEDIATE` | 18 | 0 | 76,002,586 | 2026-12-11 |
| `DBT_BUFFY_PRODUCT` | 14 | 1 | 34,030 | 2026-12-04 |
| `DBT_BUFFY_PRODUCT_AMPLITUDE` | 2 | 0 | 0 | 2026-12-10 |
| `DBT_BUFFY_STAGING` | 1 | 38 | 126,007,147 | 2026-11-28 |
| `DBT_EVA` | 73 | 57 | 915,443 | 2026-12-07 |
| `DBT_EVA_APPLE_STORE_SOURCE` | 1 | 0 | 249 | 2026-11-22 |
| `DBT_EVA_CORE` | 24 | 3 | 86,638,063 | 2026-11-23 |
| `DBT_EVA_DATA` | 3 | 0 | 159,629,701 | 2026-11-22 |
| `DBT_EVA_ENGINEERING` | 8 | 1 | 80,996 | 2026-11-22 |
| `DBT_EVA_ENGINEERING_LEADERSHIP` | 1 | 0 | 37,781 | 2026-11-22 |
| `DBT_EVA_EXPERIAN` | 1 | 0 | 3,728 | 2026-11-22 |
| `DBT_EVA_FINANCE` | 2 | 0 | 293 | 2026-11-22 |
| `DBT_EVA_INTERMEDIATE` | 153 | 14 | 186,026,791 | 2026-12-12 |
| `DBT_EVA_IN_DEVELOPMENT` | 30 | 0 | 85,625,036 | 2026-11-22 |
| `DBT_EVA_MARKETING` | 24 | 2 | 1,061,163 | 2026-12-07 |
| `DBT_EVA_PRODUCT` | 60 | 0 | 58,618,314 | 2026-12-10 |
| `DBT_EVA_PRODUCT_RUBY` | 2 | 0 | 27,213 | 2026-12-11 |
| `DBT_EVA_SNAPSHOTS` | 18 | 0 | 45,946,896 | 2026-11-22 |
| `DBT_EVA_STAGING` | 62 | 321 | 1,359,807,447 | 2026-11-22 |
| `DBT_EVA_SUPPORT` | 41 | 0 | 56,472,608 | 2026-12-06 |
| `DBT_EVA_SUPPORT_AI` | 1 | 0 | 74,572 | 2026-11-22 |
| `DBT_EVA_WELLNESS_SALES` | 2 | 0 | 748 | 2026-11-22 |
| `DBT_JASON` | 30 | 0 | 111,914 | 2026-12-15 |
| `DBT_JASON_CORE` | 12 | 1 | 48,550,415 | 2026-11-22 |
| `DBT_JASON_DATA` | 3 | 0 | 46,469,224 | 2026-11-22 |
| `DBT_JASON_DBT_TEST__AUDIT` | 9 | 0 | 2 | 2026-11-22 |
| `DBT_JASON_EXPERIAN` | 1 | 0 | 3,728 | 2026-11-22 |
| `DBT_JASON_INTERMEDIATE` | 59 | 0 | 233,210,847 | 2026-12-15 |
| `DBT_JASON_IN_DEVELOPMENT` | 9 | 0 | 8,347 | 2026-11-22 |
| `DBT_JASON_MARKETING` | 14 | 0 | 714,675 | 2026-11-22 |
| `DBT_JASON_PRODUCT` | 26 | 0 | 13,963,114 | 2026-11-23 |
| `DBT_JASON_PRODUCT_AMPLITUDE` | 1 | 0 | 483,778 | 2026-11-23 |
| `DBT_JASON_SNAPSHOTS` | 17 | 0 | 5,280,961 | 2026-11-22 |
| `DBT_JASON_STAGING` | 26 | 142 | 108,819,037 | 2026-11-23 |
| `DBT_JASON_SUPPORT` | 14 | 0 | 31,420,233 | 2026-11-22 |
| `DBT_JASON_WELLNESS_SALES` | 1 | 0 | 484 | 2026-11-22 |
| `DBT_SCOTT` | 5 | 0 | 33,161 | 2026-11-22 |
| `DBT_SCOTT_CORE` | 1 | 0 | 1,290,153 | 2026-11-22 |
| `DBT_SCOTT_ENGINEERING_EVERGREEN` | 1 | 0 | 10,751 | 2026-11-22 |
| `DBT_SCOTT_INTERMEDIATE` | 24 | 1 | 754,762,453 | 2026-11-23 |
| `DBT_SCOTT_IN_DEVELOPMENT` | 1 | 0 | 11,667 | 2026-11-22 |
| `DBT_SCOTT_PRODUCT` | 12 | 0 | 2,179,412 | 2026-11-24 |
| `DBT_SCOTT_PRODUCT_RUBY` | 2 | 0 | 27,059 | 2026-12-11 |
| `DBT_SCOTT_STAGING` | 0 | 32 | 0 | 2026-08-26 |
| `DBT_SCOTT_SUPPORT` | 2 | 0 | 68,047 | 2026-11-22 |
| `DBT_TIMO` | 1 | 0 | 1 | 2026-11-29 |
| `DBT_TIMO_PR1062_INTERMEDIATE` | 5 | 0 | 5,677,596 | 2026-11-29 |
| `DBT_TIMO_PR1062_STAGING` | 0 | 1 | 0 | 2026-10-30 |
| `DBT_TIMO_PR1062_SUPPORT` | 1 | 0 | 1,080,322 | 2026-11-29 |

### ARTIE

Standard database, owner `ACCOUNTADMIN`, 128 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `PUBLIC` | 128 | 0 | 17,009,850,560 | 2026-12-15 |

### COST_MGMT_DB

Standard database, owner `ACCOUNTADMIN`, 0 tables and views.


### DEV

Standard database, owner `AI_DEV`, 5,125 tables and views.

69 schemas of AI experiments, payee enrichment branches and exports; not relevant to measurement, listed by name only: `AI_EXPERIMENTS_PLAYGROUND`, `AI_EXP_KEPT`, `AI_EXP_TRASH`, `AI_EXP_WORK`, `AI_LLM_TESTING_DATA`, `AMPLITUDE_TESTING`, `BECKY`, `BRANCH_PAYEES_FIX_CATEGORIZATION_EVAL_ERROR_HANDLING_81`, `BRANCH_PAYEES_TAYTAY_FIX_BOOTSRAP_VARIABLE_80`, `BRANCH_PAYEES_YPC_CATEGORIZATION_PIPELINE_77`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_CATEGORIZE_WITH_SONNET_5_5_128`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_CONSOLIDATE_SNOWFLAKE_TRANSFERS_131`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_DUCKDB_2_133`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_NORMALIZE_PAYEES_IN_SNOWFLAKE_99`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_PAYEE_NORMALIZATION_MERCHANT_HEADS_59`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_PAYEE_NORMALIZATION_RUST_ENGINE_58`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_PAYEE_REGEX_PROFILING_44`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_PIPELINE_SMOKE_TEST_63`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_REMOVE_IBIS_130`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_REMOVE_UNUSED_DEPS_89`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_RESUMABLE_LLM_BATCH_JOB_110`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_SIMPLIFY_SNOWFLAKE_HELPERS_132`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_UPGRADE_DEPENDENCIES_83`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_UPGRADE_DEPLOY_TOOLS_113`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_UPGRADE_GITHUB_ACTIONS_107`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_UPGRADE_MODAL_85`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_UPGRADE_PYTHON_PACKAGES_112`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_UV_FOLLOWUPS_40`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_VERIFY_DEPENDABOT_124_134`, `BRANCH_PAYEE_ENRICHMENT_TAYLOR_VERIFY_DEPENDABOT_126_127_129`, `CLEAN_PAYEES_DATASETS`, `DELETEME_BRANCH_PAYEES_FIX_NULL_PAYEES_69`, `DELETEME_BRANCH_PAYEES_GET_DAGSTER_RUNNING_62`, `DELETEME_LOCAL_TAYLOR_PAYEES_FIX_NULL_PAYEES`, `DELETEME_LOCAL_TAYLOR_PAYEES_GET_DAGSTER_RUNNING`, `DELETEME_LOCAL_TAYLOR_PAYEES_GET_DAGSTER_RUNNING_WITH_ARTIE`, `EXPORT_2025_04_29`, `LOCAL_BRADY_PAYEES_GET_DAGSTER_RUNNING`, `LOCAL_BRADY_PAYEES_GET_DAGSTER_RUNNING_SNAPSHOT_2025_11_13_01`, `LOCAL_JORGEHMV_PAYEES_FRESH_CLONE_TEST`, `LOCAL_JORGEHMV_PAYEES_GET_DAGSTER_RUNNING`, `LOCAL_JORGEHMV_PAYEES_JORGE_PIPELINE_RUN_FIXES`, `LOCAL_JORGEHMV_PAYEES_LOCAL_TEST_NEW_REPO`, `LOCAL_JORGEHMV_PAYEES_MAIN`, `LOCAL_JORGEHMV_PAYEES_VERIFY_EXTRACTION`, `LOCAL_JORGEHMV_PAYEE_ENRICHMENT_JORGE_CATEGORIZED_PAYEES_DOWNLOAD`, `LOCAL_JORGEHMV_PAYEE_ENRICHMENT_VERIFY_EXTRACTION`, `LOCAL_JORGEHMV_SHARDFIX`, `LOCAL_TAYLOR_PAYEES_FIX_CRASH_DURING_AI_CLEANSING`, `LOCAL_TAYLOR_PAYEES_FIX_MODAL_MEMORY`, `LOCAL_TAYLOR_PAYEES_FIX_MODAL_TIMEOUT`, `LOCAL_TAYLOR_PAYEES_FIX_MODAL_TIMEOUT_AGAIN`, `LOCAL_TAYTAY_PAYEE_ENRICHMENT_HEAD`, `LOCAL_TAYTAY_PAYEE_ENRICHMENT_TAYLOR_PIPELINE_SMOKE_TEST`, `LOCAL_TAYTAY_PAYEE_ENRICHMENT_TAYLOR_UPGRADE_DUCKDB`, `LOCAL_TAYTAY_PAYEE_ENRICHMENT_TAYLOR_UPGRADE_GITHUB_ACTIONS`, `LOCAL_TAYTAY_SNOWFLAKE_DATASETS`, `PROD_EXPORT`, `PROD_PAYEES`, `PROD_PAYEES_20250318_0829`, `PROD_PAYEES_2025_11_13_SNAPSHOT_BEFORE_RUN`, `PROD_PAYEES_2025_11_20_SNAPSHOT`, `PROD_PAYEE_ENRICHMENT`, `PROD_PAYEE_ENRICHMENT_20250318_0829`, `PROD_PAYEE_ENRICHMENT_2025_11_20_SNAPSHOT`, `PROD_PAYEE_ENRICHMENT_2026_09_15_SNAPSHOT`, `PUBLIC`, `SNOWFLAKE_AI_MODELS_TESTS`, `TMP_PROD_PAYEES_PLAYGROUND_2025_11_17`.


### GOV

Standard database, owner `SYSADMIN`, 4 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `TAGS` | 4 | 0 | 961,281,470 | 2026-12-15 |

### PC_FIVETRAN_DB

Standard database, owner `LOADER_FIVETRAN`, 636 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `AIRTABLE_SUPPORT_ROSTER_APPBVMS9WEM4EXZGV` | 7 | 0 | 1,558 | 2026-12-15 |
| `AMAZON_SELLING_PARTNER` | 10 | 0 | 738 | 2026-12-15 |
| `APPFIGURES` | 27 | 0 | 1,728,723 | 2026-12-15 |
| `APP_STORE_CONNECT_SUBSCRIBER_LEVEL_REVENUE` | 6 | 0 | 4,885,301 | 2026-12-15 |
| `ASANA` | 26 | 0 | 148,914 | 2026-12-15 |
| `ASANA_ASANA` | 5 | 0 | 5,282 | 2026-11-22 |
| `ASANA_BUG_COUNT_METRICS` | 2 | 0 | 2,571 | 2026-12-15 |
| `ASANA_STG_ASANA` | 22 | 0 | 237,760 | 2026-11-22 |
| `BUGSNAG_ERROR_METRICS` | 1 | 0 | 23,310 | 2026-12-15 |
| `DATADOG_ERROR_METRICS` | 1 | 0 | 5,571 | 2026-12-15 |
| `FACEBOOK_ADS` | 11 | 0 | 148,886 | 2026-11-22 |
| `FACEBOOK_PAGES` | 16 | 0 | 4,098,061 | 2026-12-15 |
| `FIVETRAN_LOG` | 39 | 0 | 76,219,775 | 2026-12-15 |
| `FIVETRAN_LOG_FIVETRAN_PLATFORM` | 10 | 0 | 1,820,245 | 2026-11-22 |
| `FIVETRAN_LOG_STG_FIVETRAN_PLATFORM` | 1 | 12 | 86 | 2026-11-22 |
| `FORETHOUGHT` | 10 | 0 | 2,442,429 | 2026-12-15 |
| `GITHUB` | 55 | 0 | 7,751,273 | 2026-12-15 |
| `GITHUB_GITHUB` | 6 | 0 | 56,027 | 2026-11-22 |
| `GITHUB_GITHUB_SOURCE` | 14 | 14 | 471,152 | 2026-11-22 |
| `GITHUB_LOC_METRICS` | 1 | 0 | 43,847 | 2026-12-15 |
| `GITHUB_REVIEW_REQUESTED_METRICS` | 1 | 0 | 67,313 | 2026-12-15 |
| `GOOGLE_AD` | 63 | 0 | 5,557,008 | 2026-12-15 |
| `GOOGLE_ANALYTICS_4` | 1 | 0 | 2,234 | 2026-11-22 |
| `GOOGLE_PLAY` | 6 | 0 | 1,568,516 | 2026-12-15 |
| `GOOGLE_SHEETS` | 55 | 0 | 376,078 | 2026-12-02 |
| `INSTAGRAM_BUSINESS` | 7 | 1 | 1,037,657 | 2026-12-15 |
| `KUSTOMER` | 51 | 0 | 62,605,339 | 2026-12-15 |
| `LEAVE_DATES` | 2 | 0 | 18,091 | 2026-12-15 |
| `LEAVE_DATES_NATIVE` | 21 | 0 | 160,506 | 2026-12-15 |
| `LINKEDIN_COMPANY_PAGES` | 80 | 0 | 19,573 | 2026-12-15 |
| `S3` | 5 | 0 | 429,761 | 2026-11-22 |
| `TIKTOK_ORGANIC` | 17 | 0 | 72,687 | 2026-12-15 |
| `TWITTER_ORGANIC_YNAB` | 11 | 0 | 11,935,222 | 2026-12-15 |
| `TYPEFORM` | 5 | 0 | 1,614,400 | 2026-12-15 |
| `YOUTUBE_ANALYTICS` | 5 | 0 | 1,552,362 | 2026-12-15 |
| `ZOOM` | 9 | 0 | 12,009 | 2026-11-22 |

### RECURLY_DB

Imported Database database, owner `ACCOUNTADMIN`, 28 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `CLASSIC` | 28 | 0 | 35,140,840 | 2026-12-15 |

### SNOWFLAKE

Application database, owner `none`, 276 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `ACCOUNT_USAGE` | 0 | 219 | 0 | 2026-12-15 |
| `BCR_ROLLOUT` | 0 | 2 | 0 | 2024-03-27 |
| `BILLING` | 0 | 6 | 0 | 2026-12-15 |
| `DATA_SHARING_USAGE` | 0 | 17 | 0 | 2026-12-02 |
| `MONITORING` | 0 | 1 | 0 | 2024-05-21 |
| `ORGANIZATION_USAGE` | 0 | 25 | 0 | 2026-12-15 |
| `READER_ACCOUNT_USAGE` | 0 | 5 | 0 | 2025-02-22 |
| `SNOWPARK_CONNECT` | 0 | 1 | 0 | 2025-10-10 |

### SNOWFLAKE_LEARNING_DB

Standard database, owner `ACCOUNTADMIN`, 0 tables and views.


### STATIC

Standard database, owner `ACCOUNTADMIN`, 2 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `PUBLIC` | 2 | 0 | 1,179,814 | 2026-11-22 |

### TC_POLICIES

Standard database, owner `ACCOUNTADMIN`, 0 tables and views.


### USER$<test user> (personal database)

Personal Database database, owner `none`, 0 tables and views.


### VANTA_READONLY

Standard database, owner `ACCOUNTADMIN`, 4 tables and views.

| Schema | Tables | Views | Rows in tables | Last altered |
|---|---:|---:|---:|---|
| `ACCOUNT_USAGE` | 0 | 4 | 0 | 2024-07-30 |
