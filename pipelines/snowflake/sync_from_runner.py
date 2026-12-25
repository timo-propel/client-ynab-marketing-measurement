#!/usr/bin/env python3
"""The one-time Snowflake sync (docs/decisions.md, decision 10), run once by Timo
on the YNAB legacy runner, which is on YNAB's tailnet.

It reads each table with the loader's own code, field lists and checks, and
writes Parquet parts plus a manifest straight from memory to the restricted sync
bucket, as the write-only sync account. Nothing is written to local disk, and it
prints only table names, windows and row counts. The snowflake-loader job then
loads the files with SNOWFLAKE_SYNC_PREFIX set.

Snowflake login comes from the runner's dbt profile (~/.dbt/profiles.yml, target
propel_readonly); the key passphrase is asked for and never stored. Google
credentials are Timo's Application Default Credentials impersonating the sync
account (see pipelines/snowflake/README.md).
"""

from __future__ import annotations

import getpass
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

from snowflake_loader import (SYNC_BUCKET, FileSink, SnowflakeSource, _derived, _quoted, connect_snowflake, run,
                              snowflake_filter, storage_bucket, summary)
from tables import LoadError, Table, Window, load_tables, mask_path, resolve_window, select_tables

SYNC_ACCOUNT = "snowflake-sync-writer@propel-ynab-rt.iam.gserviceaccount.com"


def dbt_credentials(profile_path: Path, target: str = "propel_readonly") -> dict:
    import yaml

    try:
        output = yaml.safe_load(profile_path.read_text())["default"]["outputs"][target]
        key = Path(os.path.expanduser(output["private_key_path"])).read_text()
    except Exception:
        raise LoadError("DBT_PROFILE_INVALID") from None
    passphrase = os.environ.get("DBT_ENV_SECRET_YNAB_KEY_PASSPHRASE")
    if not passphrase:
        if not sys.stdin.isatty():
            raise LoadError("PASSPHRASE_NEEDS_TERMINAL")
        passphrase = getpass.getpass("YNAB Snowflake key passphrase (not saved): ")
    return {"account": output["account"], "user": output["user"], "role": output["role"],
            "warehouse": output["warehouse"], "private_key": key, "private_key_passphrase": passphrase}


def sync_credentials():
    """Timo's ADC must impersonate the sync account; anything else would write as him."""
    import google.auth

    try:
        credentials, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/devstorage.read_write"])
    except Exception:
        raise LoadError("GOOGLE_CREDENTIALS_MISSING") from None
    if getattr(credentials, "service_account_email", None) != SYNC_ACCOUNT:
        raise LoadError("NOT_IMPERSONATING_SYNC_ACCOUNT")
    return credentials


# The connector fills %(name)s parameters client-side, so literal % is %%.
# Page path patterns that can carry personal tokens (JOB-003 D2). mask_path
# replaces these segments; the counts show how often they occur.
PATH_PATTERNS = {
    "query or fragment": "CONTAINS(p, '?') OR CONTAINS(p, '#')",
    "email-like": "CONTAINS(p, '@') OR CONTAINS(LOWER(p), '%%40')",
    "uuid": "REGEXP_LIKE(p, '.*[0-9a-fA-F]{8}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{12}.*')",
    "token keyword then segment": "REGEXP_LIKE(LOWER(p), '.*/(invites?|invitations?|join|accept|reset|reset[-_]password|"
                                  "passwords?|confirm|confirmations?|verify|verification|tokens?|unsubscribe|magic|"
                                  "magic-link|login-link|referrals?|refer|r|gifts?|redeem|share|shared|users?|u|"
                                  "family|email)/[^/]+.*')",
    "long segment with a digit": "REGEXP_LIKE(p, '.*/[^/]*[0-9][^/]*.*') AND REGEXP_LIKE(p, '.*/[^/]{16,}(/.*)?')",
}
EMAIL_LIKE_SQL = "REGEXP_LIKE({0}, '.*[A-Za-z0-9._%%+-]+@[A-Za-z0-9.-]+[.][A-Za-z]{{2,}}.*')"
MIN_SEGMENT_ROWS = 100


