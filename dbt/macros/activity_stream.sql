{#
    The Activity Schema v2 columns of every act_user__ model, in order, so a
    union of them is user_stream.

    `relation` names a CTE with one row per activity and the columns
    activity_id, ts, activity, customer, anonymous_customer_id, feature_json
    (JSON string), revenue_impact, link, and the lineage columns _source_table
    and _source_record_id.

    Adds activity_occurrence (1 for the customer's first instance of the
    activity, by ts) and activity_repeated_at (ts of their next instance, NULL
    for the last). Rows without a customer count per anonymous_customer_id.
#}
{% macro activity_stream(relation) %}
    select
        activity_id,
        ts,
        activity,
        customer,
        anonymous_customer_id,
        feature_json,
        revenue_impact,
        link,
        row_number() over by_customer as activity_occurrence,
        lead(ts) over by_customer as activity_repeated_at,
        _source_table,
        _source_record_id
    from {{ relation }}
    window by_customer as (
        partition by coalesce(customer, anonymous_customer_id), activity
        order by ts, activity_id
    )
{% endmacro %}
