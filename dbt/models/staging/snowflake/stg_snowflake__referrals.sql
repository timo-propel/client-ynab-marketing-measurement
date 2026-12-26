-- Grain: one row per referral in YNAB's referral programme (FACT_REFERRALS).

with

landing as (
    select * from {{ source('landing_snowflake', 'fact_referrals') }}
)

select
    referral_id,
    referee_id as referee_user_id,
    referrer_id as referrer_user_id,
    recorded_at,
    lower({{ clean_text('status') }}) as status,
    coalesce(is_deleted, false) as is_deleted,
    coalesce(is_referee_deleted, false) as is_referee_deleted
from landing
