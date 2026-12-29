-- Every platform with ad spend (JOB-010) is named by an active channel rule, so
-- spend can join the touchpoints of its channel. A new platform in
-- ad_spend_daily needs a rule with that ad_platform in ref_channel_rules.

select distinct s.platform
from {{ ref('ad_spend_daily') }} as s
where s.platform not in (
    select ad_platform
    from {{ ref('ref_channel_rules') }}
    where is_active and ad_platform is not null
)
