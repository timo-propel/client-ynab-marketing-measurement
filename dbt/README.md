# dbt

YNAB models on BigQuery `propel-ynab-analytics` in `us-east4`. Models build into exactly `staging`, `core`, `reporting` and `serving` (see `macros/generate_schema_name.sql`).

Models follow the Propel Library's `dbt-modelling` skill and Prosper's conventions; nothing is ported from Prosper or Propel Data.

## Offline parse (no credentials)

```bash
~/.venvs/ynab-dbt/bin/python dbt/parse_local.py
```

## Against BigQuery

In an orb, `.agents/setup` points Google clients at the read-only `analytics-agent`. Builds run as the scheduled `dbt-build` job, not from orbs.
