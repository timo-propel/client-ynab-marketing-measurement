{#
    Fails on every row whose activity is not the one its model holds: the part
    of the model name after "__", such as trial_started for
    act_user__trial_started. Lets the shared columns in _activities.yml test
    each model's own value.
#}
{% test activity_matches_model_name(model, column_name) %}
    {%- set activity_name = model.identifier.split('__')[-1] -%}
    select {{ column_name }}
    from {{ model }}
    where {{ column_name }} is null or {{ column_name }} != '{{ activity_name }}'
{% endtest %}
