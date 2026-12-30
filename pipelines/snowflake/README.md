# Snowflake loader

Status: built, with both routes to be created paused. The scheduled route can't reach Snowflake until JOB-005 sets up production access. The one-time sync from the YNAB legacy runner (decision 10) hasn't run yet.

`snowflake_loader.py` loads the eight tables in [`field_lists/`](field_lists) from YNAB's Snowflake. Tables with person IDs land in `propel-ynab-restricted.raw_snowflake`, and `id_hashing.py` copies them to `propel-ynab-analytics.landing_snowflake` with every ID column salted and hashed (decision 5). The three ad spend tables have no person IDs, so the loader writes them straight to `landing_snowflake`.

## How each table is read

[`loads.yml`](loads.yml) sets each table's mode:

| Table | Mode | Window | History from |
| --- | --- | --- | --- |
| `dim_users`, `subscriptions`, `fact_referrals` | snapshot: the whole table replaces the landing table | none | all |
| `amplitude_merge_ids` | window on `merge_server_time` | last 3 days | 2021-01-01 |
| `stg_amplitude_events` | window on `event_time`, approved event types only | last 3 days | 2025-01-01 |
| `agg_daily_paid_ad_campaigns`, `google_ads_daily`, `facebook_ads_daily` | window on `date` | last 30 days, because Fivetran restates recent days | 2022 (Google Ads 2004) |

## Which events load

JOB-003's decision D2 (Timo, 25 Dec 2026) sets the event types in `loads.yml`. Nothing else in the 13.4 billion rows is read:

- `[Amplitude] Page Viewed`, only when the event properties carry a UTM (`utm_source`, `_medium`, `_campaign`, `_content`, `_term`), a click ID (`gclid`, `fbclid`, `ttclid`), or a `referring_domain` that isn't `ynab.com` or one of its subdomains. Blank values and Amplitude's `EMPTY` count as unset.
- YNAB's old website events `Viewed Home`, `Viewed Pricing`, `Viewed 34 Day Trial` and `Viewed Prospect Landing Page`, only before 1 Jun 2025 and only with `event_utm_source` set.
- Ten funnel events, unfiltered: `Clicked Sign Up`, `Clicked Create User Account`, `Completed Sign Up`, `Started Trial`, `Created New Budget`, `Completed Onboarding Checklist`, `Purchased Subscription`, `Canceled Subscription`, `Lapsed Apple Subscription`, `Changed Subscription Status`.

Session events and `[Amplitude] Application Installed` aren't loaded; JOB-006 builds sessions from the page views. At about 600,000 rows a month, one window covers the whole history (`max_days: 800`).

Eight paths of `event_properties` load as flat fields (`derived_fields` in the field list): the five UTMs, `referring_domain`, `page_domain` and `page_path`. `gclid`, `fbclid` and `ttclid` load only as `has_gclid`, `has_fbclid` and `has_ttclid`. The field list check refuses the page URL, page location, page title and referrer paths, and any click ID as text. No other nested property is read, and no advertising IDs.

- **Domains** keep the lowercased host. IP literals become null, because IP addresses never load (decision 6).
- **Page paths** keep the path only, without query string or fragment. Segments that may carry a personal token become `:token`: a segment after `invite`, `reset`, `password`, `confirm`, `verify`, `token`, `unsubscribe`, `referral`, `r`, `gift`, `redeem`, `join`, `accept`, `share`, `users`, `u`, `family` or `email`, and any email-like value, UUID, number of six or more digits, run of 12 or more characters mixing letters and digits, or mixed-case segment of 16 or more characters with a digit. Lowercase hyphenated slugs such as `34-day-free-trial` stay readable: the first report (29 Dec 2026) showed a broader rule masking one landing page with 581,124 views. Referral codes count as tokens: each is tied to one user.
- **An email-like UTM value becomes null and is counted** (Timo, 25 Dec 2026, via JOB-003), so one newsletter link can't stop every daily load. An IP-like UTM value is treated the same way, after the sync of 29 Dec 2026 stopped on one in `dim_users.initial_utm_source`. This covers every text column named for a UTM: the five event-property UTMs, `event_utm_*` and `initial_utm_*`. The log line gives the count per table (`personal_utm_nulled`), never the value; the sync manifest carries the runner's count to the loader. An email-like or IP-like value in any other approved text still fails the run.

The runner script prints a numbers-only report before it writes anything: rows per event type and month, each type's first day, how many page paths each masking rule hits (counted with the loader's own masking) and the shape of frequent masked first segments, rows with an email-like UTM (which the load nulls), first path segments seen at least 100 times (masked), and, for every table, how many values per approved text column the email and IP checks below would stop on. The sync stops there, before uploading, if any column has one. `--report-only` stops after the report.

History bounds also drop YNAB's 1970 and 2255 outlier dates. A manual backfill sets `SNOWFLAKE_TABLES` (comma-separated names), `SNOWFLAKE_FROM` (a date or `history`) and `SNOWFLAKE_TO` (exclusive); in Terraform that is `snowflake_loader_backfill`, which id-hashing takes too.

## Checks before any write

- The live Snowflake columns must match the field list exactly: an unlisted column fails with `UNKNOWN_SOURCE_FIELDS`, a missing or retyped one with `SOURCE_SCHEMA_INVALID`. Only listed columns are selected, so dropped columns are never read.
- Every Arrow batch is cast to the field list's BigQuery types (`CAST_FAILED`). Snowflake `TIMESTAMP_NTZ` is read as UTC. Number IDs become plain digits, so Amplitude IDs from events (`NUMBER`) and merges (`TEXT`) hash alike.
- An email-like or IP-address value in any approved text column fails the run (`EMAIL_LIKE_TEXT_<table>.<column>`, `IP_LIKE_TEXT_<table>.<column>`), except that an email-like or IP-like UTM value becomes null and is counted.
- A row outside the window fails the run (`ROW_OUTSIDE_WINDOW`), since a rerun would otherwise double it.

