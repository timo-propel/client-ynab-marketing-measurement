# YNAB marketing measurement

YNAB's marketing measurement on the Prosper setup: Google Cloud, Terraform, scheduled Cloud Run jobs, salted ID hashing and dbt on BigQuery, with data loaded from YNAB's Snowflake.

```text
AGENTS.md        what agents may do alone
CONTEXT.md       business, sources, people
docs/            decisions, bootstrap, adding a job
infrastructure/  bootstrap (Timo, once) and main (agent) Terraform, scheduled_job module
jobs/            one folder per scheduled job image
pipelines/       loader code, one folder per source
dbt/             models: staging, activities, core, reporting, serving
.agents/         orb setup and keyless Google access
```

Start with `docs/decisions.md`, then `docs/bootstrap.md`.
