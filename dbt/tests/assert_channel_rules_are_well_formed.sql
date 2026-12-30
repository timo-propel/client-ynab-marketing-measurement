-- The channel rules decide one channel per touchpoint and read only fields
-- their touchpoints have: no two active rules of a rule_set share a priority,
-- regex and equals conditions have a pattern, survey rules read only the
-- answer and web rules never do, referral rules have no conditions, and no
-- pattern holds a backslash.

with

rules as (
    select rule_id, rule_set, priority
    from {{ ref('ref_channel_rules') }}
    where is_active
),

conditions as (
    select c.rule_id, r.rule_set, c.field, c.operator, c.pattern
    from {{ ref('ref_channel_rule_conditions') }} as c
    inner join rules as r on r.rule_id = c.rule_id
)

select rule_set as subject, 'shared_priority' as reason
from rules
group by rule_set, priority
having count(*) > 1

union all

select rule_id, 'missing_pattern'
from conditions
where operator in ('equals', 'regex') and pattern is null

union all

select rule_id, 'field_not_in_rule_set'
from conditions
where (rule_set = 'survey') != (field = 'answer')
    or rule_set = 'referral'

union all

-- No backslashes: dbt writes unit-test fixtures as BigQuery string literals
-- without escaping them. Use [.] for a literal dot and (^|[^a-z]) for a word edge.
select rule_id, 'backslash_in_pattern'
from conditions
where strpos(pattern, '\\') > 0
