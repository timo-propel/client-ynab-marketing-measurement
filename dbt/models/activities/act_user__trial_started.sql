-- Grain: one row per YNAB user, at account creation (D1 conversion, once per user).
--
-- Every new account starts YNAB's free trial, so account creation is the trial
-- start. Deleted users stay (glossary: User). anonymous_customer_id carries the
-- user's Amplitude ID, the bridge to their pre-signup visits (JOB-007).

with

map_users as (
    select user_id, amplitude_id, created_at, signup_source
    from {{ ref('stg_snowflake__users') }}
    where created_at <= current_timestamp()
),

biz_trial_started as (
    select
        to_hex(md5(concat('trial_started|', user_id))) as activity_id,
        created_at as ts,
        'trial_started' as activity,
        user_id as customer,
        concat('amplitude_', amplitude_id) as anonymous_customer_id,
        to_json_string(struct(signup_source, 'second' as ts_precision, 'observed' as ts_source)) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'dim_users' as _source_table,
        user_id as _source_record_id
    from map_users
),

biz_activity as (
    {{ activity_stream('biz_trial_started') }}
)

select * from biz_activity
