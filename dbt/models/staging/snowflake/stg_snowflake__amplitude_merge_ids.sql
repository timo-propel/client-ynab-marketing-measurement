-- Grain: one row per Amplitude ID merge (MERGE_IDS_211694).
--
-- Amplitude merges an Amplitude ID into another when it learns both belong to
-- one user, typically an anonymous device that later identifies as a known
-- user. In the landing table, amplitude_id is the ID that was merged away and
-- merged_amplitude_id the surviving ID that keeps the user. Staging swaps the
-- names: here merged_amplitude_id is the merged-away ID and amplitude_id the
-- survivor. Measured on the first load (30 Dec 2026): every landed
-- amplitude_id has exactly one target, and 4.1 million landed
-- merged_amplitude_id values are users' own IDs in DIM_USERS, against 4,420
-- on the other side. Events keep the Amplitude ID they were sent with, so
-- JOB-007 resolves the merged-away ID through this table. Both IDs are hashed
-- with id_type amplitude_id, the same as in events and DIM_USERS.

with

landing as (
    select * from {{ source('landing_snowflake', 'amplitude_merge_ids') }}
)

select
    amplitude_id as merged_amplitude_id,
    merged_amplitude_id as amplitude_id,
    coalesce(merge_event_time, merge_server_time) as merged_at,
    merge_server_time as received_at
from landing
where merged_amplitude_id is not null
    and amplitude_id is not null
    and merged_amplitude_id != amplitude_id
