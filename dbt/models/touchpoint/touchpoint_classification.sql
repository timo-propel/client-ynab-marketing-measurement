-- Grain: one row per touchpoint in touchpoints, with exactly one channel and
-- at most one initiative. Reassigning a touchpoint means editing a seed, not
-- this model.
--
--   channel     ref_channel_rules of the touchpoint's rule_set: of the active
--               rules whose conditions in ref_channel_rule_conditions all hold
--               (a rule without conditions always holds), the lowest priority
--               wins. Priorities are unique per rule_set, so one rule decides.
--               Web rules put click IDs before UTMs before referrers (D13).
--               No firing rule is unmapped: the channel is direct (D13), and
--               channel_mapping_monthly counts it as unmapped.
--   initiative  ref_initiatives: the active initiative whose campaign_pattern
--               matches the touchpoint's utm_campaign on a day it runs, the
--               latest-starting one if several do.
--
-- Values are matched lower-cased; the raw values stay next to the channel (D3).
-- ruleset_version changes whenever any active rule, condition or initiative
-- changes, so a classification can be traced to the seeds that produced it.

with

map_touchpoints as (
    select
        touchpoint_id,
        touchpoint_ts,
        touchpoint_date,
        touchpoint_type,
        rule_set,
        customer,
        anonymous_customer_id,
        utm_source,
        utm_medium,
        utm_campaign,
        referring_domain,
        source_signal,
        survey_answer,
        has_gclid,
        has_fbclid,
        has_ttclid,
        utm_content,
        utm_term
    from {{ ref('touchpoints') }}
),

map_rules as (
    select rule_id, rule_version, rule_set, priority, channel_key, ad_platform
    from {{ ref('ref_channel_rules') }}
    where is_active
),

map_conditions as (
    select rule_id, field, operator, pattern
    from {{ ref('ref_channel_rule_conditions') }}
),

map_initiatives as (
    select initiative_id, campaign_pattern, starts_on, ends_on
    from {{ ref('ref_initiatives') }}
    where is_active
),

map_channels as (
    select channel_key, category
    from {{ ref('ref_channels') }}
),

map_ruleset_version as (
    -- An empty seed (no active initiative yet) adds '' rather than NULL.
    select substr(to_hex(md5(concat(
        coalesce((select string_agg(format('%t', r), '|' order by r.rule_id) from map_rules as r), ''),
        coalesce((select string_agg(format('%t', c), '|' order by c.rule_id, c.field, c.pattern) from map_conditions as c), ''),
        coalesce((select string_agg(format('%t', i), '|' order by i.initiative_id) from map_initiatives as i), '')
    ))), 1, 12) as ruleset_version
),

idr_rule_checks as (
    -- One row per touchpoint and rule of its rule_set: whether every condition holds.
    select
        t.touchpoint_id,
        r.rule_id,
        r.rule_version,
        r.priority,
        r.channel_key,
        r.ad_platform,
        logical_and(
            case c.operator
                when 'equals' then coalesce(v.value = lower(c.pattern), false)
                when 'regex' then coalesce(regexp_contains(v.value, c.pattern), false)
                when 'is_null' then v.value is null
                when 'is_not_null' then v.value is not null
                else true -- a rule without conditions
            end
        ) as fired
    from map_touchpoints as t
    inner join map_rules as r on r.rule_set = t.rule_set
    left join map_conditions as c on c.rule_id = r.rule_id
    cross join unnest([struct(
        lower(case c.field
            when 'utm_source' then t.utm_source
            when 'utm_medium' then t.utm_medium
            when 'utm_campaign' then t.utm_campaign
            when 'utm_content' then t.utm_content
            when 'utm_term' then t.utm_term
            when 'referring_domain' then t.referring_domain
            when 'has_gclid' then cast(t.has_gclid as string)
            when 'has_fbclid' then cast(t.has_fbclid as string)
            when 'has_ttclid' then cast(t.has_ttclid as string)
            when 'answer' then t.survey_answer
        end) as value
    )]) as v
    group by t.touchpoint_id, r.rule_id, r.rule_version, r.priority, r.channel_key, r.ad_platform
),

idr_channels as (
    select *
    from idr_rule_checks
    where fired
    qualify row_number() over (partition by touchpoint_id order by priority, rule_id) = 1
),

idr_initiatives as (
    select t.touchpoint_id, i.initiative_id
    from map_touchpoints as t
    inner join map_initiatives as i
        on regexp_contains(lower(t.utm_campaign), i.campaign_pattern)
        and t.touchpoint_date between i.starts_on and coalesce(i.ends_on, date '9999-12-31')
    qualify row_number() over (partition by t.touchpoint_id order by i.starts_on desc, i.initiative_id) = 1
),

biz_classification as (
    select
        t.touchpoint_id,
        t.touchpoint_ts,
        t.touchpoint_date,
        t.touchpoint_type,
        t.rule_set,
        t.customer,
        t.anonymous_customer_id,
        coalesce(ch.channel_key, 'direct') as channel_key,
        coalesce(channels.category, 'direct') as channel_category,
        if(ch.rule_id is null, 'unmapped', 'matched') as channel_status,
        ch.rule_id as channel_rule_id,
        ch.rule_version as channel_rule_version,
        ch.ad_platform,
        i.initiative_id,
        if(i.initiative_id is null, 'unmapped', 'matched') as initiative_status,
        v.ruleset_version,
        t.source_signal,
        t.utm_source,
        t.utm_medium,
        t.utm_campaign,
        t.referring_domain,
        t.survey_answer
    from map_touchpoints as t
    left join idr_channels as ch on ch.touchpoint_id = t.touchpoint_id
    left join map_channels as channels on channels.channel_key = ch.channel_key
    left join idr_initiatives as i on i.touchpoint_id = t.touchpoint_id
    cross join map_ruleset_version as v
)

select * from biz_classification
