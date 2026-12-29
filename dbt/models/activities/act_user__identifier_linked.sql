-- Grain: one row per Amplitude ID or device ID resolved to a YNAB user.
--
-- Identity as an activity (JOB-007 AC2): the moment a visitor or device became
-- known as the user, timed at the bridge's first_linked_at (the earliest
-- sighting of the deciding evidence). The identifier's activity, including
-- what it did before the link, is the user's through activity_stream. The
-- user's own app_user_id, and identifiers that are unresolved or a tie, emit
-- nothing. anonymous_customer_id is the identifier as the stream keys it:
-- amplitude_<id> for Amplitude IDs, device_<id> for devices.

with

map_links as (
    select identifier_id, identifier_type, identifier_value, customer, match_method, match_confidence, first_linked_at
    from {{ ref('id_user_identifiers') }}
    where resolution_status = 'resolved'
        and identifier_type in ('amplitude_id', 'device_id')
),

biz_identifier_linked as (
    select
        to_hex(md5(concat('identifier_linked|', identifier_id))) as activity_id,
        first_linked_at as ts,
        'identifier_linked' as activity,
        customer,
        concat(if(identifier_type = 'amplitude_id', 'amplitude_', 'device_'), identifier_value) as anonymous_customer_id,
        to_json_string(struct(
            identifier_type,
            match_method,
            match_confidence as confidence,
            'second' as ts_precision,
            'first_evidence' as ts_source
        )) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'id_user_identifiers' as _source_table,
        identifier_id as _source_record_id
    from map_links
),

biz_activity as (
    {{ activity_stream('biz_identifier_linked') }}
)

select * from biz_activity
