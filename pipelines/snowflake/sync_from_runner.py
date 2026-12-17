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

from snowflake_loader import SYNC_BUCKET, FileSink, SnowflakeSource, connect_snowflake, run, summary, storage_bucket
from tables import LoadError, load_tables, resolve_window, select_tables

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


def main() -> int:
    try:
        today = datetime.now(timezone.utc).date()
        tables = select_tables(load_tables(), os.environ.get("SNOWFLAKE_TABLES"))
        # Window tables sync their whole bounded history; snapshot tables are read whole.
        windows = {t.name: resolve_window(t, "history", None, today) for t in tables if not t.skipped}
        bucket = storage_bucket(sync_credentials())
        path = "sync-" + datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        credentials = dbt_credentials(Path.home() / ".dbt" / "profiles.yml")
        try:
            connection = connect_snowflake(credentials)
        except Exception:
            raise LoadError("SNOWFLAKE_CONNECT_FAILED") from None
        try:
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
