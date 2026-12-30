-- Spend per platform, campaign and day in USD, from Fivetran's Google Ads and
-- Meta tables (Timo, 30 Dec 2026, JOB-010 open decision 2). They are current and
-- reach further back than YNAB's combined model, and match it within 0.015% a
-- month where both exist, which also shows both ad accounts bill in USD.
with platform_spend as (
    select platform, spend_date, campaign_id, campaign_name, spend, clicks, impressions
    from {{ ref('stg_snowflake__google_ads_daily') }}
    union all
    select platform, spend_date, campaign_id, campaign_name, spend, clicks, impressions
    from {{ ref('stg_snowflake__facebook_ads_daily') }}
)

select
    concat(platform, '|', cast(spend_date as string), '|', campaign_id) as ad_spend_key,
    platform,
    spend_date,
    campaign_id,
    campaign_name,
    'USD' as currency,
    spend as spend_usd,
    clicks,
    impressions
from platform_spend
