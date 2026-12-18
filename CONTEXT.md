# YNAB: context

## Business

YNAB (You Need A Budget) sells a budgeting app by subscription, after a free trial, on the web and in mobile apps. Propel builds its marketing measurement setup.

## Measurement goal

Which channels and initiatives bring YNAB trials and subscriptions, and at what cost. The conversion set, glossary, entity model, channel taxonomy and attribution rules (D1–D14) are recorded in `docs/measurement-decisions.md` (JOB-003); each counts once the person named there approves it.

## Sources

Most of YNAB's data is already in YNAB's own Snowflake, so one Snowflake loader replaces separate source loaders. What the Snowflake holds and what gets loaded is in `docs/source-audit.md` (JOB-002). Whether ad platforms need their own loaders is decided after the audit (JOB-010).

| Source | What it holds | Lands in | Loader | Status |
|---|---|---|---|---|
| YNAB Snowflake | users, trials, subscriptions, app and web events, marketing data (to be confirmed) | restricted (`raw_snowflake`), hashed into analytics (`landing_snowflake`) | `pipelines/snowflake` (JOB-004) | built, routes paused until JOB-005 |

## Cloud and access

Google Cloud, `us-east4` (decision 2), folder "YNAB": `propel-ynab-rt`, `propel-ynab-restricted`, `propel-ynab-analytics`. Amp orbs of this project reach `analytics-agent` (read-only) and `infra-deploy` (Terraform) keylessly once the bootstrap is applied (`docs/bootstrap.md`). Snowflake: Timo's test user and role for now (decision 4); a production service user comes with JOB-005.

## Jobs

The job briefs live in the YNAB Space as artifacts; the order is in the "YNAB job plan" artifact. Engine also tracks YNAB at engine.propel.systems/projects/ynab.

## People

| Person | Role | Decides |
|---|---|---|
| Timo Dechau | Owner | Everything in `docs/decisions.md` and `docs/measurement-decisions.md`, schedules, salt, Snowflake scope |
| Haley Cemper (YNAB) | Head of Marketing | Success metric, channel taxonomy, which conversions marketing is judged on |
| Jason Hill (YNAB) | Marketing data lead | Conversion stages and windows, sources of truth; out most of January 2027 |
| Reema Al-Zaben (YNAB) | Marketing Operations | 2027 paid channels and spend, journey activities; point person in January 2027 |
