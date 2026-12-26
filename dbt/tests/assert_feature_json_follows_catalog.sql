-- Every user_stream row's feature_json has exactly the keys its activity's
-- catalog entry lists (meta.feature_json of its act_user__ model), each of the
-- listed JSON type or null. An activity without a catalog entry fails too, so
-- a new key or activity needs its catalog entry in the same change (AC4).
{% set catalog = [] %}
{% if execute %}
    {% for node in graph.nodes.values() if node.resource_type == 'model' and node.name.startswith('act_user__') %}
        {% for key, type in ((node.config.meta or {}).get('feature_json') or {}).items() %}
            {% do catalog.append((node.name, key, type)) %}
        {% endfor %}
    {% endfor %}
{% endif %}

with

expected as (
    -- One 'model|key|type' entry per catalog key, as one literal.
    select
        split(entry, '|')[offset(0)] as model,
        split(entry, '|')[offset(1)] as key,
        split(entry, '|')[offset(2)] as type
    from unnest(split('{{ catalog | map("join", "|") | join(",") }}', ',')) as entry
    where entry != ''
),

parsed as (
    select activity_id, concat('act_user__', activity) as model, parse_json(feature_json, wide_number_mode => 'round') as j
    from {{ ref('user_stream') }}
),

actual as (
    select p.activity_id, p.model, k as key, json_type(p.j[k]) as type
    from parsed as p, unnest(json_keys(p.j, 1)) as k
),

failures as (
    -- Keys the catalog doesn't list, or with another type.
    select a.model, a.key, if(e.key is null, 'unlisted_key', 'wrong_type') as failure, count(*) as row_count
    from actual as a
    left join expected as e
        on e.model = a.model and e.key = a.key
    where e.key is null or (a.type != e.type and a.type != 'null')
    group by 1, 2, 3

    union all

    -- Listed keys the row lacks.
    select p.model, e.key, 'missing_key', count(*)
    from parsed as p
    inner join expected as e
        on e.model = p.model
    where e.key not in unnest(json_keys(p.j, 1))
    group by 1, 2, 3

    union all

    -- Activities without a catalog entry.
    select p.model, cast(null as string), 'no_catalog_entry', count(*)
    from parsed as p
    where p.model not in (select model from expected)
    group by 1, 2, 3
)

select * from failures
