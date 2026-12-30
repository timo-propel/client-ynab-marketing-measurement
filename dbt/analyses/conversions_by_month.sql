-- JOB-006 AC3: our conversion activities per month next to YNAB's own counts.
--
-- YNAB's counts come from its DIM_USERS as loaded (created_at for trials,
-- first_subscribed_at for first paid subscriptions). YNAB counts reactivations
-- as new subscribers but keeps no per-user reactivation field, so reactivations
-- have no YNAB figure here; ask Jason Hill or Reema Al-Zaben for YNAB's monthly
-- new-subscriber report to compare them. Apple reactivations since January
-- 2026 are a known undercount (Apple cancellation gap), not a mismatch.
--
-- YNAB's first_subscribed_at runs above our first subscriptions for two known
-- reasons (counts of 30 Dec 2026, users first subscribed Jan 2025 to Nov 2026):
--   about 75,000 are YNAB Together family members with no subscription row of
--   their own; D1 leaves group subscriptions out of the paid conversions;
--   about 40,000 have no row on YNAB's date and a first paid row 1 to 14 days
--   (sometimes more) later, so they count in a nearby month.
-- About 34,500 have no subscription row at all and no YNAB Together source;
-- YNAB's own data holds no row that explains them.
--
-- app_trial_started is the app's own "Started Trial" event, next to our
-- trial_started (account creation). JOB-004's report shows it fall about 42%
-- from July (47,690) to August 2025 (27,877) while other funnel events stay
-- flat; nobody has explained why. trial_started doesn't read that event, so a
-- drop only in app_trial_started is the app's tracking, not fewer trials.
--
-- Run with `dbt compile` and paste into BigQuery, or `dbt show --inline`.

with

ours as (
    select
        date_trunc(date(ts), month) as month,
        countif(activity = 'trial_started') as trials,
        countif(activity = 'subscription_started' and activity_occurrence = 1) as first_subscriptions,
        countif(activity = 'subscription_started' and activity_occurrence > 1) as reactivations,
        countif(activity = 'subscription_started' and json_value(feature_json, '$.within_trial_window') = 'true') as trial_conversions,
        countif(activity = 'app_trial_started') as app_trial_started
    from {{ ref('user_stream') }}
    where activity in ('trial_started', 'subscription_started', 'app_trial_started')
    group by 1
),

ynab_trials as (
    select date_trunc(date(created_at), month) as month, count(*) as trials
    from {{ ref('stg_snowflake__users') }}
    group by 1
),

ynab_first_subscriptions as (
    select date_trunc(date(first_subscribed_at), month) as month, count(*) as first_subscriptions
    from {{ ref('stg_snowflake__users') }}
    where first_subscribed_at is not null
    group by 1
)

select
    o.month,
    o.trials,
    t.trials as ynab_trials,
    o.trials - t.trials as trials_difference,
    o.app_trial_started,
    o.first_subscriptions,
    f.first_subscriptions as ynab_first_subscriptions,
    o.first_subscriptions - f.first_subscriptions as first_subscriptions_difference,
    o.reactivations,
    o.trial_conversions
from ours as o
left join ynab_trials as t using (month)
left join ynab_first_subscriptions as f using (month)
where o.month >= '2025-01-01'
order by o.month
