-- Fivetran's Google Ads campaign stats, one row per campaign and day.
select
    'google_ads' as platform,
    date as spend_date,
    cast(customer_id as string) as account_id,
    cast(id as string) as campaign_id,
    name as campaign_name,
    cast(cost_micros as float64) / 1000000 as spend,
    cast(clicks as int64) as clicks,
    cast(impressions as int64) as impressions
from {{ source('landing_snowflake', 'google_ads_daily') }}
