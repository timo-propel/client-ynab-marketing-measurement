-- Grain: one row per referral in YNAB's referral programme, for the referred
-- user (D2; channel referral_programme in D3). Referrals YNAB marks deleted
-- are left out. referrer_user_id is the hashed user who referred them.

with

map_referrals as (
    select referral_id, referee_user_id, referrer_user_id, recorded_at, status
    from {{ ref('stg_snowflake__referrals') }}
    where not is_deleted
        and referee_user_id is not null
        and recorded_at <= current_timestamp()
),

biz_referral_redeemed as (
    select
        to_hex(md5(concat('referral_redeemed|', referral_id))) as activity_id,
        recorded_at as ts,
        'referral_redeemed' as activity,
        referee_user_id as customer,
        cast(null as string) as anonymous_customer_id,
        to_json_string(struct(
            status,
            referrer_user_id,
            'second' as ts_precision,
            'observed' as ts_source
        )) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'fact_referrals' as _source_table,
        referral_id as _source_record_id
    from map_referrals
),

biz_activity as (
    {{ activity_stream('biz_referral_redeemed') }}
)

select * from biz_activity
