-- Fivetran's Meta campaign stats, one row per campaign and day.
select
    'meta' as platform,
    date as spend_date,
    cast(account_id as string) as account_id,
    campaign_id,
    campaign_name,
    spend,
    cast(clicks as int64) as clicks,
    cast(impressions as int64) as impressions
from {{ source('landing_snowflake', 'facebook_ads_daily') }}
