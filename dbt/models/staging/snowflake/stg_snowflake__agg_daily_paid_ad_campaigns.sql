-- YNAB's combined spend model, one row per platform, campaign and day.
select
    case
        when lower(ad_platform) like 'google%' then 'google_ads'
        when lower(ad_platform) in ('facebook', 'meta') then 'meta'
        else lower(ad_platform)
    end as platform,
    date as spend_date,
    cast(campaign_id as string) as campaign_id,
    campaign_name,
    spend_usd,
    cast(clicks as int64) as clicks,
    ad_trial_conversions as platform_trial_conversions
from {{ source('landing_snowflake', 'agg_daily_paid_ad_campaigns') }}