## Schedule

`snowflake-loader` runs daily at 04:00 UTC and `id-hashing` at 05:30 UTC, so dbt-build (07:00 UTC, JOB-006) reads finished landing tables. Both stay paused: the loader can't reach Snowflake until JOB-005, and id-hashing runs only after a load. Switching either on needs Timo's go-ahead.

## Writes

Batches go into a staging table as Parquet. The staged rows per day must equal what was read (`STAGED_COUNT_MISMATCH`). One transaction then deletes the window (or the whole table for snapshots) and inserts the staged rows, and the target's rows per day must again equal what was read (`TARGET_COUNT_MISMATCH`). Reruns replace; the stage is always deleted. The log line gives rows and days per table, and how many days differ from Snowflake's own `COUNT(*)` per day, which is the AC4 reconciliation. For a closed window it must be 0; a changing snapshot can move by a few rows between the count and the read.

Credentials reach the job only as a mounted file from `snowflake-loader-credentials` by fixed version: JSON with `account`, `user`, `role`, `warehouse`, `private_key` (PEM) and `private_key_passphrase`. Logs carry only counts, windows and fixed failure codes.

## One-time sync from the YNAB legacy runner

Decision 10: the runner on YNAB's tailnet reads Snowflake with this code and writes Parquet parts and a manifest per table to `gs://propel-ynab-restricted-snowflake-sync/sync-<UTC time>/`, as `snowflake-sync-writer`, which can only create objects there. Parts go from memory to the bucket, so nothing lands on the runner's disk. Then the `snowflake-loader` job runs once with `snowflake_sync_prefix` set and loads the files with the same checks and writes. Window tables sync their full bounded history.

The runner signs in to Google as Timo impersonating the sync account, because org policy blocks service account keys and the account isn't reachable from Amp orbs. `sync_from_runner.py` refuses any other Google identity (`NOT_IMPERSONATING_SYNC_ACCOUNT`). Snowflake login comes from the runner's dbt profile (`propel_readonly`); the key passphrase is asked for and never stored.

Timo runs, in fish on the runner. The first run prints only the events report; send it to the JOB-004 thread before the second run, which writes the sync:

```fish
cd /home/tmo/roadtothebeach/propel/projects/client_ynab
git clone --depth 1 https://github.com/timo-propel/client-ynab-marketing-measurement.git ynab-sync
gcloud auth application-default login --impersonate-service-account=snowflake-sync-writer@propel-ynab-rt.iam.gserviceaccount.com
ynab-vpn on; and curl -s https://ifconfig.me; and echo
uv run --no-project --with-requirements ynab-sync/pipelines/snowflake/requirements.txt python ynab-sync/pipelines/snowflake/sync_from_runner.py --report-only
uv run --no-project --with-requirements ynab-sync/pipelines/snowflake/requirements.txt python ynab-sync/pipelines/snowflake/sync_from_runner.py
ynab-vpn off
gcloud auth application-default revoke; rm -rf ynab-sync; ls
```

Afterwards `snowflake_sync_open = false` removes the sync account, so the bucket refuses writes, and the files expire after 30 days.

### Sync record

Run by Timo on `ynab-dbt` (agentic-loki) on 29 Dec 2026, written to `gs://propel-ynab-restricted-snowflake-sync/sync-20261229T223723Z`. Every table matched Snowflake on every day. The loader loaded the folder on 30 Dec 2026 (Workflow execution `e83d45af-ad26-479a-bc18-b665c5fd4219`), with the same counts.

| Table | Window | Rows | Days | Email- or IP-like UTMs nulled |
|---|---|---:|---:|---:|
| `agg_daily_paid_ad_campaigns` | 2022-01-01..2026-12-29 | 7,096 | 1,088 | 0 |
| `amplitude_merge_ids` | 2021-01-01..2026-12-29 | 18,476,916 | 2,187 | 0 |
| `dim_users` | snapshot | 9,284,594 | 4,134 | 255 |
| `facebook_ads_daily` | 2022-01-01..2026-12-29 | 4,195 | 1,320 | 0 |
| `fact_referrals` | snapshot | 195,740 | 3,515 | 0 |
| `google_ads_daily` | 2004-01-01..2026-12-29 | 55,966 | 7,363 | 0 |
| `stg_amplitude_events` | 2025-01-01..2026-12-29 | 25,031,547 | 727 | 382 |
| `subscriptions` | snapshot | 2,785,272 | 4,061 | 0 |

Windows end before the given date. id-hashing wrote the same rows and days to `landing_snowflake` on 30 Dec 2026, and every hashed value is 64 hex characters. On 30 Dec 2026 the sync route was closed: `snowflake_sync_open = false` removed the write-only account, and `snowflake_sync_prefix` was cleared. The bucket's policy now holds only `objectViewer` for `snowflake-loader@`, and a test write as `infra-deploy` and as `analytics-agent` was refused with 403. Timo cleaned up the runner on 30 Dec 2026: VPN off, Google sign-in revoked, and the `ynab-sync` clone deleted. His listing of the working directory shows no `ynab-sync`, and `~/.config/gcloud/application_default_credentials.json` no longer exists.
