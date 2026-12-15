#!/usr/bin/env python3
"""Run a credential-free, offline dbt parse with temporary state."""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def main() -> int:
    project_dir = Path(__file__).resolve().parent
    example_profile = project_dir / "profiles.example.yml"
    env = os.environ.copy()
    env["DBT_SEND_ANONYMOUS_USAGE_STATS"] = "false"

    with tempfile.TemporaryDirectory(prefix="ynab-dbt-parse-") as temporary_dir:
        temporary_root = Path(temporary_dir)
        profiles_dir = temporary_root / "profiles"
        log_dir = temporary_root / "logs"
        target_dir = temporary_root / "target"
        profiles_dir.mkdir()
        log_dir.mkdir()
        target_dir.mkdir()
        shutil.copyfile(example_profile, profiles_dir / "profiles.yml")

        env["DBT_LOG_PATH"] = str(log_dir)
        command = [
            sys.executable,
            "-m",
            "dbt.cli.main",
            "parse",
            "--project-dir",
            str(project_dir),
            "--profiles-dir",
            str(profiles_dir),
            "--profile",
            "ynab",
            "--target",
            "dev",
            "--target-path",
            str(target_dir),
            "--no-partial-parse",
        ]
        return subprocess.run(
            command,
            cwd=project_dir,
            env=env,
            check=False,
        ).returncode


if __name__ == "__main__":
    raise SystemExit(main())
