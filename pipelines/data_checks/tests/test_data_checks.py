import importlib.util
import sys
import tempfile
import unittest
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

HERE = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("data_checks", HERE / "data_checks.py")
checks = importlib.util.module_from_spec(SPEC)
assert SPEC.loader
sys.modules[SPEC.name] = checks
SPEC.loader.exec_module(checks)

NOW = datetime(2026, 12, 2, 12, 0, tzinfo=timezone.utc)
CONFIG = """
version: 1
workloads:
  loader: {project: p, region: europe-west3, kind: workflows, name: loader-workflow}
tables:
  - table: p.raw_fake.people
    workload: loader
    checks:
      freshness: {basis: source-age, expected: {min: 0, max: 26}, fail_outside: {min: 0, max: 50}}
      rowVolume: {expected: {min: 100, max: null}}
      conversions: not-applicable
      channelMix: unconfigured
  - table: p.raw_fake.missing
    workload: loader
    checks:
      freshness: {basis: source-age, expected: {min: 0, max: 26}}
      rowVolume: {expected: {min: 1, max: null}}
      conversions: not-applicable
      channelMix: not-applicable
"""


def load(text=CONFIG):
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "checks.yml"
        path.write_text(text)
        return checks.load_config(path)


class FakeMetadata:
    def __init__(self, tables, newest=None):
        self.tables = tables
        self.newest_days = newest or {}

    def get(self, table):
        return self.tables.get(table)

    def newest(self, table, column):
        return self.newest_days.get((table, column))


SPEND = """
version: 1
workloads:
  loader: {project: p, region: us-east4, kind: workflows, name: loader-workflow}
tables:
  - table: p-analytics.landing_fake.spend
    workload: loader
    checks:
      freshness: {basis: source-age, newest_date_column: date, expected: {min: 0, max: 50}, fail_outside: {min: 0, max: 74}}
      rowVolume: {expected: {min: 1, max: null}}
      conversions: not-applicable
      channelMix: not-applicable
"""


def statuses(hours_old, rows):
    meta = FakeMetadata({"p.raw_fake.people": checks.TableMetadata(NOW - timedelta(hours=hours_old), rows)})
    out = checks.produce(load(), meta, NOW)
    return {c["check"]: c for c in out["tables"][0]["checks"]}, out


class ProduceTest(unittest.TestCase):
    def test_pass_and_states_for_unmeasured_checks(self):
        result, out = statuses(3, 150)
        self.assertEqual((result["freshness"]["status"], result["freshness"]["value"]), ("pass", 3.0))
        self.assertEqual(result["rowVolume"]["status"], "pass")
        self.assertEqual(result["conversions"]["status"], "not-applicable")
        self.assertEqual((result["channelMix"]["status"], result["channelMix"]["reason"]), ("unknown", "not-configured"))
        self.assertEqual(out["tables"][0]["workload"]["name"], "loader-workflow")

    def test_boundaries_warning_and_fail(self):
        self.assertEqual(statuses(26, 100)[0]["freshness"]["status"], "pass")
        self.assertEqual(statuses(26.5, 100)[0]["freshness"]["status"], "warning")
        self.assertEqual(statuses(50.5, 100)[0]["freshness"]["status"], "fail")
        self.assertEqual(statuses(1, 100)[0]["rowVolume"]["status"], "pass")
        self.assertEqual(statuses(1, 99)[0]["rowVolume"]["status"], "fail")
        self.assertEqual(statuses(1, 10**9)[0]["rowVolume"]["status"], "pass")

    def test_missing_table_is_unknown_not_zero(self):
        _, out = statuses(1, 150)
        missing = {c["check"]: c for c in out["tables"][1]["checks"]}
        for name in ("freshness", "rowVolume"):
            self.assertEqual((missing[name]["status"], missing[name]["reason"], missing[name]["value"]),
                             ("unknown", "missing-value", None))

    def test_window_table_ages_its_newest_day_not_its_last_write(self):
        # Rewritten an hour ago by the rolling window, but no day newer than 27 Nov arrived.
        written = checks.TableMetadata(NOW - timedelta(hours=1), 500)
        def freshness(newest):
            meta = FakeMetadata({"p-analytics.landing_fake.spend": written},
                                {("p-analytics.landing_fake.spend", "date"): newest})
            return checks.produce(load(SPEND), meta, NOW)["tables"][0]["checks"][0]
        stale = freshness(date(2026, 11, 27))
        self.assertEqual((stale["value"], stale["status"]), (108.0, "fail"))  # 28 Nov 00:00 to 2 Dec 12:00
        self.assertEqual(freshness(date(2026, 11, 30))["status"], "pass")      # 36 hours
        self.assertEqual(freshness(date(2026, 11, 29))["status"], "warning")   # 60 hours
        empty = freshness(None)
        self.assertEqual((empty["status"], empty["reason"]), ("unknown", "missing-value"))

    def test_newest_date_only_on_analytics_freshness(self):
        for old, new in (("p-analytics.landing_fake", "p-restricted.raw_fake"),
                         ("newest_date_column: date", "newest_date_column: \"date; DROP\""),
                         ("{expected: {min: 1, max: null}}", "{newest_date_column: date, expected: {min: 1, max: null}}")):
            with self.subTest(new=new):
                self.assertIn(old, SPEND)
                with self.assertRaises(checks.ChecksError):
                    load(SPEND.replace(old, new, 1))

    def test_bad_configs(self):
        for old, new in (("conversions: not-applicable\n      channelMix: unconfigured", "conversions: not-applicable"),
                         ("{min: 100, max: null}", "{min: 100, max: 5}"),
                         ("basis: source-age, expected: {min: 0, max: 26}, fail", "expected: {min: 0, max: 26}, fail"),
                         ("conversions: not-applicable\n      channelMix: unconfigured",
                          "conversions: {expected: {min: 0, max: null}}\n      channelMix: unconfigured")):
            with self.subTest(new=new):
                self.assertIn(old, CONFIG)
                with self.assertRaises(checks.ChecksError):
                    load(CONFIG.replace(old, new, 1))

    def test_every_snowflake_table_has_freshness_and_row_volume(self):
        import yaml
        # A comparison source only, stopped on 19 Nov 2026 (Timo, 30 Dec 2026).
        no_freshness = {"propel-ynab-analytics.landing_snowflake.agg_daily_paid_ad_campaigns"}
        config = checks.load_config(HERE / "checks.yml")
        entries = {entry["table"]: entry["checks"] for entry in config["tables"]}
        lists = sorted((HERE.parent / "snowflake" / "field_lists").glob("*.yml"))
        self.assertTrue(lists)
        for path in lists:
            source = yaml.safe_load(path.read_text())["sources"][0]
            for table in filter(None, (source.get("source"), source["destination"])):
                with self.subTest(table=table):
                    self.assertIn(table, entries)
                    if table not in no_freshness:
                        self.assertNotEqual(entries[table]["freshness"], "not-applicable")
                    self.assertNotEqual(entries[table]["rowVolume"], "not-applicable")

if __name__ == "__main__":
    unittest.main()
