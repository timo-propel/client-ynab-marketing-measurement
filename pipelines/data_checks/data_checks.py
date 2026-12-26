#!/usr/bin/env python3
"""Data checks producer: per-table freshness and row volume from BigQuery table
metadata, judged against checks.yml. Reads no rows; the only query is MAX() of
a date column on aggregate analytics tables configured with newest_date_column."""

from __future__ import annotations

import json
import os
import re
import sys
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path
from typing import Mapping, Protocol

HERE = Path(__file__).resolve().parent
CHECKS = ("freshness", "rowVolume", "conversions", "channelMix")
UNITS = {"freshness": "hours", "rowVolume": "count", "conversions": "count", "channelMix": "percent"}
# Only these two are measured today; conversions and channel mix need models.
MEASURED = {"freshness", "rowVolume"}
COLUMN = re.compile(r"^[a-z_][a-z0-9_]*$")


class ChecksError(RuntimeError):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


@dataclass(frozen=True)
class TableMetadata:
    last_modified: datetime | None
    num_rows: int | None


class Metadata(Protocol):
    def get(self, table: str) -> TableMetadata | None: ...
    def newest(self, table: str, column: str) -> date | None: ...


def _range(value: object) -> dict[str, float | None]:
    if not isinstance(value, dict) or set(value) != {"min", "max"}:
        raise ChecksError("CONFIG_INVALID")
    low, high = value["min"], value["max"]
    if not isinstance(low, (int, float)) or (high is not None and (not isinstance(high, (int, float)) or high < low)):
        raise ChecksError("CONFIG_INVALID")
    return {"min": low, "max": high}


def load_config(path: str | Path) -> dict:
    import yaml

    config = yaml.safe_load(Path(path).read_text())
    if not isinstance(config, dict) or config.get("version") != 1:
        raise ChecksError("CONFIG_INVALID")
    workloads = config.get("workloads") or {}
    for entry in config.get("tables") or []:
        checks = entry.get("checks")
        if entry.get("workload") not in workloads or not isinstance(checks, dict) or set(checks) != set(CHECKS):
            raise ChecksError("CONFIG_INVALID")
        for name, rule in checks.items():
            if rule in ("not-applicable", "unconfigured"):
                continue
            if name not in MEASURED or not isinstance(rule, dict):
                raise ChecksError("CONFIG_INVALID")
            _range(rule.get("expected"))
            if "fail_outside" in rule:
                _range(rule["fail_outside"])
            if name == "freshness" and rule.get("basis") not in ("source-age", "upstream-lag"):
                raise ChecksError("CONFIG_INVALID")
            if "newest_date_column" in rule:
                # Reads one MAX() per table, so only aggregate analytics tables qualify.
                column = rule["newest_date_column"]
                if name != "freshness" or not isinstance(column, str) or not COLUMN.match(column) \
                        or entry["table"].split(".")[0].endswith("-restricted"):
                    raise ChecksError("CONFIG_INVALID")
    return config


def _inside(value: float, bounds: Mapping[str, float | None]) -> bool:
    return value >= bounds["min"] and (bounds["max"] is None or value <= bounds["max"])


def judge(name: str, rule: object, value: float | None) -> dict:
    result: dict = {"check": name, "unit": UNITS[name]}
    if rule == "not-applicable":
        return result | {"applicability": "not-applicable", "status": "not-applicable"}
    if rule == "unconfigured":
        return result | {"applicability": "unconfigured", "status": "unknown", "reason": "not-configured"}
    expected = _range(rule["expected"])
    result |= {"applicability": "applicable", "expected": expected, "value": value}
    if name == "freshness":
        result["basis"] = rule["basis"]
    if value is None:
        return result | {"status": "unknown", "reason": "missing-value"}
    if _inside(value, expected):
        return result | {"status": "pass"}
    fail = rule.get("fail_outside")
    return result | {"status": "warning" if fail and _inside(value, _range(fail)) else "fail"}


def produce(config: Mapping, metadata: Metadata, now: datetime) -> dict:
    tables = []
    for entry in config["tables"]:
        meta = metadata.get(entry["table"])
        freshness = entry["checks"]["freshness"]
        age = None
        if isinstance(freshness, dict) and "newest_date_column" in freshness:
            # A window load rewrites the table every run, so its modified time stays
            # fresh while the source sends no new days. Age the newest day instead,
            # counted from the end of that UTC day.
            newest = metadata.newest(entry["table"], freshness["newest_date_column"]) if meta else None
            if newest:
                end = datetime.combine(newest + timedelta(days=1), time(), timezone.utc)
                age = round((now - end).total_seconds() / 3600, 2)
        elif meta and meta.last_modified:
            age = round((now - meta.last_modified).total_seconds() / 3600, 2)
        values = {"freshness": age, "rowVolume": meta.num_rows if meta else None}
        tables.append({
            "table": entry["table"],
            "workload": config["workloads"][entry["workload"]],
            "checks": [judge(name, entry["checks"][name], values.get(name)) for name in CHECKS],
        })
    return {"generated_at": now.isoformat(timespec="seconds"), "tables": tables}


class BigQueryMetadata:
    """tables.get for modified time and row count; MAX(date) only for tables
    configured with newest_date_column, which load_config limits to analytics."""

    def __init__(self) -> None:
        from google.cloud import bigquery

        self.client = bigquery.Client(project="propel-ynab-rt", location="us-east4")

    def get(self, table: str) -> TableMetadata | None:
        try:
            found = self.client.get_table(table)
        except Exception:
            return None  # reported per check as unknown / missing-value
        return TableMetadata(found.modified, found.num_rows)

    def newest(self, table: str, column: str) -> date | None:
        from google.cloud import bigquery

        try:
            client = bigquery.Client(project=table.split(".")[0], location="us-east4")
            rows = list(client.query(f"SELECT MAX(`{column}`) AS newest FROM `{table}`").result())
        except Exception:
            return None  # unknown / missing-value, like a missing table
        return rows[0]["newest"] if rows else None


def main() -> int:
    try:
        config = load_config(os.environ.get("DATA_CHECKS_CONFIG", HERE / "checks.yml"))
        print(json.dumps(produce(config, BigQueryMetadata(), datetime.now(timezone.utc)), indent=2))
        return 0
    except ChecksError as error:
        print(f"data-checks failed with fixed code {error.code}", file=sys.stderr)
        return 1
    except Exception:
        print("data-checks failed with fixed code JOB_FAILED", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
