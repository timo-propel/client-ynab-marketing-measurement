-- Grain: one row per user with a "how did you hear about us" answer.
--
-- Synthetic: the answer has no time of its own, so it sits one second before
-- the trial start it was collected with (D7, ts_source before_conversion).
-- YNAB deleted user data on cancellation before September 2025, so older
-- answers are incomplete. The answer's channel comes from JOB-008's rules.

with

map_users as (
    select user_id, created_at, self_reported_source
    from {{ ref('stg_snowflake__users') }}
    where self_reported_source is not null
        and created_at <= current_timestamp()
),

biz_source_reported as (
    select
        to_hex(md5(concat('source_reported|', user_id))) as activity_id,
        timestamp_sub(created_at, interval 1 second) as ts,
        'source_reported' as activity,
        user_id as customer,
        cast(null as string) as anonymous_customer_id,
        to_json_string(struct(
            self_reported_source as answer,
            'second' as ts_precision,
            'before_conversion' as ts_source
        )) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'dim_users' as _source_table,
        user_id as _source_record_id
    from map_users
),

biz_activity as (
    {{ activity_stream('biz_source_reported') }}
)

select * from biz_activity
