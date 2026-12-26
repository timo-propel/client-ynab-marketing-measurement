-- Grain: one row per observed paid renewal (D1, reporting only, not attributed).
--
-- Two kinds of evidence (renewal_evidence):
--   new_row         a paid row that begins while an earlier one still covers it
--                   (dim_subscriptions continuation): Apple's next billing
--                   period, or a plan or platform change;
--   current_period  a web or Google row whose current period began after the
--                   row did. The table keeps only the latest period, so earlier
--                   renewals of the same row aren't visible.
-- Apple renewals since January 2026 can't be told from lapses (Apple gap).

with

map_subscriptions as (
    select subscription_id, customer, platform, plan_code, period_kind, started_at, current_period_started_at
    from {{ ref('dim_subscriptions') }}
    where is_paid_subscription
        and customer is not null
),

biz_renewals as (
    select
        subscription_id,
        customer,
        platform,
        plan_code,
        started_at as ts,
        'new_row' as renewal_evidence
    from map_subscriptions
    where period_kind = 'continuation'

    union all

    select
        subscription_id,
        customer,
        platform,
        plan_code,
        current_period_started_at as ts,
        'current_period' as renewal_evidence
    from map_subscriptions
    where platform in ('web', 'google')
        and current_period_started_at > timestamp_add(started_at, interval 1 day)
        and current_period_started_at <= current_timestamp()
),

biz_subscription_renewed as (
    select
        to_hex(md5(concat('subscription_renewed|', renewal_evidence, '|', subscription_id))) as activity_id,
        ts,
        'subscription_renewed' as activity,
        customer,
        cast(null as string) as anonymous_customer_id,
        to_json_string(struct(
            platform,
            plan_code,
            renewal_evidence,
            'second' as ts_precision,
            'observed' as ts_source
        )) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'subscriptions' as _source_table,
        subscription_id as _source_record_id
    from biz_renewals
),

biz_activity as (
    {{ activity_stream('biz_subscription_renewed') }}
)

select * from biz_activity
