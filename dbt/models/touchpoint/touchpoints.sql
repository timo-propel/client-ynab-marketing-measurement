-- Grain: one row per marketing touch, kept as the source gave it (D2, D13).
--
--   web_session      a marketing session from page views with a UTM, click-ID
--                    flag or outside referrer (act_user__web_session_started).
--   first_touch_utm  the user's first-touch UTMs in dim_users, which fill in
--                    for app sign-ups that have no web session. Synthetic: the
--                    UTMs have no time, so the row sits two seconds before the
--                    trial start, just ahead of the survey answer (D7).
--   survey_answer    the "how did you hear about us" answer, one second before
--                    the trial start (act_user__source_reported, D7).
--   referral         a referral programme redemption (act_user__referral_redeemed).
--
-- Channel and initiative come from the rule seeds in touchpoint_classification.
-- customer is read from the activities, so sessions that identity resolution
-- (JOB-007) links to a user carry that user.

{% set web_only_columns = [
    'landing_page_domain', 'landing_page_path', 'utm_source', 'utm_medium', 'utm_campaign',
    'utm_content', 'utm_term', 'referring_domain'
] %}

with

map_sessions as (
    select
        concat('act_user__web_session_started:', activity_id) as touchpoint_id,
        ts,
        'web_session' as touchpoint_type,
        'web' as rule_set,
        'amplitude' as source_system,
        'act_user__web_session_started' as source_activity_model,
        activity_id as source_event_id,
        'observed' as ts_source,
        customer,
        anonymous_customer_id,
        json_value(feature_json, '$.landing_page_domain') as landing_page_domain,
        json_value(feature_json, '$.landing_page_path') as landing_page_path,
        json_value(feature_json, '$.utm_source') as utm_source,
        json_value(feature_json, '$.utm_medium') as utm_medium,
        json_value(feature_json, '$.utm_campaign') as utm_campaign,
        json_value(feature_json, '$.utm_content') as utm_content,
        json_value(feature_json, '$.utm_term') as utm_term,
        json_value(feature_json, '$.referring_domain') as referring_domain,
        coalesce(cast(json_value(feature_json, '$.has_gclid') as bool), false) as has_gclid,
        coalesce(cast(json_value(feature_json, '$.has_fbclid') as bool), false) as has_fbclid,
        coalesce(cast(json_value(feature_json, '$.has_ttclid') as bool), false) as has_ttclid,
        json_value(feature_json, '$.source_signal') as source_signal,
        cast(null as string) as survey_answer,
        cast(null as string) as referral_status
    from {{ ref('act_user__web_session_started') }}
),

map_first_touch_utms as (
    select
        concat('dim_users:first_touch_utm:', customer) as touchpoint_id,
        timestamp_sub(trial_started_at, interval 2 second) as ts,
        'first_touch_utm' as touchpoint_type,
        'web' as rule_set,
        'dim_users' as source_system,
        'dim_users' as source_activity_model,
        customer as source_event_id,
        'before_conversion' as ts_source,
        customer,
        concat('amplitude_', amplitude_id) as anonymous_customer_id,
        cast(null as string) as landing_page_domain,
        cast(null as string) as landing_page_path,
        initial_utm_source as utm_source,
        initial_utm_medium as utm_medium,
        initial_utm_campaign as utm_campaign,
        cast(null as string) as utm_content,
        cast(null as string) as utm_term,
        cast(null as string) as referring_domain,
        false as has_gclid,
        false as has_fbclid,
        false as has_ttclid,
        'utm' as source_signal,
        cast(null as string) as survey_answer,
        cast(null as string) as referral_status
    from {{ ref('dim_users') }}
    where coalesce(initial_utm_source, initial_utm_medium, initial_utm_campaign) is not null
        and trial_started_at <= current_timestamp()
),

map_survey_answers as (
    select
        concat('act_user__source_reported:', activity_id) as touchpoint_id,
        ts,
        'survey_answer' as touchpoint_type,
        'survey' as rule_set,
        'dim_users' as source_system,
        'act_user__source_reported' as source_activity_model,
        activity_id as source_event_id,
        json_value(feature_json, '$.ts_source') as ts_source,
        customer,
        anonymous_customer_id,
        {% for column in web_only_columns -%}
        cast(null as string) as {{ column }},
        {% endfor -%}
        false as has_gclid,
        false as has_fbclid,
        false as has_ttclid,
        'survey' as source_signal,
        json_value(feature_json, '$.answer') as survey_answer,
        cast(null as string) as referral_status
    from {{ ref('act_user__source_reported') }}
),

map_referrals as (
    select
        concat('act_user__referral_redeemed:', activity_id) as touchpoint_id,
        ts,
        'referral' as touchpoint_type,
        'referral' as rule_set,
        'fact_referrals' as source_system,
        'act_user__referral_redeemed' as source_activity_model,
        activity_id as source_event_id,
        'observed' as ts_source,
        customer,
        anonymous_customer_id,
        {% for column in web_only_columns -%}
        cast(null as string) as {{ column }},
        {% endfor -%}
        false as has_gclid,
        false as has_fbclid,
        false as has_ttclid,
        'referral' as source_signal,
        cast(null as string) as survey_answer,
        json_value(feature_json, '$.status') as referral_status
    from {{ ref('act_user__referral_redeemed') }}
),

biz_touchpoints as (
    select * from map_sessions
    union all
    select * from map_first_touch_utms
    union all
    select * from map_survey_answers
    union all
    select * from map_referrals
)

select
    touchpoint_id,
    ts as touchpoint_ts,
    date(ts) as touchpoint_date,
    touchpoint_type,
    rule_set,
    source_system,
    source_activity_model,
    source_event_id,
    ts_source,
    customer,
    anonymous_customer_id,
    landing_page_domain,
    landing_page_path,
    utm_source,
    utm_medium,
    utm_campaign,
    utm_content,
    utm_term,
    referring_domain,
    has_gclid,
    has_fbclid,
    has_ttclid,
    source_signal,
    survey_answer,
    referral_status
from biz_touchpoints
