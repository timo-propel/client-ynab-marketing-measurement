{#
    A select of the marketing page views (D2) with the source each carries, for
    act_user__web_page_viewed and act_user__web_session_started.

    Page views carry UTMs, a referring domain and click-ID flags as event
    properties. YNAB's old website events (to May 2025) carry only
    event_utm_source and event_utm_medium, which fill utm_source and
    utm_medium. external_referring_domain drops ynab.com and its subdomains
    (D8). source_signal is the strongest signal present, by D13's precedence:
    click_id, utm, referrer.
#}
{% macro marketing_page_views() %}
    select
        event_id,
        event_type,
        event_at,
        user_id,
        amplitude_id,
        amplitude_id as visitor_id,
        amplitude_session_id,
        platform,
        page_domain,
        page_path,
        coalesce(utm_source, event_utm_source) as utm_source,
        coalesce(utm_medium, event_utm_medium) as utm_medium,
        utm_campaign,
        utm_content,
        utm_term,
        if(has_external_referrer, referring_domain, null) as external_referring_domain,
        has_gclid,
        has_fbclid,
        has_ttclid,
        case
            when has_gclid or has_fbclid or has_ttclid then 'click_id'
            when coalesce(utm_source, event_utm_source, utm_medium, event_utm_medium, utm_campaign, utm_content, utm_term) is not null then 'utm'
            when has_external_referrer then 'referrer'
        end as source_signal
    from {{ ref('stg_snowflake__amplitude_events') }}
    where event_type in (
        '[Amplitude] Page Viewed',
        'Viewed Home',
        'Viewed Pricing',
        'Viewed 34 Day Trial',
        'Viewed Prospect Landing Page'
    )
{% endmacro %}
