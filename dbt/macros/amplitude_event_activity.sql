{#
    The whole model for an activity that is one Amplitude funnel event (D2):
    one row per event of `event_type`, named `activity`.

    customer is the event's user (hashed YNAB user ID), NULL before sign-up;
    anonymous_customer_id is amplitude_<hashed Amplitude ID>, the link JOB-007
    uses to join pre-signup visits to the user. Features: platform (iOS, Web,
    Android) and how exact ts is.
#}
{% macro amplitude_event_activity(activity, event_type) %}
with

map_events as (
    select event_id, event_at, user_id, amplitude_id, platform
    from {{ ref('stg_snowflake__amplitude_events') }}
    where event_type = '{{ event_type }}'
),

biz_events as (
    select
        to_hex(md5(concat('{{ activity }}|', event_id))) as activity_id,
        event_at as ts,
        '{{ activity }}' as activity,
        user_id as customer,
        concat('amplitude_', amplitude_id) as anonymous_customer_id,
        to_json_string(struct(platform, 'second' as ts_precision, 'observed' as ts_source)) as feature_json,
        cast(null as float64) as revenue_impact,
        cast(null as string) as link,
        'stg_amplitude_events' as _source_table,
        event_id as _source_record_id
    from map_events
),

biz_activity as (
    {{ activity_stream('biz_events') }}
)

select * from biz_activity
{% endmacro %}
