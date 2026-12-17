#!/usr/bin/env python3
"""Data checks producer: per-table freshness and row volume from BigQuery table
metadata, judged against checks.yml. Reads no rows and runs no queries."""

from __future__ import annotations

import json
import os
import sys
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Mapping, Protocol

HERE = Path(__file__).resolve().parent
CHECKS = ("freshness", "rowVolume", "conversions", "channelMix")
UNITS = {"freshness": "hours", "rowVolume": "count", "conversions": "count", "channelMix": "percent"}
# Only these two are measured today; conversions and channel mix need models.
MEASURED = {"freshness", "rowVolume"}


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
        age = None
        if meta and meta.last_modified:
            age = round((now - meta.last_modified).total_seconds() / 3600, 2)
        values = {"freshness": age, "rowVolume": meta.num_rows if meta else None}
        tables.append({
            "table": entry["table"],
            "workload": config["workloads"][entry["workload"]],
            "checks": [judge(name, entry["checks"][name], values.get(name)) for name in CHECKS],
        })
    return {"generated_at": now.isoformat(timespec="seconds"), "tables": tables}


class BigQueryMetadata:
    """tables.get only: last modified time and row count, never data."""

    def __init__(self) -> None:
        from google.cloud import bigquery

        self.client = bigquery.Client(project="propel-ynab-rt", location="us-east4")

    def get(self, table: str) -> TableMetadata | None:
        try:
            found = self.client.get_table(table)
        except Exception:
            return None  # reported per check as unknown / missing-value
        return TableMetadata(found.modified, found.num_rows)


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
