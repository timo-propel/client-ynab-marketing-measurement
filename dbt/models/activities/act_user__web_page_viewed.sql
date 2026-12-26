-- Grain: one row per marketing page view (D2): a web page view whose event
-- properties carry a UTM or click ID, or whose referrer is outside ynab.com,
-- and YNAB's old website events with a UTM source (to May 2025). Other page
-- views aren't loaded.
--
-- customer is the viewer's user, NULL for visitors before sign-up (about 40%);
-- anonymous_customer_id is amplitude_<hashed Amplitude ID>.

with

map_page_views as (
    {{ marketing_page_views() }}
),

biz_web_page_viewed as (
    select
        to_hex(md5(concat('web_page_viewed|', event_id))) as activity_id,
        event_at as ts,
        'web_page_viewed' as activity,
        user_id as customer,
        concat('amplitude_', visitor_id) as anonymous_customer_id,
        to_json_string(struct(
            event_type,
            platform,
            page_domain,
            page_path,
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
            'second' as ts_precision,
            'observed' as ts_source
        )) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'stg_amplitude_events' as _source_table,
        event_id as _source_record_id
    from map_page_views
),

biz_activity as (
    {{ activity_stream('biz_web_page_viewed') }}
)

select * from biz_activity
