-- JOB-010 AC2: monthly spend per platform within ±3% of the platform's own
-- figures. Warns rather than fails until the history has been compared once.
{{ config(severity='warn') }}

select *
from {{ ref('ad_spend_monthly_comparison') }}
where reported_spend_usd is null
   or platform_spend is null
   or abs(difference_share) > 0.03
