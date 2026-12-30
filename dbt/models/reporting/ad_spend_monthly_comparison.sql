-- Monthly spend per platform in reporting.ad_spend_daily (Fivetran, the
-- platforms' own figures) next to YNAB's combined AGG_DAILY_PAID_AD_CAMPAIGNS,
-- the figure YNAB reports (JOB-010 AC2).
with spend_monthly as (
    select platform, date_trunc(spend_date, month) as spend_month, sum(spend_usd) as spend_usd
    from {{ ref('ad_spend_daily') }}
    group by 1, 2
),

ynab_monthly as (
    select platform, date_trunc(spend_date, month) as spend_month, sum(spend_usd) as ynab_spend_usd
    from {{ ref('stg_snowflake__agg_daily_paid_ad_campaigns') }}
    group by 1, 2
)

select
    platform,
    spend_month,
    spend_usd,
    ynab_spend_usd,
    safe_divide(spend_usd - ynab_spend_usd, ynab_spend_usd) as difference_share
from spend_monthly
full outer join ynab_monthly using (platform, spend_month)
