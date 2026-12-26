#!/usr/bin/env python3
"""Run `dbt build` for YNAB and log only per-node statuses and counts.

dbt's own output is silenced: error messages can quote values, and logs carry
only counts and fixed failure codes."""

from __future__ import annotations

import json
import sys
from collections import Counter
from typing import Iterable

PROJECT_DIR = "/app/dbt"
FAILED = {"error", "fail", "runtime error"}


def summarise(results: Iterable) -> dict:
    nodes, statuses = [], Counter()
    for result in results:
        status = str(getattr(result.status, "value", result.status))
        statuses[status] += 1
        node = {"node": result.node.unique_id, "status": status}
        if getattr(result, "failures", None):
            node["failures"] = int(result.failures)  # failing row count, never the rows
        nodes.append(node)
    return {"statuses": dict(sorted(statuses.items())), "nodes": nodes,
            "failed": sum(n for s, n in statuses.items() if s in FAILED)}


def main() -> int:
    try:
        from dbt.cli.main import dbtRunner

        outcome = dbtRunner().invoke([
            "build", "--project-dir", PROJECT_DIR, "--profiles-dir", PROJECT_DIR, "--target", "prod",
            "--log-level", "none", "--no-partial-parse", "--target-path", "/tmp/dbt-target",
        ])
        if outcome.exception is not None or outcome.result is None:
            print("dbt-build failed with fixed code DBT_INVOCATION_FAILED", file=sys.stderr)
            return 1
        summary = summarise(outcome.result.results)
        print(json.dumps(summary))
        if summary["failed"] or not outcome.success:
            print("dbt-build failed with fixed code DBT_BUILD_FAILED", file=sys.stderr)
            return 1
        return 0
    except Exception:
        print("dbt-build failed with fixed code JOB_FAILED", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
