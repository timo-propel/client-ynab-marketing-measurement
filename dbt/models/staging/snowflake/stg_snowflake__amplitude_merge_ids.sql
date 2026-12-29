-- Grain: one row per Amplitude ID merge (MERGE_IDS_211694).
--
-- Amplitude merges an Amplitude ID into another when it learns both belong to
-- one user, typically an anonymous device that later identifies as a known
-- user. merged_amplitude_id is the ID that was merged; amplitude_id is the ID
-- it was merged into, which keeps the user. Events keep the Amplitude ID they
-- were sent with, so JOB-007 resolves the merged ID through this table.
-- Both IDs are hashed with id_type amplitude_id, the same as in events and
-- DIM_USERS.

with

landing as (
    select * from {{ source('landing_snowflake', 'amplitude_merge_ids') }}
)

select
    merged_amplitude_id,
    amplitude_id,
    coalesce(merge_event_time, merge_server_time) as merged_at,
    merge_server_time as received_at
from landing
where merged_amplitude_id is not null
    and amplitude_id is not null
    and merged_amplitude_id != amplitude_id
