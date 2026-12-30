#!/usr/bin/env python3
"""Copy the person-level Snowflake tables from restricted raw_snowflake to
analytics landing_snowflake: approved columns as they are, ID columns salted
and hashed (docs/decisions.md, decision 5). Aggregate tables are skipped; the
loader writes them to analytics itself."""

from __future__ import annotations

import hashlib
import os
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterable, Iterator, Mapping, Protocol, Sequence

import pyarrow as pa

from tables import (LoadError, Table, Window, arrow_schema, forbidden_text, load_tables, resolve_window,
                    select_tables)


class Reader(Protocol):
    def batches(self, table: Table, window: Window) -> Iterator[pa.Table]: ...


class Writer(Protocol):
    def replace(self, table: Table, target: str, window: Window, batches: Iterable[pa.Table],
                meta: Mapping | None = None) -> dict[str, int]: ...


def read_salt(path: str | Path) -> bytes:
    try:
        salt = Path(path).read_bytes()
    except OSError:
        raise LoadError("SALT_MISSING") from None
    if len(salt) < 16:
        raise LoadError("SALT_INVALID")
    return salt


def hash_id(salt: bytes, id_type: str, value: str) -> str:
    parts = (salt, id_type.encode(), value.encode())
    return hashlib.sha256(b"".join(len(p).to_bytes(8, "big") + p for p in parts)).hexdigest()


def _hash_column(salt: bytes, id_type: str, column: pa.ChunkedArray) -> pa.Array:
    # Amplitude IDs are numbers in events and text in merges; the loader writes
    # both as plain digits, and trimming makes " 123" and "123" hash alike.
    out = []
    for value in column.to_pylist():
        text = value.strip() if isinstance(value, str) else None
        out.append(hash_id(salt, id_type, text) if text else None)
    return pa.array(out, pa.string())


def hash_batch(table: Table, salt: bytes, batch: pa.Table) -> pa.Table:
    if not batch.schema.equals(arrow_schema(table)):
        raise LoadError("SOURCE_SCHEMA_INVALID")
    if code := forbidden_text(table, batch):
        raise LoadError(code)
    columns = [_hash_column(salt, c.id_type, batch.column(c.name)) if c.id_type else batch.column(c.name)
               for c in table.columns]
    return pa.table(columns, schema=arrow_schema(table))


def run(tables: Sequence[Table], reader: Reader, writer: Writer, windows: Mapping[str, Window],
        salt: bytes) -> list[dict]:
    results = []
    for table in tables:
        if not table.raw or table.skipped:
            continue
        window = windows[table.name]
        batches = (hash_batch(table, salt, batch) for batch in reader.batches(table, window))
        read = writer.replace(table, table.landing, window, batches)
        results.append({"table": table.name, "rows": sum(read.values()), "days": len(read)})
    return results


class BigQueryReader:
    """Reads only the listed columns of the restricted table over the window."""

    def __init__(self) -> None:
        from google.cloud import bigquery, bigquery_storage

        from tables import LOCATION, RESTRICTED
        self.bigquery = bigquery
        self.client = bigquery.Client(project=RESTRICTED, location=LOCATION)
        # The Storage Read API streams millions of rows far faster than tabledata.list.
        self.storage = bigquery_storage.BigQueryReadClient()

    def batches(self, table: Table, window: Window) -> Iterator[pa.Table]:
        from warehouse import window_predicate

        bigquery = self.bigquery
        columns = ", ".join(f"`{c.name}`" for c in table.columns)
        params = [] if window.start is None else [bigquery.ScalarQueryParameter("start", "DATE", window.start),
                                                  bigquery.ScalarQueryParameter("end", "DATE", window.end)]
        try:
            job = self.client.query(f"SELECT {columns} FROM `{table.raw}` WHERE {window_predicate(table, window)}",
                                    job_config=bigquery.QueryJobConfig(query_parameters=params))
            # Hashing is one CPU, slower than the download; by default the client opens a thread and a
            # queued page per read stream, which ran a 25M-row table out of 4 GiB. Two keep memory flat.
            for batch in job.result().to_arrow_iterable(bqstorage_client=self.storage, max_stream_count=2,
                                                         max_queue_size=2):
                yield pa.Table.from_batches([batch]).cast(arrow_schema(table))
        except LoadError:
            raise
        except Exception:
            raise LoadError("ROW_READ_FAILED") from None


def main() -> int:
    try:
        today = datetime.now(timezone.utc).date()
        tables = select_tables(load_tables(), os.environ.get("SNOWFLAKE_TABLES"))
        salt = read_salt(os.environ.get("ID_HASH_SALT_FILE", ""))
        windows = {t.name: resolve_window(t, os.environ.get("SNOWFLAKE_FROM"), os.environ.get("SNOWFLAKE_TO"), today)
                   for t in tables if t.raw and not t.skipped}
        from warehouse import BigQueryWriter

        results = run(tables, BigQueryReader(), BigQueryWriter(), windows, salt)
        print("id-hashing completed: " + "; ".join(f"{r['table']}: {r['rows']} rows, {r['days']} days" for r in results))
        return 0
    except LoadError as error:
        print(f"id-hashing failed with fixed code {error.code}", file=sys.stderr)
        return 1
    except Exception:
        print("id-hashing failed with fixed code JOB_FAILED", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
