#!/usr/bin/env python3
"""Load the tables in field_lists/ from YNAB's Snowflake into BigQuery.

Person-level tables land in restricted raw_snowflake; aggregate tables land in
analytics landing_snowflake. Each table is read over its window (loads.yml),
checked against its field list, staged, and replaces the same window.

Two sources share the same checks and writes:
- Snowflake directly (the scheduled route, once JOB-005 gives it a way in);
- the one-time sync's Parquet files in the restricted sync bucket, when
  SNOWFLAKE_SYNC_PREFIX is set (docs/decisions.md, decision 10).
"""

from __future__ import annotations

import io
import json
import os
import sys
from datetime import date, datetime, timezone
from typing import Iterable, Iterator, Mapping, Protocol, Sequence

import pyarrow as pa
import pyarrow.parquet as pq

from tables import (NULLED_UTMS, LoadError, Table, Window, arrow_schema, check_schema, convert_batch, count_days,
                    forbidden_text, load_tables, resolve_window, select_tables)

SYNC_BUCKET = "propel-ynab-restricted-snowflake-sync"
PART_ROWS = 1_000_000
QUERY_TAG = "propel-ynab-snowflake-loader"


class Source(Protocol):
    def schema(self, table: Table) -> Sequence[tuple[str, str]]: ...
    def day_counts(self, table: Table, window: Window) -> dict[str, int]: ...
    def batches(self, table: Table, window: Window, stats: dict[str, int]) -> Iterator[pa.Table]: ...


class Writer(Protocol):
    def replace(self, table: Table, target: str, window: Window, batches: Iterable[pa.Table],
                meta: Mapping | None = None) -> dict[str, int]: ...


def run(tables: Sequence[Table], source: Source, writer: Writer, windows: Mapping[str, Window]) -> list[dict]:
    """Load each table; any failure stops the run with a fixed code."""
    results = []
    for table in tables:
        if table.skipped:
            results.append({"table": table.name, "skipped": True})
            continue
        window = windows[table.name]
        columns = source.schema(table)
        check_schema(table, columns)
        expected = source.day_counts(table, window)
        stats = {NULLED_UTMS: 0}  # filled while the writer consumes the batches
        read = writer.replace(table, table.target, window, source.batches(table, window, stats),
                              {"snowflake_columns": [list(c) for c in columns], "snowflake_day_counts": expected,
                               "stats": stats})
        days = set(expected) | set(read)
        results.append({
            "table": table.name,
            "window": window.as_dict(),
            "rows": sum(read.values()),
            "days": len(read),
            # A changing snapshot can move between the count and the read; a closed window must not.
            "days_not_matching_snowflake": sum(expected.get(d, 0) != read.get(d, 0) for d in days),
            NULLED_UTMS: stats[NULLED_UTMS],
        })
    return results


# --- Snowflake ------------------------------------------------------------------------------------

def _quoted(table: Table) -> str:
    return ".".join(f'"{part}"' for part in table.snowflake_table.split("."))


def _json_text(column: str, path: str) -> str:
    """One key of a JSON column as trimmed text; blank and Amplitude's EMPTY count as unset."""
    value = f"TRIM(GET(\"{column.upper()}\", '{path}')::STRING)"
    return f"NULLIF(NULLIF({value}, ''), 'EMPTY')"


def _derived(table: Table, name: str) -> str:
    column = next(c for c in table.columns if c.name == name and c.source)
    return _json_text(column.source, column.path)


def event_condition(table: Table, name: str) -> str:
    """SQL for a named condition in loads.yml (JOB-003 D2)."""
    if name == "event_utm_source":
        return '"EVENT_UTM_SOURCE" IS NOT NULL'
    if name == "marketing_page_view":
        # Any UTM or click ID, or a referrer that isn't YNAB itself.
        marks = [f"{_derived(table, f)} IS NOT NULL"
                 for f in ("utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term")]
        marks += [f"{_json_text('event_properties', key)} IS NOT NULL" for key in ("gclid", "fbclid", "ttclid")]
        domain = f"LOWER({_derived(table, 'referring_domain')})"
        marks.append(f"({domain} IS NOT NULL AND {domain} <> 'ynab.com' AND NOT ENDSWITH({domain}, '.ynab.com'))")
        return "(" + " OR ".join(marks) + ")"
    raise LoadError("CONFIG_INVALID")


