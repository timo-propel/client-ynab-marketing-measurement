-- JOB-010 AC2: monthly spend per platform within ±3% of YNAB's combined model.
-- YNAB's model covers only Dec 2022 to 19 Nov 2026, so months it lacks pass;
-- a month only YNAB has means ad_spend_daily lost spend.
{{ config(severity='warn') }}

select *
from {{ ref('ad_spend_monthly_comparison') }}
where spend_usd is null
   or (ynab_spend_usd is not null and abs(difference_share) > 0.03)
