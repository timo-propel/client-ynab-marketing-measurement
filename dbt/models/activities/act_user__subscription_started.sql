-- Grain: one row per paid subscription start: a user's first paid row on any
-- platform, and each reactivation after a lapse (D1 main conversion, D10).
--
-- dim_subscriptions decides which rows are starts. Reactivations count as new
-- subscribers (YNAB's KPI definition). Apple reactivations since January 2026
-- are undercounted, because most Apple rows no longer carry an end date.
--
-- within_trial_window marks a start within trial_conversion_window_days (42)
-- of the user's trial start: YNAB's trial conversion.

with

map_starts as (
    select subscription_id, customer, platform, plan_code, period_kind, started_at
    from {{ ref('dim_subscriptions') }}
    where period_kind in ('first_start', 'reactivation')
),

map_users as (
    select customer, trial_started_at
    from {{ ref('dim_users') }}
),

biz_subscription_started as (
    select
        to_hex(md5(concat('subscription_started|', s.subscription_id))) as activity_id,
        s.started_at as ts,
        'subscription_started' as activity,
        s.customer,
        cast(null as string) as anonymous_customer_id,
        to_json_string(struct(
            s.platform,
            s.plan_code,
            s.period_kind = 'reactivation' as is_reactivation,
            timestamp_diff(s.started_at, u.trial_started_at, day) as days_since_trial_start,
            coalesce(
                s.started_at >= u.trial_started_at
                and s.started_at < timestamp_add(u.trial_started_at, interval {{ var('trial_conversion_window_days') }} day),
                false
            ) as within_trial_window,
            'second' as ts_precision,
            'observed' as ts_source
        )) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'subscriptions' as _source_table,
        s.subscription_id as _source_record_id
    from map_starts as s
    left join map_users as u
        on s.customer = u.customer
),

biz_activity as (
    {{ activity_stream('biz_subscription_started') }}
)

select * from biz_activity