def snowflake_filter(table: Table, window: Window) -> tuple[str, dict]:
    clauses, params = [], {}
    if window.start is not None:
        column, cast = f'"{table.date_column.upper()}"', "DATE" if table.date_type == "DATE" else "TIMESTAMP_NTZ"
        clauses.append(f"{column} >= %(start)s::{cast} AND {column} < %(end)s::{cast}")
        params |= {"start": window.start.isoformat(), "end": window.end.isoformat()}
    if table.event_types:
        rules = []
        for i, (event_type, rule) in enumerate(sorted(table.event_types.items())):
            parts = [f'"EVENT_TYPE" = %(e{i})s']
            params[f"e{i}"] = event_type
            if rule.when:
                parts.append(event_condition(table, rule.when))
            if rule.until:
                parts.append(f'"{table.date_column.upper()}" < %(u{i})s::TIMESTAMP_NTZ')
                params[f"u{i}"] = rule.until.isoformat()
            rules.append("(" + " AND ".join(parts) + ")")
        clauses.append("(" + " OR ".join(rules) + ")")
    return (" WHERE " + " AND ".join(clauses)) if clauses else "", params


def _select_column(table: Table, column) -> str:
    alias = f'"{column.name.upper()}"'
    if not column.source:
        return alias
    if column.transform == "present":
        return f"({_json_text(column.source, column.path)} IS NOT NULL) AS {alias}"
    return f"GET(\"{column.source.upper()}\", '{column.path}')::STRING AS {alias}"


def snowflake_select(table: Table, window: Window) -> tuple[str, dict]:
    where, params = snowflake_filter(table, window)
    columns = ", ".join(_select_column(table, c) for c in table.columns)
    return f"SELECT {columns} FROM {_quoted(table)}{where}", params


def snowflake_day_counts(table: Table, window: Window) -> tuple[str, dict]:
    where, params = snowflake_filter(table, window)
    day = f"COALESCE(TO_CHAR(TO_DATE(\"{table.date_column.upper()}\"), 'YYYY-MM-DD'), 'null')"
    return f"SELECT {day} AS DAY, COUNT(*) AS N FROM {_quoted(table)}{where} GROUP BY 1", params


def connect_snowflake(credentials: Mapping[str, str]):
    """Key-pair login; the key and passphrase come from Secret Manager or the runner's prompt."""
    import snowflake.connector
    from cryptography.hazmat.primitives import serialization

    passphrase = credentials.get("private_key_passphrase")
    try:
        key = serialization.load_pem_private_key(credentials["private_key"].encode(),
                                                 password=passphrase.encode() if passphrase else None)
    except Exception:
        raise LoadError("KEY_PASSPHRASE_INVALID") from None
    der = key.private_bytes(serialization.Encoding.DER, serialization.PrivateFormat.PKCS8,
                            serialization.NoEncryption())
    try:
        return snowflake.connector.connect(
            account=credentials["account"], user=credentials["user"], role=credentials["role"],
            warehouse=credentials["warehouse"], private_key=der, login_timeout=60,
            arrow_number_to_decimal=True,
            session_parameters={"TIMEZONE": "UTC", "QUERY_TAG": QUERY_TAG},
        )
    except Exception as error:
        # Snowflake's error number is a fixed code (390422: IP not allowed), never message text.
        errno = getattr(error, "errno", None)
        suffix = f"_{errno}" if isinstance(errno, int) and not isinstance(errno, bool) and errno > 0 else ""
        raise LoadError(f"SNOWFLAKE_CONNECT_FAILED{suffix}") from None


