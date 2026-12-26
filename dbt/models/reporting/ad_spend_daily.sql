-- Spend per platform, campaign and day in USD. The source is YNAB's combined
-- model, the figure YNAB already reports (JOB-010 open decision 2, option b).
select
    concat(platform, '|', cast(spend_date as string), '|', coalesce(campaign_id, '')) as ad_spend_key,
    platform,
    spend_date,
    campaign_id,
    campaign_name,
    'USD' as currency,
    spend_usd,
    clicks,
    platform_trial_conversions
from {{ ref('stg_snowflake__agg_daily_paid_ad_campaigns') }}
