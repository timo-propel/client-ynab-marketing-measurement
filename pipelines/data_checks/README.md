# Data checks

`data_checks.py` is the producer for the per-table checks Engine shows: freshness, row volume, conversions and channel mix. Thresholds live in [`checks.yml`](checks.yml), one entry per table; every table lists all four checks as applicable (with ranges), `not-applicable` or `unconfigured`.

It reads BigQuery table metadata only (`tables.get`: last modified time and row count). It runs no queries and reads no rows, so the same producer covers restricted and analytics tables. A missing table or value is `unknown` with reason `missing-value`, never 0. Output is JSON with table IDs, the filling workload, values, ranges and statuses only.

Covers the Snowflake raw and landing tables (JOB-004). Not deployed: until Engine's intake is defined, it runs from an orb, restricted tables as `infra-deploy` and analytics tables as `analytics-agent`.
