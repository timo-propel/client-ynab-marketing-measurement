{#
    Trims a text value and makes blanks and Amplitude's placeholders ("EMPTY",
    "(none)", "null") NULL, so "not set" has one spelling. Keeps the case: the
    channel rules (JOB-008) see the raw value.
#}
{% macro clean_text(column) -%}
    if(lower(trim({{ column }})) in ('', 'empty', '(none)', 'none', 'null', 'undefined'), null, trim({{ column }}))
{%- endmacro %}
