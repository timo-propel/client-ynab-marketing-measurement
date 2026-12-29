-- JOB-007 AC1: id_user_identifiers names a user exactly when it is resolved,
-- every YNAB user is a person whose own app_user_id resolves to themself (no
-- orphan persons), and act_user__identifier_linked holds one row per resolved
-- Amplitude or device ID, for the same user. Unique identifier_id and the
-- relationship to dim_users are column tests.
select 'customer_without_resolved_status' as failure, count(*) as row_count
from {{ ref('id_user_identifiers') }}
where (customer is not null) != (resolution_status = 'resolved')
having count(*) > 0

union all
select 'user_not_its_own_person', count(*)
from {{ ref('dim_users') }} as u
left join {{ ref('id_user_identifiers') }} as i
    on i.identifier_type = 'app_user_id' and i.identifier_value = u.customer
where i.customer is distinct from u.customer
having count(*) > 0

union all
select 'identifier_linked_differs_from_bridge', count(*)
from (
    select identifier_id, customer
    from {{ ref('id_user_identifiers') }}
    where resolution_status = 'resolved' and identifier_type in ('amplitude_id', 'device_id')
) as b
full join (
    select _source_record_id as identifier_id, customer
    from {{ ref('act_user__identifier_linked') }}
) as l
    on l.identifier_id = b.identifier_id
where b.identifier_id is null or l.identifier_id is null or l.customer != b.customer
having count(*) > 0
