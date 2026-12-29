-- Warns when, in any of the last six complete months, more than
-- unmapped_conversion_share_warn of a conversion stage's conversions have no
-- touchpoint that maps to a channel (JOB-008 AC3). The threshold is JOB-008
-- open decision 1; Timo sets it.
{{ config(severity='warn') }}

select
    month,
    segment as conversion_stage,
    safe_divide(sum(unmapped_count + no_touch_count), sum(total_count)) as unmapped_share
from {{ ref('channel_mapping_monthly') }}
where subject = 'conversion'
    and month >= date_sub(date_trunc(current_date(), month), interval 6 month)
    and month < date_trunc(current_date(), month)
group by month, segment
having unmapped_share > {{ var('unmapped_conversion_share_warn') }}