class SnowflakeSource:
    def __init__(self, connection) -> None:
        self.connection = connection

    def _call(self, stage: str, action):
        try:
            return action()
        except LoadError:
            raise
        except Exception:
            raise LoadError(f"SNOWFLAKE_{stage}_FAILED") from None

    def schema(self, table: Table) -> list[tuple[str, str]]:
        database, schema, name = table.snowflake_table.split(".")

        def read():
            with self.connection.cursor() as cursor:
                cursor.execute(f'SELECT COLUMN_NAME, DATA_TYPE FROM "{database}".INFORMATION_SCHEMA.COLUMNS '
                               "WHERE TABLE_SCHEMA = %(schema)s AND TABLE_NAME = %(name)s ORDER BY ORDINAL_POSITION",
                               {"schema": schema, "name": name})
                return [(row[0], row[1]) for row in cursor.fetchall()]
        return self._call("SCHEMA", read)

    def day_counts(self, table: Table, window: Window) -> dict[str, int]:
        def read():
            with self.connection.cursor() as cursor:
                cursor.execute(*snowflake_day_counts(table, window))
                return {row[0]: int(row[1]) for row in cursor.fetchall()}
        return self._call("COUNT", read)

    def batches(self, table: Table, window: Window, stats: dict[str, int]) -> Iterator[pa.Table]:
        cursor = self.connection.cursor()
        try:
            self._call("QUERY", lambda: cursor.execute(*snowflake_select(table, window)))
            stream = cursor.fetch_arrow_batches()
            while True:
                batch = self._call("FETCH", lambda: next(stream, None))
                if batch is None:
                    return
                yield convert_batch(table, batch, stats)
        finally:
            cursor.close()


# --- The one-time sync's files ----------------------------------------------------------------------

def _split(prefix: str) -> tuple[str, str]:
    if not prefix.startswith(f"gs://{SYNC_BUCKET}/"):
        raise LoadError("SYNC_PREFIX_INVALID")
    path = prefix[len(f"gs://{SYNC_BUCKET}/"):].strip("/")
    if not path or ".." in path.split("/"):
        raise LoadError("SYNC_PREFIX_INVALID")
    return SYNC_BUCKET, path


class FileSink:
    """Runner side: writes checked batches as Parquet parts, then a manifest as the completion marker.
    Needs only storage.objects.create; nothing is written to local disk."""

    def __init__(self, bucket, path: str) -> None:
        self.bucket, self.path = bucket, path

    def _upload(self, name: str, data: bytes, content_type: str) -> None:
        try:
            # A part can be tens of MB through YNAB's exit node, so allow well over the 60-second default.
            self.bucket.blob(f"{self.path}/{name}").upload_from_string(data, content_type=content_type,
                                                                         if_generation_match=0, timeout=600)
        except Exception as error:
            # The HTTP status (403: permission) or the error's class (RefreshError, Timeout) is a fixed
            # code; the message text is not, so it is never printed.
            status = getattr(error, "code", None)
            detail = status if isinstance(status, int) and not isinstance(status, bool) else type(error).__name__
            raise LoadError(f"SYNC_UPLOAD_FAILED_{detail}") from None

    def replace(self, table: Table, target: str, window: Window, batches: Iterable[pa.Table],
                meta: Mapping | None = None) -> dict[str, int]:
        read: dict[str, int] = {}
        parts: list[dict] = []
        pending: list[pa.Table] = []
        pending_rows = 0

        def flush() -> None:
            nonlocal pending, pending_rows
            if not pending:
                return
            buffer = io.BytesIO()
            pq.write_table(pa.concat_tables(pending), buffer)
            name = f"part-{len(parts):05d}.parquet"
            self._upload(f"{table.name}/{name}", buffer.getvalue(), "application/octet-stream")
            parts.append({"name": name, "rows": pending_rows})
            pending, pending_rows = [], 0

        for batch in batches:
            count_days(table, batch, read)
            pending.append(batch)
            pending_rows += batch.num_rows
            if pending_rows >= PART_ROWS:
                flush()
        flush()
        manifest = {"version": 1, "table": table.name, "window": window.as_dict(), "parts": parts,
                    "day_counts": read, **(meta or {})}
        self._upload(f"{table.name}/manifest.json", json.dumps(manifest).encode(), "application/json")
        return read


