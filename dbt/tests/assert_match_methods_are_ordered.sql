-- id_user_identifiers takes one method per precedence and identifier type, so
-- two methods of one type never share a precedence, and a method is listed
-- once per type.
select identifier_type, 'shared_precedence' as failure, cast(precedence as string) as value
from {{ ref('ref_identity_match_methods') }}
group by identifier_type, precedence
having count(*) > 1

union all
select identifier_type, 'duplicate_method', match_method
from {{ ref('ref_identity_match_methods') }}
group by identifier_type, match_method
having count(*) > 1
