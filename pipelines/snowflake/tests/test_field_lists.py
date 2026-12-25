import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import field_lists  # noqa: E402

SCHEMAS = {
    "DB.S.USERS": [
        {"name": "USER_ID", "type": "TEXT"},
        {"name": "EMAIL", "type": "TEXT"},
        {"name": "CREATED_AT", "type": "TIMESTAMP_TZ"},
        {"name": "LAST_SIGN_IN_IP", "type": "TEXT"},
        {"name": "PROPS", "type": "VARIANT"},
    ]
}
VALID = {
    "version": 1,
    "sources": [
        {
            "snowflake_table": "DB.S.USERS",
            "source": "restricted.raw.users",
            "destination": "analytics.landing.users",
            "approved_fields": [{"name": "created_at", "type": "TIMESTAMP"}],
            "id_fields": [{"name": "user_id", "id_type": "app_user_id"}],
            "dropped_fields": [
                {"name": "email", "reason": "contact"},
                {"name": "last_sign_in_ip", "reason": "ip"},
                {"name": "props", "reason": "nested"},
            ],
            "derived_fields": [
                {"name": "page_path", "from": "props", "path": "[Amplitude] Page Path", "type": "STRING", "transform": "url_path"},
                {"name": "has_gclid", "from": "props", "path": "gclid", "type": "BOOL", "transform": "present"},
            ],
        }
    ],
}


def changed(group, fields):
    fl = copy.deepcopy(VALID)
    fl["sources"][0][group] = fields
    return fl


class RepoFieldLists(unittest.TestCase):
    def test_every_field_list_covers_its_table_exactly_once(self):
        schemas = field_lists.load_schemas()
        paths = sorted(field_lists.FIELD_LIST_DIR.glob("*.yml"))
        self.assertTrue(paths)
        tables = set()
        for path in paths:
            fl = field_lists.load_field_list(path)
            with self.subTest(path.name):
                self.assertEqual(field_lists.problems(fl, schemas), [])
            tables.add(fl["sources"][0]["snowflake_table"])
        self.assertEqual(tables, set(schemas), "each described schema has one field list")


class Validator(unittest.TestCase):
    def test_valid_list_passes(self):
        self.assertEqual(field_lists.problems(VALID, SCHEMAS), [])

    def test_missing_column_fails(self):
        fl = changed("dropped_fields", [{"name": "email", "reason": "contact"}])
        self.assertIn("DB.S.USERS.last_sign_in_ip: column in no group", field_lists.problems(fl, SCHEMAS))

    def test_column_in_two_groups_fails(self):
        fl = changed("approved_fields", [{"name": "created_at", "type": "TIMESTAMP"}, {"name": "user_id", "type": "STRING"}])
        self.assertTrue(any("in approved_fields and id_fields" in p for p in field_lists.problems(fl, SCHEMAS)))

    def test_email_or_ip_outside_dropped_fails(self):
        fl = changed("approved_fields", [{"name": "created_at", "type": "TIMESTAMP"}, {"name": "email", "type": "STRING"}])
        fl["sources"][0]["dropped_fields"] = [{"name": "last_sign_in_ip", "reason": "ip"}]
        self.assertIn("DB.S.USERS.email: must be dropped", field_lists.problems(fl, SCHEMAS))
        fl = changed("id_fields", [{"name": "user_id", "id_type": "app_user_id"}, {"name": "last_sign_in_ip", "id_type": "device_id"}])
        fl["sources"][0]["dropped_fields"] = [{"name": "email", "reason": "contact"}]
        self.assertIn("DB.S.USERS.last_sign_in_ip: must be dropped", field_lists.problems(fl, SCHEMAS))

    def test_wrong_type_unknown_id_type_and_missing_reason_fail(self):
        self.assertTrue(field_lists.problems(changed("approved_fields", [{"name": "created_at", "type": "STRING"}]), SCHEMAS))
        self.assertTrue(field_lists.problems(changed("id_fields", [{"name": "user_id", "id_type": "user_id"}]), SCHEMAS))
        fl = changed("dropped_fields", [{"name": "email", "reason": ""}, {"name": "last_sign_in_ip", "reason": "ip"}])
        self.assertIn("DB.S.USERS.email: dropped without a reason", field_lists.problems(fl, SCHEMAS))

    def test_derived_fields_read_only_allowed_paths_of_a_dropped_json_column(self):
        def derived(**field):
            fl = copy.deepcopy(VALID)
            fl["sources"][0]["derived_fields"] = [{"name": "x", "from": "props", "path": "utm_source", "type": "STRING",
                                                   "transform": "text"} | field]
            return field_lists.problems(fl, SCHEMAS)
        self.assertEqual(derived(), [])
        self.assertIn("DB.S.USERS.x: path not allowed", derived(path="[Amplitude] Page URL"))
        self.assertIn("DB.S.USERS.x: path not allowed", derived(path="referrer"))
        self.assertIn("DB.S.USERS.x: click IDs load only as present or not", derived(path="fbclid"))
        self.assertIn("DB.S.USERS.x: must read a dropped JSON column", derived(**{"from": "created_at"}))
        self.assertIn("DB.S.USERS.x: transform and type don't match", derived(type="BOOL"))
        self.assertIn("DB.S.USERS.created_at: derived field name is already used", derived(name="created_at"))

    def test_unknown_column_fails(self):
        fl = changed("approved_fields", [{"name": "created_at", "type": "TIMESTAMP"}, {"name": "plan", "type": "STRING"}])
        self.assertIn("DB.S.USERS.plan: not a column of the table", field_lists.problems(fl, SCHEMAS))


if __name__ == "__main__":
    unittest.main()
