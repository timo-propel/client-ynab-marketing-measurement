# Activities

YNAB's user stream on Activity Schema v2: one model per activity, `act_user__<activity>`, each selecting its columns through `macros/activity_stream.sql`, and `user_stream`, their union. Builds into `core`. The list of models is the `activity_models` var in `dbt_project.yml`. Conversions are activities in this stream, not a separate table, so attribution and reporting read one place.

Every row has `activity_id`, `ts` (UTC), `activity`, `customer`, `anonymous_customer_id`, `feature_json`, `revenue_impact`, `link`, `activity_occurrence` and `activity_repeated_at`, plus lineage in `_source_table` and `_source_record_id`.

- `customer` is the hashed YNAB user ID (`dim_users.customer`). Amplitude activity without a user ID takes the user its Amplitude ID resolves to in `core.id_user_identifiers` (JOB-007), so a visitor's sessions before sign-up, and those of devices Amplitude merged later, are the user's. Visitors that resolve to no one keep it NULL.
- `anonymous_customer_id` is `amplitude_<hashed Amplitude ID>` on Amplitude activity and on `trial_started`. `activity_occurrence` counts per Amplitude ID for rows without a customer.
- `feature_json` holds only what the activity sets. Each model lists its keys and JSON types in `meta.feature_json` (`_activities.yml`), and `tests/assert_feature_json_follows_catalog.sql` checks every row against that list.

## Activities

| Activity | From | Time | Role (D1, D2) |
|---|---|---|---|
| `trial_started` | `DIM_USERS.CREATED_AT`: every new account starts the trial | account creation | conversion, once per user |
| `subscription_started` | first paid row per user, and each reactivation (`dim_subscriptions`) | `ACTIVATED_AT` | **main conversion** |
| `subscription_renewed` | a paid row that continues an earlier one, or a web or Google row's latest period | period start | reporting only |
| `source_reported` | `DIM_USERS.SELF_REPORTED_SOURCE` | one second before the trial start (D7) | synthetic touchpoint |
| `referral_redeemed` | `FACT_REFERRALS`, for the referred user | recorded | journey |
| `web_session_started` | marketing page views, by the session rules below | first page view | journey; the web touchpoint |
| `web_page_viewed` | page views with a UTM, click ID or outside referrer; YNAB's old website events with a UTM source (to May 2025) | event | journey evidence |
| `sign_up_clicked`, `create_account_clicked`, `sign_up_completed`, `app_trial_started` | Amplitude sign-up steps | event | journey; ties visitors to the account |
| `budget_created`, `onboarding_checklist_completed` | Amplitude onboarding milestones | event | journey |
| `app_subscription_purchased`, `app_subscription_canceled`, `app_apple_subscription_lapsed`, `app_subscription_status_changed` | Amplitude subscription events | event | journey; leads for the Apple gap |
| `identifier_linked` | `core.id_user_identifiers`: an Amplitude ID or device resolved to the user | `first_linked_at`, the earliest sighting of the deciding evidence | identity (JOB-007) |

Amplitude events that report a trial or subscription state carry an `app_` prefix. They show what the app sent, and they stay apart from the conversions, which come from account and billing rows.

## Subscription starts and renewals

`core.dim_subscriptions` classifies every paid row (web, Apple paid, Google paid; never gift, group or store trials) for its user:

- `first_start`: the user's first paid row on any platform.
- `reactivation`: a row that begins more than `subscription_lapse_grace_days` (3) after every earlier paid row of the user ended. It counts as a new subscriber (YNAB's KPI definition).
- `continuation`: a row that begins while an earlier one still covers it. That covers Apple's next billing period, a plan change, or a switch of platform without a lapse.

A row without an end date covers everything after it. Since January 2026 most new Apple rows have none, so **Apple reactivations from then on are undercounted**; first starts are not affected. `within_trial_window` marks starts within 42 days of the trial start, YNAB's trial conversion.

Web and Google renew on the same row, and the table keeps only the latest period, so `subscription_renewed` shows one renewal per web or Google row, not every period.

## Sessions

Only page views that carry a source are loaded, so a session is a run of a visitor's marketing page views. A new session starts at a page view when it is the visitor's first, when Amplitude started a new session (its own 30-minute timeout, over every event), when 30 minutes or more passed since the previous marketing page view, or when the source changed (any UTM, the outside referring domain or a click-ID flag). Page views and YNAB's old website events overlap from January to May 2025, so each visit counts once (D2, 29 Dec 2026): a website event is used only when the visitor has no page view in the same visit (the same Amplitude session, or within 30 minutes when either has no session). `macros/marketing_page_views.sql` applies this for both `web_page_viewed` and `web_session_started`. The features describe how the session began, with `source_signal` the strongest signal by D13's precedence: click ID, UTM, referrer.

## Known gaps

- **Apple cancellations:** no Apple row has ever recorded one, and since January 2026 most Apple rows have no end date. D1 has no cancellation activity in v1. `tests/assert_apple_cancellation_gap_unchanged.sql` warns when Apple cancellations appear, the no-end-date share falls, or Apple rows stop arriving. `analyses/apple_lapse_events_by_month.sql` compares the app's lapse and cancel events with Apple's monthly figures.
- **Braze:** no email activities (D2). Nothing from Braze is loaded, so no dbt test can see it come back; that needs a count on YNAB's Snowflake itself.
- **Late-starting funnel events:** `create_account_clicked` starts on 31 Jan 2026 and `onboarding_checklist_completed` on 25 Sep 2026 (JOB-004 report, 29 Dec 2026). Monthly trends on them before those dates mean nothing.
- **`app_trial_started` drops about 42% from July to August 2025**, while other funnel events stay flat; the cause is unknown. The `trial_started` conversion comes from account creation, not this event. `analyses/conversions_by_month.sql` shows both side by side.
