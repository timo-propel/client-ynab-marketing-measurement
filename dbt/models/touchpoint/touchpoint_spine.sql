-- Grain: one row per marketing touchpoint or conversion touchpoint (portable
-- touchpoint spine, contract touchpoint-spine/1.0). Baseline only: direct
-- observation, classification, identity state, validity and provenance.
-- Channel mapping (touchpoint_classification), attribution winners (JOB-009)
-- and costs are downstream.
--
-- Scope of v1:
--   Marketing touchpoints: every row of touchpoints (web sessions, first-touch
--     UTMs, survey answers, referral redemptions), each under an "always" rule.
--     First-touch UTMs and survey answers are synthetic: their time is placed
--     just before the trial start (D7).
--   Conversions: trial_started and subscription_started (D1). Renewals are
--     reporting only and not on the spine.
-- No lookback window is applied here; D6 applies downstream.

{% set definition_version = 'v1' %}

with

map_touchpoints as (
    select
        touchpoint_id,
        touchpoint_ts,
        touchpoint_type,
        source_system,
        source_activity_model,
        source_event_id,
        ts_source,
        customer,
        anonymous_customer_id,
        utm_source,
        utm_medium,
        utm_campaign,
        landing_page_path
    from {{ ref('touchpoints') }}
),

map_conversions as (
    select 'trial_started' as conversion_tp_name, 'act_user__trial_started' as source_activity_model,
        'dim_users' as source_system, activity_id, ts, customer, anonymous_customer_id
    from {{ ref('act_user__trial_started') }}
    union all
    select 'subscription_started', 'act_user__subscription_started',
        'subscriptions', activity_id, ts, customer, anonymous_customer_id
    from {{ ref('act_user__subscription_started') }}
),

biz_rows as (
    select
        touchpoint_id,
        touchpoint_ts,
        customer,
        anonymous_customer_id,
        if(touchpoint_type = 'web_session', source_event_id, null) as session_id,
        true as marketing_tp,
        false as conversion_tp,
        cast(null as string) as conversion_tp_name,
        source_system,
        source_activity_model,
        source_event_id,
        case touchpoint_type
            when 'web_session' then 'web_session_source'
            when 'first_touch_utm' then 'user_first_touch_utm'
            when 'survey_answer' then 'self_reported_source'
            when 'referral' then 'referral_redemption'
        end as marketing_rule_id,
        concat(touchpoint_type, '_acquisition_context') as role_assignment_reason,
        touchpoint_type != 'survey_answer' as has_direct_marketing_evidence,
        ts_source != 'observed' as is_synthetic_touchpoint,
        utm_source,
        utm_medium,
        utm_campaign,
        landing_page_path
    from map_touchpoints

    union all

    select
        concat(source_activity_model, ':', activity_id),
        ts,
        customer,
        anonymous_customer_id,
        cast(null as string),
        false,
        true,
        conversion_tp_name,
        source_system,
        source_activity_model,
        activity_id,
        cast(null as string),
        'conversion_stage_activity',
        false,
        false,
        cast(null as string),
        cast(null as string),
        cast(null as string),
        cast(null as string)
    from map_conversions
),

biz_spine as (
    select
        'touchpoint-spine/1.0' as schema_version,
        touchpoint_id,
        touchpoint_ts,
        case
            when touchpoint_ts is null then 'missing'
            when touchpoint_ts > current_timestamp() then 'future'
            else 'valid'
        end as timestamp_status,
        -- A customer (a hashed YNAB user ID) is resolved; only an Amplitude ID
        -- is anonymous until identity resolution (JOB-007) links it.
        case
            when customer is not null then 'resolved'
            when anonymous_customer_id is not null then 'anonymous_only'
            else 'unresolved'
        end as identity_status,
        customer as user_id,
        if(customer is null, anonymous_customer_id, null) as anon_id,
        session_id,
        customer is not null as is_attributable,
        marketing_tp,
        false as marketing_tp_candidate,
        cast([] as array<string>) as marketing_tp_failed_conditions,
        conversion_tp,
        conversion_tp_name,
        source_system,
        source_activity_model,
        source_event_id,
        marketing_rule_id,
        if(marketing_tp, 'always', null) as marketing_rule_form,
        if(conversion_tp, concat('conv_', conversion_tp_name), null) as conversion_rule_id,
        '{{ definition_version }}' as definition_version,
        'active' as definition_status,
        role_assignment_reason,
        if(marketing_tp, 'qualified_activity', 'not_candidate') as marketing_qualification_status,
        has_direct_marketing_evidence,
        -- Eligible to win attribution only as a resolved, valid-time marketing
        -- touchpoint that is not itself a conversion.
        marketing_tp and not conversion_tp and customer is not null
            and touchpoint_ts <= current_timestamp() as attribution_eligible,
        utm_source as marketing_utm_source,
        utm_medium as marketing_utm_medium,
        utm_campaign as marketing_utm_campaign,
        if(starts_with(landing_page_path, '/'), landing_page_path, null) as marketing_landing_page_path,
        cast(null as string) as marketing_browser,
        -- Click IDs load only as flags (D2), so there is no ID to carry.
        cast(null as string) as marketing_gclid,
        is_synthetic_touchpoint
    from biz_rows
)

select * from biz_spine
