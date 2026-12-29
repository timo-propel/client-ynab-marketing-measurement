-- Classification neither drops nor fans out touchpoints: one row per
-- touchpoint_id present in only one of the two models or more than once in the
-- classification.

with

touchpoints as (
    select touchpoint_id from {{ ref('touchpoints') }}
),

classified as (
    select touchpoint_id, count(*) as row_count
    from {{ ref('touchpoint_classification') }}
    group by touchpoint_id
)

select
    coalesce(t.touchpoint_id, c.touchpoint_id) as touchpoint_id,
    case
        when c.touchpoint_id is null then 'missing_classification'
        when t.touchpoint_id is null then 'classification_without_touchpoint'
        else 'fan_out'
    end as reason
from touchpoints as t
full outer join classified as c on c.touchpoint_id = t.touchpoint_id
where t.touchpoint_id is null
    or c.touchpoint_id is null
    or c.row_count > 1
