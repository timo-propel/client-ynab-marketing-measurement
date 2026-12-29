-- Grain: one row per month, subject, segment and sign-up platform.
--
-- How well the channel rules cover YNAB's touchpoints and conversions (JOB-008
-- AC3), so marketing sees where tracking or a rule is missing.
--   touchpoint  segment is the touchpoint_type; a touchpoint is unmapped when
--               no rule fired (its channel is the direct fallback).
--   conversion  segment is the conversion stage (D1). A conversion is mapped
--               when a touchpoint of its user in its D6 window maps to a
--               channel: from trial_lookback_days before the trial start up to
--               the conversion, and for a subscription no later than the
--               trial conversion window (42 days). It is unmapped when its
--               touchpoints there all fail to map, and no_touch when it has
--               none. no_observed_touch counts conversions without a web
--               session or referral in the window: the app gap, since app
--               installs carry no source (no attribution partner, JOB-002).
-- unmapped_share is (unmapped + no_touch) / total. The month is the UTC month
-- of the touchpoint or conversion. signup_platform is the user's sign-up
-- platform, or anonymous for touchpoints without a user.

with

map_users as (
    select
        customer,
        trial_started_at,
        case
            when signup_source is null then 'unknown'
            when lower(signup_source) in ('web', 'ios', 'android') then lower(signup_source)
            else 'other'
        end as signup_platform
    from {{ ref('dim_users') }}
),

map_classified as (
    select touchpoint_id, touchpoint_ts, touchpoint_type, customer, channel_status
    from {{ ref('touchpoint_classification') }}
),

map_conversions as (
    select touchpoint_id, touchpoint_ts, conversion_tp_name, user_id as customer
    from {{ ref('touchpoint_spine') }}
    where conversion_tp
),

idr_conversion_windows as (
    select
        c.touchpoint_id,
        c.touchpoint_ts,
        c.conversion_tp_name,
        c.customer,
        u.signup_platform,
        timestamp_sub(u.trial_started_at, interval {{ var('trial_lookback_days') }} day) as window_start,
        if(
            c.conversion_tp_name = 'subscription_started',
            least(c.touchpoint_ts, timestamp_add(u.trial_started_at, interval {{ var('trial_conversion_window_days') }} day)),
            c.touchpoint_ts
        ) as window_end
    from map_conversions as c
    left join map_users as u on u.customer = c.customer
),

idr_conversion_status as (
    select
        w.touchpoint_id,
        any_value(w.touchpoint_ts) as touchpoint_ts,
        any_value(w.conversion_tp_name) as conversion_tp_name,
        any_value(w.signup_platform) as signup_platform,
        case
            when countif(t.channel_status = 'matched') > 0 then 'matched'
            when count(t.touchpoint_id) > 0 then 'unmapped'
            else 'no_touch'
        end as mapping_status,
        countif(t.touchpoint_type in ('web_session', 'referral')) = 0 as has_no_observed_touch
    from idr_conversion_windows as w
    left join map_classified as t
        on t.customer = w.customer
        and t.touchpoint_ts between w.window_start and w.window_end
    group by w.touchpoint_id
),

biz_items as (
    select
        date_trunc(date(t.touchpoint_ts), month) as month,
        'touchpoint' as subject,
        t.touchpoint_type as segment,
        coalesce(u.signup_platform, if(t.customer is null, 'anonymous', 'unknown')) as signup_platform,
        t.channel_status as mapping_status,
        cast(null as bool) as has_no_observed_touch
    from map_classified as t
    left join map_users as u on u.customer = t.customer

    union all

    select
        date_trunc(date(touchpoint_ts), month),
        'conversion',
        conversion_tp_name,
        coalesce(signup_platform, 'unknown'),
        mapping_status,
        has_no_observed_touch
    from idr_conversion_status
)

select
    month,
    subject,
    segment,
    signup_platform,
    count(*) as total_count,
    countif(mapping_status = 'matched') as matched_count,
    countif(mapping_status = 'unmapped') as unmapped_count,
    countif(mapping_status = 'no_touch') as no_touch_count,
    if(subject = 'conversion', countif(has_no_observed_touch), null) as no_observed_touch_count,
    safe_divide(countif(mapping_status != 'matched'), count(*)) as unmapped_share
from biz_items
group by month, subject, segment, signup_platform
