{#
    The Activity Schema v2 columns of every act_user__ model, in order, so a
    union of them is user_stream.

    `relation` names a CTE with one row per activity and the columns
    activity_id, ts, activity, customer, anonymous_customer_id, feature_json
    (JSON string), revenue_impact, link, and the lineage columns _source_table
    and _source_record_id.

    customer is the given customer, else the YNAB user the row's Amplitude ID
    (anonymous_customer_id amplitude_<id>) resolves to in id_user_identifiers
    (JOB-007), so a visitor's activity before sign-up, or on a device Amplitude
    merged later, joins the user's stream. Unresolved and ambiguous visitors
    keep customer NULL.

    Adds activity_occurrence (1 for the customer's first instance of the
    activity, by ts) and activity_repeated_at (ts of their next instance, NULL
    for the last). Rows without a customer count per anonymous_customer_id.
#}
{% macro activity_stream(relation) %}
    select
        a.activity_id,
        a.ts,
        a.activity,
        coalesce(a.customer, i.customer) as customer,
        a.anonymous_customer_id,
        a.feature_json,
        a.revenue_impact,
        a.link,
        row_number() over by_customer as activity_occurrence,
        lead(a.ts) over by_customer as activity_repeated_at,
        a._source_table,
        a._source_record_id
    from {{ relation }} as a
    left join {{ ref('id_user_identifiers') }} as i
        on a.customer is null
        and i.identifier_type = 'amplitude_id'
        and concat('amplitude_', i.identifier_value) = a.anonymous_customer_id
    window by_customer as (
        partition by coalesce(a.customer, i.customer, a.anonymous_customer_id), a.activity
        order by a.ts, a.activity_id
    )
{% endmacro %}
