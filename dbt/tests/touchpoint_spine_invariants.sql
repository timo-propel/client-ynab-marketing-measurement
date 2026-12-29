-- Cross-field rules of the touchpoint-spine/1.0 contract, one row per
-- violation. Single-field shape (enums, not_null, unique touchpoint_id) is in
-- the column tests of _touchpoint__models.yml.

with spine as (
    select * from {{ ref('touchpoint_spine') }}
)

-- Every row is a marketing touchpoint, a candidate or a conversion.
select touchpoint_id, 'no_classification_flag' as reason
from spine
where not (marketing_tp or marketing_tp_candidate or conversion_tp)

union all
-- TP002: marketing and candidate are exclusive.
select touchpoint_id, 'marketing_and_candidate_overlap'
from spine
where marketing_tp and marketing_tp_candidate

union all
-- TP003: a candidate fails a conditional rule, isn't marketing and isn't eligible.
select touchpoint_id, 'candidate_shape'
from spine
where marketing_tp_candidate
    and (marketing_tp or marketing_rule_id is null or marketing_rule_form != 'conditional'
        or attribution_eligible or array_length(marketing_tp_failed_conditions) = 0)

union all
-- Failed conditions only on candidates (an absent array is empty in BigQuery).
select touchpoint_id, 'failed_conditions_outside_candidate'
from spine
where not marketing_tp_candidate and array_length(marketing_tp_failed_conditions) > 0

union all
-- TP004: conversion name and rule exactly when conversion_tp.
select touchpoint_id, 'conversion_fields_mismatch'
from spine
where conversion_tp != (conversion_tp_name is not null)
    or conversion_tp != (conversion_rule_id is not null)

union all
-- TP007: a conversion is never attribution eligible.
select touchpoint_id, 'conversion_attribution_eligible'
from spine
where conversion_tp and attribution_eligible

union all
-- A marketing rule id and form exactly for marketing rows and candidates.
select touchpoint_id, 'marketing_rule_mismatch'
from spine
where (marketing_tp or marketing_tp_candidate) != (marketing_rule_id is not null)
    or (marketing_tp or marketing_tp_candidate) != (marketing_rule_form is not null)

union all
-- TP005: resolved identity carries a user and is attributable; otherwise neither.
select touchpoint_id, 'identity_resolution_mismatch'
from spine
where (identity_status = 'resolved') != (user_id is not null)
    or (identity_status = 'resolved') != is_attributable

union all
-- Anonymous or ambiguous identity carries an anon_id.
select touchpoint_id, 'anonymous_without_anon_id'
from spine
where identity_status in ('anonymous_only', 'ambiguous') and anon_id is null

union all
-- TP006: eligible only as a resolved, valid-time, marketing-only touchpoint.
select touchpoint_id, 'attribution_eligible_shape'
from spine
where attribution_eligible
    and not (marketing_tp and not marketing_tp_candidate and not conversion_tp
        and identity_status = 'resolved' and timestamp_status = 'valid')

union all
-- A valid timestamp has a time; a missing one has none.
select touchpoint_id, 'timestamp_status_mismatch'
from spine
where (timestamp_status = 'valid' and touchpoint_ts is null)
    or (timestamp_status = 'missing' and touchpoint_ts is not null)
