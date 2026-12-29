# YNAB: agent instructions

This repo builds YNAB's marketing measurement setup on the Prosper pattern: Google Cloud, Terraform, scheduled Cloud Run jobs, salted ID hashing, dbt on BigQuery. The data comes from YNAB's Snowflake. Read `CONTEXT.md` for the business and `docs/decisions.md` before changing infrastructure or data handling.

Propel's skills and principles come from the `propel-library` MCP (`list_skills`, `get_skill`, `get_principle`). Apply them; never copy their text into this repo, PRs or comments. Relevant skills: `add-scheduled-job`, `add-source-loader`, `id-hashing-and-field-lists`, `data-checks`, `dbt-modelling`, `managing-jobs`.

## Do without asking

- Write code, tests and docs; open, merge and deploy pull requests once checks pass.
- Plan and apply Terraform in `infrastructure/main` within the limits in `docs/decisions.md`.
- Create new schedules paused; run jobs manually on fake or approved data.
- Query YNAB's Snowflake read-only from an orb for counts, schemas and checks on the tables in `docs/source-audit.md`.

## Ask Timo first

- Switching a schedule on so it runs on real data.
- Anything touching restricted data, the hashing salt or secrets.
- Reading Snowflake tables outside `docs/source-audit.md`.
- Changing `infrastructure/bootstrap` (Timo applies it).
- Anything leaving Propel's projects, and changing a decision in `docs/decisions.md`.

## dbt conventions

Folders and names follow Prosper's dbt conventions, so both clients read the same (JOB-006). Where the `dbt-modelling` skill differs, this table wins.

| Folder | Builds into | Names | Holds |
|---|---|---|---|
| `models/staging/<source>/` | `staging`, views | `stg_<source>__<entity>` | Casts and renames of one declared source |
| `models/activities/` | `core`, tables | `act_user__<activity>`, `user_stream` | Activity Schema v2 activities from the `activity_stream` macro, and their union |
| `models/core/` | `core`, tables | `dim_<entity>`, `id_<what it maps>` | Entities, and the identity bridge from hashed identifiers to users (JOB-007) |
| `models/touchpoint/` | `core`, tables | `touchpoint_spine`, `touchpoints`, `touchpoint_<what it adds>` | Touchpoints and their channel classification (JOB-008) |
| `models/reporting/` | `reporting`, tables | `<subject>_<grain>`, no `analytics_` prefix | Reporting models for an approved need |

Seeds in `dbt/seeds/` build into `core` and are named `ref_<what>`; mapping rules live there so people review CSV rows, not SQL (D13). Schema YAML is one shared file per folder (`_<folder>__models.yml`, `_activities.yml`). Every `act_user__` model lists its `feature_json` keys in `meta.feature_json`. dbt unit tests need built upstream relations, so they run in `dbt build` on the scheduled route, not from orbs.

## Rules

- Never print or commit secret values, raw emails, raw IDs or row data, from Snowflake or anywhere else. Snowflake credentials come only from Amp secrets (orbs) or Secret Manager (jobs); never ask for them in a thread.
- Keep logs and run records to counts and fixed failure codes.
- Tests and checks decide when a task is done:
  - `~/.venvs/ynab-dbt/bin/python dbt/parse_local.py`
  - `tofu -chdir=infrastructure/<root> init -backend=false && tofu -chdir=infrastructure/<root> validate`
  - `tofu -chdir=infrastructure/modules/scheduled_job test`
  - `python3 -m unittest discover -s tests` in each job or pipeline folder.
