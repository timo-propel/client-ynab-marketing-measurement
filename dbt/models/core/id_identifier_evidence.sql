-- Grain: one row per identifier x match method x candidate key
--
-- Every sighting of a hashed identifier, rolled up by what it says about the
-- identifier's person, the YNAB user (D4). A sighting that names a user is
-- evidence for that candidate; one that names none is an `observed` row.
-- id_user_identifiers decides between candidates by the precedence in
-- ref_identity_match_methods.
--
-- Namespaces: app_user_id (the person key itself), amplitude_id (web and app
-- visitors) and device_id. No email is loaded (JOB-002 dropped emails).
--
-- candidate_key is the user the evidence names, or, for a merge or shared
-- device whose own user is not exactly one known user, the merge target or
-- device itself. Then candidate_customer is NULL and the evidence links no one.

with

map_users as (
    select
        user_id,
        amplitude_id,
        last_device_id,
        created_at,
        coalesce(last_activity_at, created_at) as last_seen_at
    from {{ ref('stg_snowflake__users') }}
),

map_events as (
    select
        e.amplitude_id,
        e.device_id,
        e.user_id,
        -- NULL when the event names a user DIM_USERS doesn't have (yet).
        u.user_id as known_user_id,
        e.event_at
    from {{ ref('stg_snowflake__amplitude_events') }} as e
    left join map_users as u
        on u.user_id = e.user_id
),

map_merges as (
    select merged_amplitude_id, amplitude_id, merged_at
    from {{ ref('stg_snowflake__amplitude_merge_ids') }}
),

-- Who an Amplitude ID or a device belongs to by direct evidence (DIM_USERS
-- or an event with a user ID): the user when exactly one, and that one is
-- known. Merges and shared devices pass the user on from here.
map_direct_links as (
    select 'amplitude_id' as identifier_type, amplitude_id as identifier_value, user_id, user_id as known_user_id, created_at as seen_at
    from map_users
    where amplitude_id is not null
    union all
    select 'amplitude_id', amplitude_id, user_id, known_user_id, event_at
    from map_events
    where amplitude_id is not null and user_id is not null
    union all
    select 'device_id', last_device_id, user_id, user_id, last_seen_at
    from map_users
    where last_device_id is not null
    union all
    select 'device_id', device_id, user_id, known_user_id, event_at
    from map_events
    where device_id is not null and user_id is not null
),

map_direct_owner as (
    select
        identifier_type,
        identifier_value,
        if(count(distinct user_id) = 1, max(known_user_id), null) as customer,
        min(seen_at) as first_seen_at
    from map_direct_links
    group by identifier_type, identifier_value
),

idr_sightings as (
    -- A YNAB user ID is its own person.
    select 'app_user_id' as identifier_type, user_id as identifier_value, 'dim_users' as source_table,
        created_at as seen_at, 'user_id' as match_method, user_id as candidate_key, user_id as candidate_customer
    from map_users

    union all
    select 'amplitude_id', amplitude_id, 'dim_users', created_at, 'ynab_user_record', user_id, user_id
    from map_users
    where amplitude_id is not null

    union all
    select 'amplitude_id', amplitude_id, 'stg_amplitude_events', event_at,
        if(user_id is null, 'observed', 'amplitude_event_user'), user_id, known_user_id
    from map_events
    where amplitude_id is not null

    -- The merged ID takes the user of the ID it was merged into; the target
    -- itself is an identifier too.
    union all
    select 'amplitude_id', m.merged_amplitude_id, 'amplitude_merge_ids', m.merged_at, 'amplitude_merge',
        coalesce(o.customer, concat('amplitude_id|', m.amplitude_id)), o.customer
    from map_merges as m
    left join map_direct_owner as o
        on o.identifier_type = 'amplitude_id' and o.identifier_value = m.amplitude_id
    union all
    select 'amplitude_id', amplitude_id, 'amplitude_merge_ids', merged_at, 'observed', cast(null as string), cast(null as string)
    from map_merges

    -- An anonymous event's Amplitude ID takes the user of its device, from
    -- when both were seen.
    union all
    select 'amplitude_id', e.amplitude_id, 'stg_amplitude_events', greatest(e.event_at, o.first_seen_at), 'amplitude_shared_device',
        coalesce(o.customer, concat('device_id|', e.device_id)), o.customer
    from map_events as e
    inner join map_direct_owner as o
        on o.identifier_type = 'device_id' and o.identifier_value = e.device_id
    where e.user_id is null and e.amplitude_id is not null

    union all
    select 'device_id', device_id, 'stg_amplitude_events', event_at,
        if(user_id is null, 'observed', 'amplitude_event_user'), user_id, known_user_id
    from map_events
    where device_id is not null

    union all
    select 'device_id', last_device_id, 'dim_users', last_seen_at, 'ynab_user_last_device', user_id, user_id
    from map_users
    where last_device_id is not null
),

biz_evidence as (
    select
        to_hex(md5(concat(identifier_type, '|', identifier_value, '|', match_method, '|', coalesce(candidate_key, '')))) as evidence_id,
        to_hex(md5(concat(identifier_type, '|', identifier_value))) as identifier_id,
        identifier_type,
        identifier_value,
        match_method,
        candidate_key,
        -- Equal for every sighting of one candidate key.
        max(candidate_customer) as candidate_customer,
        string_agg(distinct source_table, ',' order by source_table) as source_tables,
        count(*) as sighting_count,
        min(seen_at) as first_seen_at,
        max(seen_at) as last_seen_at
    from idr_sightings
    group by identifier_type, identifier_value, match_method, candidate_key
)

select * from biz_evidence
