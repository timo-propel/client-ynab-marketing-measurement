-- Monthly spend per platform in reporting.ad_spend_daily next to Fivetran's
-- platform tables, the platforms' own figures (JOB-010 AC2). Fivetran amounts
-- are in the ad account's currency, taken to be USD.
with reported_monthly as (
    select platform, date_trunc(spend_date, month) as spend_month, sum(spend_usd) as reported_spend_usd
    from {{ ref('ad_spend_daily') }}
    group by 1, 2
),

platform_monthly as (
    select platform, date_trunc(spend_date, month) as spend_month, sum(spend) as platform_spend
    from (
        select platform, spend_date, spend from {{ ref('stg_snowflake__google_ads_daily') }}
        union all
        select platform, spend_date, spend from {{ ref('stg_snowflake__facebook_ads_daily') }}
    )
    group by 1, 2
)

select
    platform,
    spend_month,
    reported_spend_usd,
    platform_spend,
    safe_divide(reported_spend_usd - platform_spend, platform_spend) as difference_share
from reported_monthly
full outer join platform_monthly using (platform, spend_month)
