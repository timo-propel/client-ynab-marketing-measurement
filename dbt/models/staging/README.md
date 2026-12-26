# Staging

One view per landing table, `stg_<source>__<entity>`, in a folder per source with one shared `_<source>__models.yml`: casts, renames and parsing at the source boundary. Reads only `landing_*` datasets, whose IDs are already hashed.

`snowflake/` holds YNAB's Snowflake tables (JOB-004): users, subscriptions, Amplitude events and referrals (JOB-006), and ad spend (JOB-010). Blank text and Amplitude's placeholders become NULL (`macros/clean_text.sql`); numbers that count become INT64.
