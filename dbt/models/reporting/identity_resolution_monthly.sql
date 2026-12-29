-- Grain: one row per conversion month x conversion (trial_started, subscription_started)
--
-- How much of the journey before a conversion identity resolution lets
-- attribution see (JOB-007 AC3, AC4).
--
-- A conversion has a resolved touch when the user's stream holds Amplitude
-- activity (a web session, or any loaded Amplitude event) before it, inside
-- D6's lookback: 30 days before a trial start; for a subscription start, from
-- 30 days before the user's trial start. Pre-signup touches count only once
-- id_user_identifiers resolved their Amplitude ID to the user.
--
-- For trial starts, with_pre_signup_visitor counts users with at least one
-- Amplitude ID resolved to them and seen before the trial start (AC4), and the
-- two columns after it split out those linked through an Amplitude merge or a
-- shared device. These are NULL for subscription starts.

with

map_conversions as (
    select s.activity_id, s.activity as conversion, s.customer, s.ts, u.trial_started_at
    from {{ ref('user_stream') }} as s
    inner join {{ ref('dim_users') }} as u
        on u.customer = s.customer
    where s.activity in ('trial_started', 'subscription_started')
),

map_touches as (
    select customer, ts, activity
    from {{ ref('user_stream') }}
    where _source_table = 'stg_amplitude_events' and customer is not null
),

map_pre_signup_visitors as (
    select
        i.customer,
        logical_or(i.match_method = 'amplitude_merge') as has_merged_visitor,
        logical_or(i.match_method = 'amplitude_shared_device') as has_shared_device_visitor
    from {{ ref('id_user_identifiers') }} as i
    inner join {{ ref('dim_users') }} as u
        on u.customer = i.customer
    where i.identifier_type = 'amplitude_id'
        and i.resolution_status = 'resolved'
        and i.first_seen_at < u.trial_started_at
    group by i.customer
),

biz_conversion_touches as (
    select
        c.activity_id,
        c.conversion,
        c.customer,
        date_trunc(date(c.ts), month) as month,
        coalesce(logical_or(t.activity = 'web_session_started'), false) as has_web_session,
        count(t.ts) > 0 as has_amplitude_activity
    from map_conversions as c
    left join map_touches as t
        on t.customer = c.customer
        and t.ts < c.ts
        and t.ts >= timestamp_sub(
            if(c.conversion = 'trial_started', c.ts, c.trial_started_at),
            interval {{ var('trial_lookback_days') }} day
        )
    group by c.activity_id, c.conversion, c.customer, month
),

biz_monthly as (
    select
        c.month,
        c.conversion,
        count(*) as conversions,
        countif(c.has_web_session) as with_web_session,
        countif(c.has_amplitude_activity) as with_amplitude_activity,
        if(c.conversion = 'trial_started', countif(v.customer is not null), null) as with_pre_signup_visitor,
        if(c.conversion = 'trial_started', countif(v.has_merged_visitor), null) as with_merged_pre_signup_visitor,
        if(c.conversion = 'trial_started', countif(v.has_shared_device_visitor), null) as with_shared_device_pre_signup_visitor
    from biz_conversion_touches as c
    left join map_pre_signup_visitors as v
        on v.customer = c.customer
    group by c.month, c.conversion
)

select
    *,
    safe_divide(with_web_session, conversions) as share_with_web_session,
    safe_divide(with_amplitude_activity, conversions) as share_with_amplitude_activity,
    safe_divide(with_pre_signup_visitor, conversions) as share_with_pre_signup_visitor
from biz_monthly
