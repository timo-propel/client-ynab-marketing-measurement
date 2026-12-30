-- Grain: one row per Amplitude event of the types JOB-003's D2 approved
-- (pipelines/snowflake/loads.yml): marketing page views, YNAB's old website
-- events while they carried UTMs (to May 2025), and ten funnel events.
--
-- Page views carry their UTMs, referring domain, page and click-ID flags from
-- event properties; the old website events carry only event_utm_source and
-- event_utm_medium. Both stay as loaded here; the activity models combine them.

with

landing as (
    select * from {{ source('landing_snowflake', 'stg_amplitude_events') }}
),

renamed as (
    select
        event_id,
        event_type,
        event_time as event_at,
        user_id,
        amplitude_id,
        device_id,
        -- Amplitude uses -1 for events outside a session.
        nullif(cast(session_id as int64), -1) as amplitude_session_id,
        {{ clean_text('platform') }} as platform,
        {{ clean_text('library') }} as library,
        {{ clean_text('os_name') }} as os_name,
        {{ clean_text('device_type') }} as device_type,
        {{ clean_text('country') }} as country,
        {{ clean_text('region') }} as region,
        {{ clean_text('language') }} as language,
        {{ clean_text('version_name') }} as app_version,
        {{ clean_text('signup_source') }} as signup_source,
        {{ clean_text('utm_source') }} as utm_source,
        {{ clean_text('utm_medium') }} as utm_medium,
        {{ clean_text('utm_campaign') }} as utm_campaign,
        {{ clean_text('utm_content') }} as utm_content,
        {{ clean_text('utm_term') }} as utm_term,
        {{ clean_text('event_utm_source') }} as event_utm_source,
        {{ clean_text('event_utm_medium') }} as event_utm_medium,
        {{ clean_text('referring_domain') }} as referring_domain,
        {{ clean_text('page_domain') }} as page_domain,
        {{ clean_text('page_path') }} as page_path,
        coalesce(has_gclid, false) as has_gclid,
        coalesce(has_fbclid, false) as has_fbclid,
        coalesce(has_ttclid, false) as has_ttclid,
        server_received_time as received_at
    from landing
)

select
    *,
    -- YNAB's own domains are not a source (D8): ynab.com, its old domain
    -- youneedabudget.com, and their subdomains.
    referring_domain is not null
        and not regexp_contains(referring_domain, r'(^|\.)(ynab|youneedabudget)\.com$') as has_external_referrer
from renamed
