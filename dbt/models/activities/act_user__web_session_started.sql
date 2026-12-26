-- Grain: one row per marketing session, at its first marketing page view.
--
-- Sessions are built here, not loaded (Timo, 18 Dec 2026; D2). Only page
-- views that carry a source are loaded, so a session is a run of those per
-- visitor (Amplitude ID), and a new one starts at a page view
-- when any of these holds:
--   1. it is the visitor's first;
--   2. Amplitude started a new session (Amplitude's own 30-minute timeout,
--      which sees every event, not just the loaded ones);
--   3. 30 minutes or more passed since the visitor's previous marketing page
--      view (covers events without an Amplitude session);
--   4. its source differs from the previous one: any UTM, the outside
--      referring domain or a click-ID flag.
-- Features describe how the session began: landing page, its source and
-- source_signal, plus how many marketing page views the session had.

with

map_page_views as (
    {{ marketing_page_views() }}
),

map_keyed as (
    select
        *,
        to_json_string(struct(
            utm_source, utm_medium, utm_campaign, utm_content, utm_term,
            external_referring_domain, has_gclid, has_fbclid, has_ttclid
        )) as source_key
    from map_page_views
),

map_sequenced as (
    select
        *,
        lag(event_at) over by_visitor as previous_event_at,
        lag(amplitude_session_id) over by_visitor as previous_amplitude_session_id,
        lag(source_key) over by_visitor as previous_source_key
    from map_keyed
    window by_visitor as (partition by visitor_id order by event_at, event_id)
),

biz_session_starts as (
    select
        *,
        previous_event_at is null
            or amplitude_session_id is distinct from previous_amplitude_session_id
            or timestamp_diff(event_at, previous_event_at, second) >= {{ var('web_session_timeout_minutes') }} * 60
            or source_key != previous_source_key as starts_session
    from map_sequenced
),

biz_sessions as (
    select
        *,
        countif(starts_session) over (
            partition by visitor_id order by event_at, event_id
            rows between unbounded preceding and current row
        ) as session_number
    from biz_session_starts
),

biz_session_sizes as (
    select
        *,
        count(*) over (partition by visitor_id, session_number) as page_view_count
    from biz_sessions
),

biz_web_session_started as (
    select
        to_hex(md5(concat('web_session_started|', event_id))) as activity_id,
        event_at as ts,
        'web_session_started' as activity,
        user_id as customer,
        concat('amplitude_', visitor_id) as anonymous_customer_id,
        to_json_string(struct(
            event_type as landing_event_type,
            platform,
            page_domain as landing_page_domain,
            page_path as landing_page_path,
            utm_source,
            utm_medium,
            utm_campaign,
            utm_content,
            utm_term,
            external_referring_domain as referring_domain,
            has_gclid,
            has_fbclid,
            has_ttclid,
            source_signal,
            page_view_count,
            'second' as ts_precision,
            'observed' as ts_source
        )) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'stg_amplitude_events' as _source_table,
        event_id as _source_record_id
    from biz_session_sizes
    where starts_session
),

biz_activity as (
    {{ activity_stream('biz_web_session_started') }}
)

select * from biz_activity
