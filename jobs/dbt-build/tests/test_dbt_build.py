import importlib.util
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace

SPEC = importlib.util.spec_from_file_location("dbt_build", Path(__file__).parents[1] / "dbt_build.py")
dbt_build = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = dbt_build
SPEC.loader.exec_module(dbt_build)


def result(node, status, failures=None, message="row value 'secret@example.com' failed"):
    return SimpleNamespace(node=SimpleNamespace(unique_id=node), status=SimpleNamespace(value=status),
                           failures=failures, message=message)


class SummariseTest(unittest.TestCase):
    def test_counts_failures_and_never_carries_messages(self):
        out = dbt_build.summarise([
            result("model.ynab.ad_spend_daily", "success"),
            result("test.ynab.unique_key", "fail", failures=3),
            result("test.ynab.ad_spend_matches_platforms", "warn", failures=2),
            result("model.ynab.user_stream", "error"),
        ])
        self.assertEqual(out["failed"], 2)  # warn-level tests don't fail the run
        self.assertEqual(out["statuses"], {"error": 1, "fail": 1, "success": 1, "warn": 1})
        self.assertEqual(out["nodes"][1], {"node": "test.ynab.unique_key", "status": "fail", "failures": 3})
        self.assertNotIn("example.com", repr(out))


if __name__ == "__main__":
    unittest.main()
