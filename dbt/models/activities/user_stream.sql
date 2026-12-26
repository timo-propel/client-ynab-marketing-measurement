-- Grain: one row per user activity (activity_id)
--
-- Every act_user__ model (the activity_models var), unioned: one user-anchored
-- history, where attribution and reporting read conversions and journeys
-- alike. Each model already has the same columns from the activity_stream
-- macro, so activity_occurrence and activity_repeated_at count per activity
-- and customer as built there.

{% for model in var('activity_models') %}
select * from {{ ref(model) }}
{% if not loop.last %}union all{% endif %}
{% endfor %}
