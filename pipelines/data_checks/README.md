# Data checks

`data_checks.py` is the producer for the per-table checks Engine shows: freshness, row volume, conversions and channel mix. Thresholds live in [`checks.yml`](checks.yml), one entry per table; every table lists all four checks as applicable (with ranges), `not-applicable` or `unconfigured`.

It reads BigQuery table metadata (`tables.get`: last modified time and row count) and reads no rows, so the same producer covers restricted and analytics tables.

Freshness is normally the hours since the table last changed. A table loaded by a rolling window changes on every run, even when the source sent no new day, so for the ad spend tables freshness is the hours since the end of the newest day in `newest_date_column` (JOB-010). That is one `SELECT MAX(date)` per table, allowed only on analytics tables, which hold no person-level data. A silent Fivetran connector then shows as a warning after 50 hours and a failure after 74. A missing table or value is `unknown` with reason `missing-value`, never 0. Output is JSON with table IDs, the filling workload, values, ranges and statuses only.

Covers the Snowflake raw and landing tables (JOB-004). It runs as the `data-checks` Cloud Run job, created paused (JOB-010), and prints its JSON to the job log until Engine's intake is defined. Its account reads analytics and, in `raw_snowflake`, only table metadata (`roles/bigquery.metadataViewer`, Timo, 30 Dec 2026): size and last modified time, never rows. From an orb it runs as `analytics-agent`.
