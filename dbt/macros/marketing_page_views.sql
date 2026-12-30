{#
    A select of the marketing page views (D2) with the source each carries, for
    act_user__web_page_viewed and act_user__web_session_started.

    Page views carry UTMs, a referring domain and click-ID flags as event
    properties. YNAB's old website events (to May 2025) carry only
    event_utm_source and event_utm_medium, which fill utm_source and
    utm_medium. external_referring_domain drops ynab.com and its subdomains
    (D8). source_signal is the strongest signal present, by D13's precedence:
    click_id, utm, referrer. A page view loaded for a referrer that turns out
    to be YNAB's own (youneedabudget.com, the old domain) has no source, so it
    is left out.

    Page views and the old website events overlap from January to May 2025, so
    each visit counts once (D2, 29 Dec 2026): a website event is left out when
    the same visitor has a page view in the same visit, that is the same
    Amplitude session, or within web_session_timeout_minutes when either has
    no session. Only page views with a source count for this.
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
    from {{ ref('stg_snowflake__amplitude_events') }} as e
    where (e.has_gclid or e.has_fbclid or e.has_ttclid or e.has_external_referrer
        or coalesce(e.utm_source, e.event_utm_source, e.utm_medium, e.event_utm_medium, e.utm_campaign, e.utm_content, e.utm_term) is not null)
    and (
        e.event_type = '[Amplitude] Page Viewed'
        or (
            e.event_type in ('Viewed Home', 'Viewed Pricing', 'Viewed 34 Day Trial', 'Viewed Prospect Landing Page')
            and not exists (
                select 1
                from {{ ref('stg_snowflake__amplitude_events') }} as p
                where p.event_type = '[Amplitude] Page Viewed'
                    and (p.has_gclid or p.has_fbclid or p.has_ttclid or p.has_external_referrer
                        or coalesce(p.utm_source, p.utm_medium, p.utm_campaign, p.utm_content, p.utm_term) is not null)
                    and p.amplitude_id = e.amplitude_id
                    and (
                        p.amplitude_session_id = e.amplitude_session_id
                        or (
                            (p.amplitude_session_id is null or e.amplitude_session_id is null)
                            and abs(timestamp_diff(p.event_at, e.event_at, second)) < {{ var('web_session_timeout_minutes') }} * 60
                        )
                    )
            )
        )
    )
{% endmacro %}
