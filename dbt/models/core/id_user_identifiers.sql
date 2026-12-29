-- Grain: one row per hashed identifier per namespace (identifier_type)
--
-- The identifier -> person bridge (JOB-007 AC1). The person is the YNAB user
-- (D4), so customer is dim_users.customer. Each identifier takes the
-- candidates of its highest-precedence match method with any evidence
-- (ref_identity_match_methods; lower wins) and resolves only when that method
-- names exactly one candidate and the candidate is a known user. Two
-- candidates are a tie (ambiguous); weaker methods never break a tie. Weaker
-- evidence that names someone else sets has_conflicting_evidence. Every
-- aggregate is order-free, so the same inputs in any order resolve the same.
--
-- One identifier maps to at most one person, at every time. first_linked_at
-- is the earliest sighting of the deciding evidence: when the link became
-- observable. A link attaches the identifier's earlier activity too, since
-- Amplitude merges and sign-ups are what make a visitor known.

with

map_methods as (
    select identifier_type, match_method, cast(precedence as int64) as precedence, confidence
    from {{ ref('ref_identity_match_methods') }}
),

map_evidence as (
    select
        e.identifier_id,
        e.evidence_id,
        e.match_method,
        m.precedence,
        e.candidate_key,
        e.candidate_customer,
        e.first_seen_at
    from {{ ref('id_identifier_evidence') }} as e
    left join map_methods as m
        on m.identifier_type = e.identifier_type and m.match_method = e.match_method
),

map_identifiers as (
    select
        identifier_id,
        identifier_type,
        identifier_value,
        -- Comma lists, deduplicated and sorted in biz_identifiers.
        string_agg(source_tables, ',') as source_table_lists,
        sum(sighting_count) as sighting_count,
        min(first_seen_at) as first_seen_at,
        max(last_seen_at) as last_seen_at,
        -- At most one observed row per identifier (no candidate key).
        max(if(candidate_key is null, evidence_id, null)) as observed_evidence_id
    from {{ ref('id_identifier_evidence') }}
    group by identifier_id, identifier_type, identifier_value
),

-- A method missing from the seed has no precedence and never links.
idr_best as (
    select identifier_id, min(precedence) as precedence
    from map_evidence
    where candidate_key is not null and precedence is not null
    group by identifier_id
),

idr_winners as (
    select
        e.identifier_id,
        e.precedence,
        -- One method per precedence and identifier type (tested on the seed).
        max(e.match_method) as match_method,
        count(distinct e.candidate_key) as candidate_count,
        if(count(distinct e.candidate_key) = 1, max(e.candidate_key), null) as candidate_key,
        if(count(distinct e.candidate_key) = 1, max(e.candidate_customer), null) as candidate_customer,
        if(count(distinct e.candidate_key) = 1, max(e.evidence_id), null) as evidence_id,
        min(e.first_seen_at) as first_linked_at
    from map_evidence as e
    inner join idr_best as b
        on b.identifier_id = e.identifier_id and b.precedence = e.precedence
    where e.candidate_key is not null
    group by e.identifier_id, e.precedence
),

idr_conflicts as (
    select w.identifier_id
    from idr_winners as w
    inner join map_evidence as o
        on o.identifier_id = w.identifier_id
        and o.precedence > w.precedence
        and o.candidate_key is not null
        and o.candidate_key != w.candidate_key
    group by w.identifier_id
),

biz_identifiers as (
    select
        i.identifier_id,
        i.identifier_type,
        i.identifier_value,
        if(w.candidate_count = 1, w.candidate_customer, null) as customer,
        case
            when w.identifier_id is null then 'unresolved'
            when w.candidate_count > 1 then 'ambiguous'
            when w.candidate_customer is not null then 'resolved'
            else 'unresolved'
        end as resolution_status,
        case
            when w.identifier_id is null then 'no_linking_evidence'
            when w.candidate_count > 1 then 'tie'
            when w.candidate_customer is not null then 'unique_candidate'
            else 'candidate_not_a_person'
        end as resolution_reason,
        w.match_method,
        m.confidence as match_confidence,
        coalesce(w.candidate_count, 0) as candidate_count,
        c.identifier_id is not null as has_conflicting_evidence,
        -- The deciding evidence row; NULL for a tie, whose candidates are all
        -- the identifier's rows in id_identifier_evidence.
        if(w.identifier_id is null, i.observed_evidence_id, w.evidence_id) as evidence_id,
        array_to_string(array(
            select distinct source_table
            from unnest(split(i.source_table_lists, ',')) as source_table
            order by source_table
        ), ',') as source_tables,
        i.sighting_count,
        i.first_seen_at,
        i.last_seen_at,
        if(w.candidate_count = 1 and w.candidate_customer is not null, w.first_linked_at, null) as first_linked_at
    from map_identifiers as i
    left join idr_winners as w
        on w.identifier_id = i.identifier_id
    left join idr_conflicts as c
        on c.identifier_id = i.identifier_id
    left join map_methods as m
        on m.identifier_type = i.identifier_type and m.match_method = w.match_method
)

select * from biz_identifiers