class FileSource:
    """Loader side: reads a sync's parts with the same checks as a Snowflake read."""

    def __init__(self, bucket, path: str) -> None:
        self.bucket, self.path = bucket, path
        self._manifests: dict[str, dict] = {}

    def _download(self, name: str) -> bytes:
        try:
            return self.bucket.blob(f"{self.path}/{name}").download_as_bytes()
        except Exception:
            raise LoadError("SYNC_READ_FAILED") from None

    def manifest(self, table: Table) -> dict:
        if table.name not in self._manifests:
            try:
                manifest = json.loads(self._download(f"{table.name}/manifest.json"))
            except LoadError:
                raise LoadError("SYNC_MANIFEST_MISSING") from None
            except ValueError:
                raise LoadError("SYNC_MANIFEST_INVALID") from None
            if not isinstance(manifest, dict) or manifest.get("version") != 1 or manifest.get("table") != table.name:
                raise LoadError("SYNC_MANIFEST_INVALID")
            self._manifests[table.name] = manifest
        return self._manifests[table.name]

    def window(self, table: Table, today: date) -> Window:
        window = self.manifest(table).get("window")
        if table.mode == "snapshot":
            if window is not None:
                raise LoadError("SYNC_MANIFEST_INVALID")
            return Window(None, None)
        if not isinstance(window, dict):
            raise LoadError("SYNC_MANIFEST_INVALID")
        return resolve_window(table, window.get("from"), window.get("to"), today)

    def schema(self, table: Table) -> list[tuple[str, str]]:
        return [tuple(column) for column in self.manifest(table).get("snowflake_columns") or []]

    def day_counts(self, table: Table, window: Window) -> dict[str, int]:
        return dict(self.manifest(table).get("snowflake_day_counts") or {})

    def batches(self, table: Table, window: Window, stats: dict[str, int]) -> Iterator[pa.Table]:
        manifest = self.manifest(table)
        # The runner nulled and counted email-like and IP-like UTMs; the count travels in the manifest.
        nulled = (manifest.get("stats") or {}).get(NULLED_UTMS, 0)
        if not isinstance(nulled, int) or isinstance(nulled, bool) or nulled < 0:
            raise LoadError("SYNC_MANIFEST_INVALID")
        stats[NULLED_UTMS] = nulled
        read: dict[str, int] = {}
        for part in manifest.get("parts") or []:
            try:
                data = pq.read_table(io.BytesIO(self._download(f"{table.name}/{part['name']}")))
            except LoadError:
                raise
            except Exception:
                raise LoadError("SYNC_PART_INVALID") from None
            if not data.schema.equals(arrow_schema(table)) or data.num_rows != part.get("rows"):
                raise LoadError("SYNC_PART_INVALID")
            if code := forbidden_text(table, data):
                raise LoadError(code)
            count_days(table, data, read)
            yield data
        if read != manifest.get("day_counts"):
            raise LoadError("SYNC_COUNT_MISMATCH")


def storage_bucket(credentials=None):
    from google.cloud import storage

    return storage.Client(project="propel-ynab-restricted", credentials=credentials).bucket(SYNC_BUCKET)


# --- Entry point ----------------------------------------------------------------------------------

def summary(results: Sequence[dict]) -> str:
    parts = []
    for item in results:
        if item.get("skipped"):
            parts.append(f"{item['table']} skipped (no approved event types)")
            continue
        window = item["window"]
        span = f" {window['from']}..{window['to']}" if window else " snapshot"
        parts.append(f"{item['table']}{span}: {item['rows']} rows, {item['days']} days, "
                     f"{item['days_not_matching_snowflake']} days not matching Snowflake, "
                     f"{item[NULLED_UTMS]} email- or IP-like UTM values nulled")
    return "; ".join(parts)


def main() -> int:
    try:
        today = datetime.now(timezone.utc).date()
        tables = select_tables(load_tables(), os.environ.get("SNOWFLAKE_TABLES"))
        from warehouse import BigQueryWriter

        prefix = os.environ.get("SNOWFLAKE_SYNC_PREFIX", "").strip()
        if prefix:
            path = _split(prefix)[1]
            try:
                bucket = storage_bucket()
            except Exception:
                raise LoadError("SYNC_READ_FAILED") from None
            source = FileSource(bucket, path)
            windows = {t.name: source.window(t, today) for t in tables if not t.skipped}
        else:
            path = os.environ.get("SNOWFLAKE_CREDENTIALS_FILE", "")
            try:
                credentials = json.loads(open(path).read())
            except Exception:
                raise LoadError("CREDENTIALS_MISSING") from None
            connection = connect_snowflake(credentials)
            source = SnowflakeSource(connection)
            windows = {t.name: resolve_window(t, os.environ.get("SNOWFLAKE_FROM"), os.environ.get("SNOWFLAKE_TO"), today)
                       for t in tables if not t.skipped}
        results = run(tables, source, BigQueryWriter(), windows)
        print(f"snowflake-loader completed: {summary(results)}")
        return 0
    except LoadError as error:
        print(f"snowflake-loader failed with fixed code {error.code}", file=sys.stderr)
        return 1
    except Exception:
        print("snowflake-loader failed with fixed code JOB_FAILED", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
