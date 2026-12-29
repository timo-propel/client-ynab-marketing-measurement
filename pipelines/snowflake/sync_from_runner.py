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
                              snowflake_filter, snowflake_select, storage_bucket, summary)
from tables import (CLEANERS, EMAIL_LIKE, EMAIL_LIKE_POSIX, IPV4, IPV4_POSIX, IPV6, IPV6_POSIX, SEPARATORS, LoadError,
                    Table, Window, load_tables, mask_path, path_segments, resolve_window, select_tables, token_reason)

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
    # gcloud may attach a quota project the sync account cannot use; writes to the bucket need none.
    return credentials.with_quota_project(None)


# The connector fills %(name)s parameters client-side, so literal % is %%.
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
        # Each distinct path through the loader's own masking; only counts and shapes are printed.
        cursor.execute(f"SELECT {path} AS p, COUNT(*) FROM {source} AND {page} GROUP BY 1", params)
        total = masked = query = 0
        reasons: dict[str, int] = {}
        shapes: dict[str, int] = {}
        for raw, rows in cursor:
            segments = path_segments(raw)
            if segments is None:
                continue
            total += rows
            query += rows if any(ch in raw for ch in "?#;") else 0
            found = {token_reason(seg, segments[i - 1] if i else None) for i, seg in enumerate(segments)} - {None}
            for reason in found:
                reasons[reason] = reasons.get(reason, 0) + rows
            masked += rows if found else 0
            first = segments[1] if len(segments) > 1 else ""
            if reason_first := token_reason(first, None):
                shape = (f"length {len(first)}, digits {sum(c.isdigit() for c in first)}, "
                         f"separators {len(SEPARATORS.findall(first))}, "
                         f"uppercase {'yes' if any(c.isupper() for c in first) else 'no'}, rule {reason_first}")
                shapes[shape] = shapes.get(shape, 0) + rows
        lines.append(f"page paths: {total}")
        lines.append(f"page paths with query or fragment (dropped): {query}")
        lines.append(f"page paths with a masked segment: {masked}")
        lines += [f"page paths masked by rule {reason}: {rows}" for reason, rows in sorted(reasons.items())]
        lines += [f"masked first segment ({shape}): {rows}" for shape, rows in
                  sorted(shapes.items(), key=lambda item: -item[1]) if rows >= MIN_SEGMENT_ROWS]
        utms = [_derived(table, f) for f in ("utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term")]
        cursor.execute(f"SELECT COUNT_IF({' OR '.join(EMAIL_LIKE_SQL.format(u) for u in utms)}) FROM {source}", params)
        lines.append(f"rows with an email-like UTM value (nulled by the load): {cursor.fetchone()[0]}")
        cursor.execute(f"SELECT SPLIT_PART({path}, '/', 2) AS s, COUNT(*) AS n FROM {source} AND {page} "
                       f"GROUP BY 1 HAVING COUNT(*) >= {MIN_SEGMENT_ROWS} ORDER BY 2 DESC LIMIT 40", params)
        segments: dict[str, int] = {}
        for segment, rows in cursor.fetchall():
            shown = mask_path("/" + (segment or ""))  # masks anything token-like before it is printed
            segments[shown] = segments.get(shown, 0) + rows
        lines += [f"first path segment {segment}: {rows}" for segment, rows in segments.items()]
    return lines


def cleaned_hits(connection, query: str, params: dict, name: str, clean) -> dict[str, int]:
    """For a column the loader cleans (domains, page paths), only values still flagged after cleaning
    would stop the load. Reads just the flagged values, cleans them in memory, and keeps counts only."""
    import re

    column = f'"{name.upper()}"'
    hits = {"EMAIL_LIKE_TEXT": 0, "IP_LIKE_TEXT": 0}
    with connection.cursor() as cursor:
        # Looser than the checks, so a raw value with a scheme, port or path that only looks like an
        # address once cleaned is read too.
        loose = {**params, "loose": r".*(@|([0-9]{1,3}[.]){3}[0-9]|:.*:).*"}
        cursor.execute(f"SELECT {column}, COUNT(*) FROM ({query}) WHERE REGEXP_LIKE({column}, %(loose)s, 's') "
                       f"GROUP BY 1", loose)
        for value, rows in cursor.fetchall():
            cleaned = clean(value)
            if cleaned is None:
                continue
            if re.search(EMAIL_LIKE, cleaned):
                hits["EMAIL_LIKE_TEXT"] += rows
            elif re.search(IPV4, cleaned) or re.search(IPV6, cleaned):
                hits["IP_LIKE_TEXT"] += rows
    return hits


def text_check(connection, tables, windows) -> tuple[list[str], str | None]:
    """Counts, per approved text column, the values the load's email and IP checks would stop on after cleaning,
    so every hit shows in one quick run instead of hours into the sync. Numbers only."""
    lines, first = [], None
    for table in tables:
        columns = [c for c in table.text_columns if c not in table.utm_columns]  # flagged UTM values are nulled, not stopped on
        if table.skipped or not columns:
            continue
        query, params = snowflake_select(table, windows[table.name])
        # Patterns go in as parameters, so the SQL holds no literal % for the connector to format.
        params = {**params, "email_like": EMAIL_LIKE_POSIX, "ipv4": IPV4_POSIX, "ipv6": IPV6_POSIX}
        counts = []
        for name in columns:
            column = f'"{name.upper()}"'
            counts.append(f"COUNT_IF(REGEXP_LIKE({column}, %(email_like)s, 's'))")
            counts.append(f"COUNT_IF(REGEXP_LIKE({column}, %(ipv4)s) OR REGEXP_LIKE({column}, %(ipv6)s))")
        with connection.cursor() as cursor:
            cursor.execute(f"SELECT {', '.join(counts)} FROM ({query})", params)
            row = cursor.fetchone()
        for i, name in enumerate(columns):
            hits = {"EMAIL_LIKE_TEXT": row[2 * i], "IP_LIKE_TEXT": row[2 * i + 1]}
            transform = next(c.transform for c in table.columns if c.name == name)
            if transform in CLEANERS:
                hits = cleaned_hits(connection, query, params, name, CLEANERS[transform])
            for kind, rows in hits.items():
                if rows:
                    lines.append(f"{kind} in {table.name}.{name}: {rows} rows")
                    first = first or f"{kind}_{table.name}.{name}"
    lines.append(f"columns with email-like or IP-like values: {len(lines)}")
    return lines, first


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
        connection = connect_snowflake(credentials)
        try:
            events = next((t for t in tables if t.name == "stg_amplitude_events" and not t.skipped), None)
            if events:
                try:
                    print("\n".join(event_report(connection, events, windows[events.name])))
                except Exception:
                    raise LoadError("EVENT_REPORT_FAILED") from None
            try:
                lines, stop = text_check(connection, tables, windows)
            except Exception:
                raise LoadError("TEXT_CHECK_FAILED") from None
            print("\n".join(lines))
            if report_only:
                return 0
            if stop:
                raise LoadError(stop)  # the load would stop on it anyway; nothing is uploaded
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
