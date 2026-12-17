"""BigQuery writes shared by the Snowflake loader and the hashing job: stage the
batches, prove the staged rows per day equal what was read, then replace the
window (or the whole table) in one transaction and prove it again."""

from __future__ import annotations

import io
import uuid
from datetime import datetime, timedelta, timezone
from typing import Iterable, Mapping

import pyarrow as pa
import pyarrow.parquet as pq

from tables import LOCATION, RESTRICTED, LoadError, Table, Window, count_days

STAGE_ROWS = 250_000  # rows per Parquet load job; keeps memory well under 4 GiB
BQ_TYPES = {"STRING": "STRING", "NUMERIC": "NUMERIC", "FLOAT64": "FLOAT64", "BOOL": "BOOL",
            "DATE": "DATE", "TIMESTAMP": "TIMESTAMP"}


def window_predicate(table: Table, window: Window) -> str:
    """BigQuery predicate on the date column; parameters @start and @end."""
    if window.start is None:
        return "TRUE"
    column = f"`{table.date_column}`"
    if table.date_type == "DATE":
        return f"{column} >= @start AND {column} < @end"
    return f"{column} >= TIMESTAMP(@start) AND {column} < TIMESTAMP(@end)"


class BigQueryWriter:
    def __init__(self) -> None:
        from google.cloud import bigquery

        self.bigquery = bigquery
        # Jobs run in restricted, where the loader and id-hashing are BigQuery job
        # users; they write analytics tables through their dataset grants.
        self.client = bigquery.Client(project=RESTRICTED, location=LOCATION)

    def _params(self, window: Window):
        bigquery = self.bigquery
        if window.start is None:
            return []
        return [bigquery.ScalarQueryParameter("start", "DATE", window.start),
                bigquery.ScalarQueryParameter("end", "DATE", window.end)]

    def _day_counts(self, client, table: Table, ref: str, window: Window) -> dict[str, int]:
        sql = (f"SELECT IFNULL(FORMAT_DATE('%Y-%m-%d', DATE(`{table.date_column}`)), 'null') AS day, COUNT(*) AS n "
               f"FROM `{ref}` WHERE {window_predicate(table, window)} GROUP BY day")
        config = self.bigquery.QueryJobConfig(query_parameters=self._params(window))
        return {row["day"]: row["n"] for row in client.query(sql, job_config=config).result()}

    def replace(self, table: Table, target: str, window: Window, batches: Iterable[pa.Table],
                meta: Mapping | None = None) -> dict[str, int]:
        bigquery = self.bigquery
        project, dataset, _ = target.split(".")
        client = self.client
        schema = [bigquery.SchemaField(c.name, BQ_TYPES[c.type]) for c in table.columns]
        stage = f"{project}.{dataset}._snowflake_stage_{table.name}_{uuid.uuid4().hex}"
        read: dict[str, int] = {}
        try:
            staged = bigquery.Table(stage, schema=schema)
            staged.expires = datetime.now(timezone.utc) + timedelta(days=1)
            client.create_table(staged)
            config = bigquery.LoadJobConfig(source_format=bigquery.SourceFormat.PARQUET, schema=schema,
                                            write_disposition=bigquery.WriteDisposition.WRITE_APPEND)
            pending: list[pa.Table] = []
            pending_rows = 0

            def flush() -> None:
                nonlocal pending, pending_rows
                if not pending:
                    return
                buffer = io.BytesIO()
                pq.write_table(pa.concat_tables(pending), buffer)
                buffer.seek(0)
                client.load_table_from_file(buffer, stage, job_config=config).result()
                pending, pending_rows = [], 0

            for batch in batches:
                count_days(table, batch, read)
                pending.append(batch)
                pending_rows += batch.num_rows
                if pending_rows >= STAGE_ROWS:
                    flush()
            flush()
            # Every row must lie inside the window it replaces, or a rerun would double it.
            if window.start is not None and any(
                    day == "null" or not window.start.isoformat() <= day < window.end.isoformat() for day in read):
                raise LoadError("ROW_OUTSIDE_WINDOW")
            if self._day_counts(client, table, stage, Window(None, None)) != read:
                raise LoadError("STAGED_COUNT_MISMATCH")
            columns = ", ".join(f"`{c.name}`" for c in table.columns)
            script = "\n".join([
                "BEGIN TRANSACTION;",
                f"DELETE FROM `{target}` WHERE {window_predicate(table, window)};",
                f"INSERT INTO `{target}` ({columns}) SELECT {columns} FROM `{stage}`;",
                "COMMIT TRANSACTION;",
            ])
            client.query(script, job_config=bigquery.QueryJobConfig(query_parameters=self._params(window))).result()
            # Reruns replace: the window now holds exactly what was read, per day.
            if self._day_counts(client, table, target, window) != read:
                raise LoadError("TARGET_COUNT_MISMATCH")
            return read
        except LoadError:
            raise
        except Exception:
            raise LoadError("WAREHOUSE_REPLACE_FAILED") from None
        finally:
            try:
                client.delete_table(stage, not_found_ok=True)
            except Exception:
                pass