def event_report(connection, table: Table, window: Window) -> list[str]:
    """Numbers only: rows per approved event type and month, page path patterns,
    email-like UTM values, and first path segments seen at least 100 times."""
    where, params = snowflake_filter(table, window)
    source = f"{_quoted(table)}{where}"
    page = "\"EVENT_TYPE\" = '[Amplitude] Page Viewed'"
    lines = []
    with connection.cursor() as cursor:
        cursor.execute("SELECT \"EVENT_TYPE\", TO_CHAR(DATE_TRUNC('MONTH', \"EVENT_TIME\"), 'YYYY-MM'), COUNT(*), "
                       f"TO_CHAR(MIN(TO_DATE(\"EVENT_TIME\")), 'YYYY-MM-DD') FROM {source} GROUP BY 1, 2 ORDER BY 1, 2",
                       params)
        first: dict[str, str] = {}
        for event_type, month, rows, first_day in cursor.fetchall():
            first[event_type] = min(first.get(event_type, first_day), first_day)
            lines.append(f"rows {event_type} {month}: {rows}")
        lines += [f"first day {event_type}: {day}" for event_type, day in sorted(first.items())]
        path = _derived(table, "page_path")
        checks = ", ".join(f"COUNT_IF({rule})" for rule in PATH_PATTERNS.values())
        cursor.execute(f"SELECT COUNT(*), {checks} FROM (SELECT {path} AS p FROM {source} AND {page}) WHERE p IS NOT NULL",
                       params)
        total, *counts = cursor.fetchone()
        lines.append(f"page paths: {total}")
        lines += [f"page paths with {name}: {count}" for name, count in zip(PATH_PATTERNS, counts)]
        utms = [_derived(table, f) for f in ("utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term")]
        cursor.execute(f"SELECT COUNT_IF({' OR '.join(EMAIL_LIKE_SQL.format(u) for u in utms)}) FROM {source}", params)
        lines.append(f"rows with an email-like UTM value (would fail the load): {cursor.fetchone()[0]}")
        cursor.execute(f"SELECT SPLIT_PART({path}, '/', 2) AS s, COUNT(*) AS n FROM {source} AND {page} "
                       f"GROUP BY 1 HAVING COUNT(*) >= {MIN_SEGMENT_ROWS} ORDER BY 2 DESC LIMIT 40", params)
        segments: dict[str, int] = {}
        for segment, rows in cursor.fetchall():
            shown = mask_path("/" + (segment or ""))  # masks anything token-like before it is printed
            segments[shown] = segments.get(shown, 0) + rows
        lines += [f"first path segment {segment}: {rows}" for segment, rows in segments.items()]
    return lines


def main() -> int:
    try:
        today = datetime.now(timezone.utc).date()
        tables = select_tables(load_tables(), os.environ.get("SNOWFLAKE_TABLES"))
        # Window tables sync their whole bounded history; snapshot tables are read whole.
        windows = {t.name: resolve_window(t, "history", None, today) for t in tables if not t.skipped}
        report_only = "--report-only" in sys.argv[1:]
        bucket = None if report_only else storage_bucket(sync_credentials())
        path = "sync-" + datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        credentials = dbt_credentials(Path.home() / ".dbt" / "profiles.yml")
        try:
            connection = connect_snowflake(credentials)
        except Exception:
            raise LoadError("SNOWFLAKE_CONNECT_FAILED") from None
        try:
            events = next((t for t in tables if t.name == "stg_amplitude_events" and not t.skipped), None)
            if events:
                try:
                    print("\n".join(event_report(connection, events, windows[events.name])))
                except Exception:
                    raise LoadError("EVENT_REPORT_FAILED") from None
            if report_only:
                return 0
            results = run(tables, SnowflakeSource(connection), FileSink(bucket, path), windows)
        finally:
            connection.close()
        print(f"sync written to gs://{SYNC_BUCKET}/{path}")
        print(summary(results))
        return 0
    except LoadError as error:
        print(f"sync failed with fixed code {error.code}", file=sys.stderr)
        return 1
    except Exception:
        print("sync failed with fixed code JOB_FAILED", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
