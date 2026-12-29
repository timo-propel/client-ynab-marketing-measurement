"""Loader, sync files and hashing on invented data only."""

import dataclasses
import json
import sys
import unittest
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path
from unittest import mock

import pyarrow as pa

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import id_hashing  # noqa: E402
import snowflake_loader as loader  # noqa: E402
import tables as t  # noqa: E402
import warehouse  # noqa: E402

TABLES = t.load_tables()
TODAY = date(2026, 12, 17)
SALT = b"0123456789abcdef-invented"
SNOWFLAKE_ARROW = {
    "STRING": pa.string(), "NUMERIC": pa.decimal128(38, 0), "FLOAT64": pa.float64(), "BOOL": pa.bool_(),
    "DATE": pa.date32(), "TIMESTAMP": pa.timestamp("ns"),
}


def snowflake_batch(table, rows):
    """A batch as Snowflake's connector returns it: upper-case names, NTZ timestamps, NUMBER(38,0)."""
    arrays = []
    for column in table.columns:
        kind = pa.string() if column.id_type else SNOWFLAKE_ARROW[column.type]
        arrays.append(pa.array([row.get(column.name) for row in rows], kind))
    return pa.table(arrays, names=[c.name.upper() for c in table.columns])


def live_schema(table):
    """The table's Snowflake columns as INFORMATION_SCHEMA reports them, from source_schemas.json."""
    schemas = json.loads((Path(t.HERE) / "source_schemas.json").read_text())
    return [(c["name"], c["type"]) for c in schemas[table.snowflake_table]]


class Config(unittest.TestCase):
    def test_person_tables_land_in_restricted_and_aggregates_in_analytics(self):
        self.assertEqual(len(TABLES), 8)
        for name in ("dim_users", "subscriptions", "fact_referrals", "amplitude_merge_ids", "stg_amplitude_events"):
            self.assertTrue(TABLES[name].target.startswith("propel-ynab-restricted.raw_snowflake."), name)
        for name in ("agg_daily_paid_ad_campaigns", "google_ads_daily", "facebook_ads_daily"):
            self.assertTrue(TABLES[name].target.startswith("propel-ynab-analytics.landing_snowflake."), name)

    def test_an_empty_event_list_loads_nothing(self):
        waiting = dataclasses.replace(TABLES["stg_amplitude_events"], event_types={})
        self.assertTrue(waiting.skipped)
        self.assertEqual(loader.run([waiting], None, None, {}), [{"table": "stg_amplitude_events", "skipped": True}])

    def test_unknown_table_name_fails(self):
        with self.assertRaises(t.LoadError) as caught:
            t.select_tables(TABLES, "dim_users,users")
        self.assertEqual(caught.exception.code, "TABLES_INVALID")


class Windows(unittest.TestCase):
    ads = TABLES["google_ads_daily"]
    merges = TABLES["amplitude_merge_ids"]

    def test_default_is_the_last_completed_days(self):
        window = t.resolve_window(self.ads, None, None, TODAY)
        self.assertEqual((window.start, window.end), (date(2026, 11, 17), TODAY))

    def test_history_starts_at_history_from_and_outliers_are_cut(self):
        window = t.resolve_window(self.merges, "history", None, TODAY)
        self.assertEqual(window.start, date(2021, 1, 1))
        self.assertEqual(t.resolve_window(self.merges, "1970-01-01", "2021-02-01", TODAY).start, date(2021, 1, 1))

    def test_bad_windows_fail(self):
        cases = [
            (self.ads, "2026-12-10", "2026-12-18", "WINDOW_INVALID"),  # ends after today
            (self.ads, "2026-12-10", "2026-12-10", "WINDOW_INVALID"),  # empty
            (self.ads, "12/10/2026", None, "WINDOW_INVALID"),
            (dataclasses.replace(self.ads, max_days=31), "2026-10-01", "2026-12-01", "WINDOW_TOO_LONG"),
        ]
        for table, start, end, code in cases:
            with self.subTest(start=start, end=end), self.assertRaises(t.LoadError) as caught:
                t.resolve_window(table, start, end, TODAY)
            self.assertEqual(caught.exception.code, code)

    def test_snapshots_are_read_whole(self):
        self.assertEqual(t.resolve_window(TABLES["dim_users"], "2026-01-01", None, TODAY), t.Window(None, None))

    def test_snowflake_filter_is_half_open_on_the_date_column(self):
        sql, params = loader.snowflake_select(self.merges, t.Window(date(2026, 12, 1), date(2026, 12, 2)))
        self.assertIn('"MERGE_SERVER_TIME" >= %(start)s::TIMESTAMP_NTZ AND "MERGE_SERVER_TIME" < %(end)s::TIMESTAMP_NTZ', sql)
        self.assertEqual(params, {"start": "2026-12-01", "end": "2026-12-02"})
        self.assertNotIn("WHERE", loader.snowflake_select(TABLES["dim_users"], t.Window(None, None))[0])


class AcceptedShape(unittest.TestCase):
    referrals = TABLES["fact_referrals"]

    def row(self, **extra):
        base = {"referral_id": "r-1", "recorded_at": datetime(2026, 12, 1, 23, 30), "status": "completed",
                "is_referee_deleted": False, "is_deleted": False, "referee_id": "u-1", "referrer_id": "u-2"}
        return base | extra

    def test_listed_schema_passes_and_unknown_or_missing_columns_fail(self):
        live = live_schema(self.referrals)
        t.check_schema(self.referrals, live)
        with self.assertRaises(t.LoadError) as caught:
            t.check_schema(self.referrals, live + [("REFEREE_EMAIL", "TEXT")])
        self.assertEqual(caught.exception.code, "UNKNOWN_SOURCE_FIELDS")
        with self.assertRaises(t.LoadError) as caught:
            t.check_schema(self.referrals, live[1:])
        self.assertEqual(caught.exception.code, "SOURCE_SCHEMA_INVALID")
        changed = [(name, "NUMBER" if name == "STATUS" else kind) for name, kind in live]
        with self.assertRaises(t.LoadError) as caught:
            t.check_schema(self.referrals, changed)
        self.assertEqual(caught.exception.code, "SOURCE_SCHEMA_INVALID")

    def test_batch_converts_to_bigquery_types(self):
        out = t.convert_batch(self.referrals, snowflake_batch(self.referrals, [self.row()]))
        self.assertEqual(out.schema, t.arrow_schema(self.referrals))
        self.assertEqual(str(out.column("recorded_at")[0].as_py()), "2026-12-01 23:30:00+00:00")

    def test_number_ids_become_plain_digits(self):
        column = pa.chunked_array([pa.array([Decimal(123456789012), None], pa.decimal128(38, 0))])
        self.assertEqual(t._id_text(column).to_pylist(), ["123456789012", None])

    def test_email_or_ip_in_approved_text_fails(self):
        for value, code in [("ann.person@example.com", "EMAIL_LIKE_TEXT"), ("see a.b@example.org now", "EMAIL_LIKE_TEXT"),
                            ("203.0.113.9", "IP_LIKE_TEXT"), ("2001:db8::1", "IP_LIKE_TEXT")]:
            with self.subTest(value=value), self.assertRaises(t.LoadError) as caught:
                t.convert_batch(self.referrals, snowflake_batch(self.referrals, [self.row(status=value)]))
            self.assertEqual(caught.exception.code, f"{code}_fact_referrals.status")
        # Version numbers and plain words pass.
        t.convert_batch(self.referrals, snowflake_batch(self.referrals, [self.row(status="v1.2.3 @home")]))

    def test_columns_out_of_order_fail(self):
        batch = snowflake_batch(self.referrals, [self.row()])
        swapped = batch.select(list(reversed(batch.column_names)))
        with self.assertRaises(t.LoadError) as caught:
            t.convert_batch(self.referrals, swapped)
        self.assertEqual(caught.exception.code, "SOURCE_SHAPE_INVALID")


class Events(unittest.TestCase):
    events = TABLES["stg_amplitude_events"]
    window = t.Window(date(2025, 1, 1), date(2026, 12, 17))

    def test_approved_types_and_their_rules_reach_the_filter(self):
        self.assertEqual(len(self.events.event_types), 15)
        sql, params = loader.snowflake_filter(self.events, self.window)
        index = {value: key for key, value in params.items()}
        old = index["Viewed Home"]
        self.assertIn(f'("EVENT_TYPE" = %({old})s AND "EVENT_UTM_SOURCE" IS NOT NULL AND "EVENT_TIME" < '
                      f'%(u{old[1:]})s::TIMESTAMP_NTZ)', sql)
        self.assertEqual(params[f"u{old[1:]}"], "2025-06-01")
        signup = index["Clicked Sign Up"]
        self.assertIn(f'("EVENT_TYPE" = %({signup})s)', sql)  # funnel events unfiltered
        page = sql[sql.index(f'"EVENT_TYPE" = %({index["[Amplitude] Page Viewed"]})s'):]
        self.assertIn("GET(\"EVENT_PROPERTIES\", 'utm_term')", page)
        self.assertIn("GET(\"EVENT_PROPERTIES\", 'ttclid')", page)
        self.assertIn("<> 'ynab.com' AND NOT ENDSWITH(", page)
        self.assertNotIn("session_start", json.dumps(params))

    def test_only_listed_paths_are_selected_and_click_ids_as_booleans(self):
        sql, _ = loader.snowflake_select(self.events, self.window)
        select = sql[:sql.index(" FROM ")]
        self.assertIn("'[Amplitude] Page Path')::STRING AS \"PAGE_PATH\"", select)
        self.assertIn("IS NOT NULL) AS \"HAS_GCLID\"", select)
        for path in ("Page URL", "Page Location", "Page Title", "'referrer'", "'gclid')::STRING AS"):
            self.assertNotIn(path, select)
        self.assertNotIn('"EVENT_PROPERTIES" AS', select)

    def test_page_paths_lose_tokens_and_keep_site_structure(self):
        cases = {
            "/pricing": "/pricing",
            "/blog/how-to-budget-for-the-holidays": "/blog/how-to-budget-for-the-holidays",
            "/invite/Xk2p": "/invite/:token",
            "/users/password/reset?token=abc": "/users/:token/:token",
            "/referral/BUDGETBOSS": "/referral/:token",
            "/9b2f6c1e-0a3d-4c55-9f0e-6a1b2c3d4e5f/budget/202612": "/:token/budget/:token",
            "/welcome/ann.person%40example.com": "/welcome/:token",
            "/a/AbCdEf0123456789xyz#frag": "/a/:token",
            "/accounts/12345678": "/accounts/:token",
            "/34-day-free-trial": "/34-day-free-trial",  # a slug with a digit is site structure
            "/blog/best-budget-apps-for-2026-families": "/blog/best-budget-apps-for-2026-families",
            "/x/a3f9c2e1b7d4e5f6": "/x/:token",  # hex hash
            "/x/aB3_dE5-fG7hJ9kL1mN": "/x/:token",  # base64-style with separators
            "": None,
        }
        for raw, expected in cases.items():
            with self.subTest(raw=raw):
                self.assertEqual(t.mask_path(raw), expected)

    def test_domains_are_hosts_and_ip_literals_are_dropped(self):
        self.assertEqual(t.clean_domain(" Www.Google.com "), "www.google.com")
        self.assertEqual(t.clean_domain("news.example.org:443"), "news.example.org")
        self.assertIsNone(t.clean_domain("203.0.113.9"))
        self.assertIsNone(t.clean_domain("[2001:db8::1]"))
        for shaped in ("010.000.000.001", "999.1.1.1:8080", "fe80::1%eth0"):  # not valid addresses, but IP-shaped
            self.assertIsNone(t.clean_domain(shaped))
        self.assertIsNone(t.clean_domain("  "))

    def test_a_page_view_batch_converts_with_masked_path(self):
        row = {c.name: None for c in self.events.columns} | {
            "event_type": "[Amplitude] Page Viewed", "event_time": datetime(2026, 12, 1, 8), "utm_source": " google ",
            "referring_domain": "198.51.100.7", "page_path": "/invite/abc", "has_gclid": True, "user_id": "u-1"}
        out = t.convert_batch(self.events, snowflake_batch(self.events, [row]))
        self.assertEqual(out.column("utm_source")[0].as_py(), "google")
        self.assertIsNone(out.column("referring_domain")[0].as_py())
        self.assertEqual(out.column("page_path")[0].as_py(), "/invite/:token")
        self.assertTrue(out.column("has_gclid")[0].as_py())

    def test_an_email_or_ip_in_a_utm_is_nulled_and_counted(self):
        base = {c.name: None for c in self.events.columns} | {"event_time": datetime(2026, 12, 1)}
        rows = [base | {"utm_term": "a.b@example.com", "utm_source": "newsletter"},
                base | {"event_utm_source": "x see c.d@example.org", "utm_term": "budget"},
                base | {"utm_term": None, "utm_source": " 203.0.113.9 ", "utm_medium": "v1.2.3"},
                base | {"initial_utm_source": "2001:db8::1", "utm_campaign": "spring-2026"}]
        stats = {}
        out = t.convert_batch(self.events, snowflake_batch(self.events, rows), stats)
        self.assertEqual(stats, {"personal_utm_nulled": 4})
        self.assertEqual(out.column("utm_term").to_pylist(), [None, "budget", None, None])
        self.assertEqual(out.column("utm_source").to_pylist(), ["newsletter", None, None, None])  # rest of the row kept
        self.assertEqual(out.column("utm_medium").to_pylist(), [None, None, "v1.2.3", None])  # versions aren't IPs
        self.assertEqual(out.column("initial_utm_source").to_pylist(), [None, None, None, None])
        self.assertEqual(out.column("utm_campaign").to_pylist(), [None, None, None, "spring-2026"])
        self.assertEqual(out.column("event_utm_source").to_pylist(), [None, None, None, None])
        self.assertEqual(out.num_rows, 4)

    def test_an_email_outside_utms_still_fails_the_run(self):
        row = {c.name: None for c in self.events.columns} | {"event_time": datetime(2026, 12, 1),
                                                              "page_domain": "a.b@example.com", "country": "a.b@example.com"}
        with self.assertRaises(t.LoadError) as caught:
            t.convert_batch(self.events, snowflake_batch(self.events, [row]))
        self.assertEqual(caught.exception.code, "EMAIL_LIKE_TEXT_stg_amplitude_events.country")


class Connect(unittest.TestCase):
    def setUp(self):
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric import rsa
        key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                serialization.BestAvailableEncryption(b"right-passphrase")).decode()
        self.credentials = {"account": "a", "user": "u", "role": "r", "warehouse": "w", "private_key": pem}

    def code(self, passphrase, connect_error=None):
        import snowflake.connector
        with mock.patch.object(snowflake.connector, "connect", side_effect=connect_error) as connect, \
                self.assertRaises(t.LoadError) as caught:
            loader.connect_snowflake(self.credentials | {"private_key_passphrase": passphrase})
            raise t.LoadError("CONNECTED")
        return caught.exception.code, connect.called

    def test_a_wrong_passphrase_is_told_apart_from_a_network_refusal(self):
        from snowflake.connector.errors import DatabaseError
        self.assertEqual(self.code("wrong"), ("KEY_PASSPHRASE_INVALID", False))
        refused = DatabaseError(msg="IP 192.0.2.1 is not allowed", errno=390422)
        self.assertEqual(self.code("right-passphrase", refused), ("SNOWFLAKE_CONNECT_FAILED_390422", True))
        self.assertEqual(self.code("right-passphrase", OSError("down")), ("SNOWFLAKE_CONNECT_FAILED", True))
        self.assertEqual(self.code("right-passphrase"), ("CONNECTED", True))


class FakeBucket:
    def __init__(self):
        self.objects = {}

    def blob(self, name):
        bucket = self

        class Blob:
            def upload_from_string(self, data, content_type, if_generation_match, timeout):
                if if_generation_match == 0 and name in bucket.objects:
                    error = RuntimeError("exists")
                    error.code = 412  # what Cloud Storage's PreconditionFailed carries
                    raise error
                bucket.objects[name] = data

            def download_as_bytes(self):
                if name not in bucket.objects:
                    raise RuntimeError("missing")
                return bucket.objects[name]
        return Blob()


class FakeSnowflake:
    def __init__(self, table, rows):
        self.table, self.rows = table, rows

    def schema(self, table):
        return live_schema(table)

    def day_counts(self, table, window):
        counts = {}
        for row in self.rows:
            day = row[table.date_column].date().isoformat()
            counts[day] = counts.get(day, 0) + 1
        return counts

    def batches(self, table, window, stats):
        yield t.convert_batch(table, snowflake_batch(table, self.rows[:1]), stats)
        yield t.convert_batch(table, snowflake_batch(table, self.rows[1:]), stats)


def merge_rows(days):
    return [{"merge_event_time": datetime(2026, 12, d, 10), "merge_server_time": datetime(2026, 12, d, 10, 5),
             "amplitude_id": str(1000 + d), "merged_amplitude_id": str(2000 + d)} for d in days]


class SyncFiles(unittest.TestCase):
    merges = TABLES["amplitude_merge_ids"]
    window = t.Window(date(2026, 12, 1), date(2026, 12, 4))

    def sync(self, rows):
        bucket = FakeBucket()
        loader.run([self.merges], FakeSnowflake(self.merges, rows), loader.FileSink(bucket, "sync-x"),
                   {self.merges.name: self.window})
        return bucket

    def test_files_round_trip_with_the_same_counts(self):
        bucket = self.sync(merge_rows([1, 2, 2]))
        source = loader.FileSource(bucket, "sync-x")
        self.assertEqual(source.window(self.merges, TODAY), self.window)
        t.check_schema(self.merges, source.schema(self.merges))
        read = {}
        stats = {}
        for batch in source.batches(self.merges, self.window, stats):
            t.count_days(self.merges, batch, read)
        self.assertEqual(stats, {"personal_utm_nulled": 0})
        self.assertEqual(read, {"2026-12-01": 1, "2026-12-02": 2})
        self.assertEqual(source.day_counts(self.merges, self.window), read)
        self.assertFalse(any(name.startswith("/") or ".." in name for name in bucket.objects))

    def test_a_changed_part_or_missing_manifest_fails(self):
        bucket = self.sync(merge_rows([1, 2]))
        manifest = json.loads(bucket.objects["sync-x/amplitude_merge_ids/manifest.json"])
        manifest["day_counts"]["2026-12-01"] = 5
        bucket.objects["sync-x/amplitude_merge_ids/manifest.json"] = json.dumps(manifest).encode()
        with self.assertRaises(t.LoadError) as caught:
            list(loader.FileSource(bucket, "sync-x").batches(self.merges, self.window, {}))
        self.assertEqual(caught.exception.code, "SYNC_COUNT_MISMATCH")
        with self.assertRaises(t.LoadError) as caught:
            loader.FileSource(bucket, "other").manifest(self.merges)
        self.assertEqual(caught.exception.code, "SYNC_MANIFEST_MISSING")

    def test_a_rerun_cannot_overwrite_a_written_sync(self):
        bucket = self.sync(merge_rows([1]))
        with self.assertRaises(t.LoadError) as caught:
            loader.run([self.merges], FakeSnowflake(self.merges, merge_rows([1])), loader.FileSink(bucket, "sync-x"),
                       {self.merges.name: self.window})
        self.assertEqual(caught.exception.code, "SYNC_UPLOAD_FAILED_412")

    def test_only_the_sync_bucket_is_accepted(self):
        self.assertEqual(loader._split(f"gs://{loader.SYNC_BUCKET}/sync-1/"), (loader.SYNC_BUCKET, "sync-1"))
        for prefix in ("gs://other-bucket/sync-1", f"gs://{loader.SYNC_BUCKET}/", f"gs://{loader.SYNC_BUCKET}/../x"):
            with self.subTest(prefix=prefix), self.assertRaises(t.LoadError):
                loader._split(prefix)


class FakeClient:
    """Records BigQuery calls; day counts answer from what was loaded."""

    def __init__(self):
        self.queries, self.loaded = [], {}

    def create_table(self, table):
        pass

    def load_table_from_file(self, buffer, stage, job_config):
        import pyarrow.parquet as pq
        self.loaded.setdefault(stage, []).append(pq.read_table(buffer))
        return mock.Mock()

    def query(self, sql, job_config=None):
        self.queries.append(sql)
        job = mock.Mock()
        table = TABLES["amplitude_merge_ids"]
        counts = {}
        for batch in [b for batches in self.loaded.values() for b in batches]:
            t.count_days(table, batch, counts)
        job.result.return_value = [{"day": day, "n": n} for day, n in counts.items()]
        return job

    def delete_table(self, name, not_found_ok):
        self.queries.append(f"DROP {name}")


class Writes(unittest.TestCase):
    merges = TABLES["amplitude_merge_ids"]
    window = t.Window(date(2026, 12, 1), date(2026, 12, 4))

    def writer(self):
        writer = warehouse.BigQueryWriter.__new__(warehouse.BigQueryWriter)
        writer.bigquery = mock.MagicMock()
        writer.client = FakeClient()
        return writer

    def batches(self, days):
        return [t.convert_batch(self.merges, snowflake_batch(self.merges, merge_rows(days)))]

    def test_window_is_deleted_and_reinserted_in_one_transaction(self):
        writer = self.writer()
        read = writer.replace(self.merges, self.merges.target, self.window, self.batches([1, 2]))
        self.assertEqual(read, {"2026-12-01": 1, "2026-12-02": 1})
        script = next(q for q in writer.client.queries if q.startswith("BEGIN TRANSACTION"))
        predicate = "`merge_server_time` >= TIMESTAMP(@start) AND `merge_server_time` < TIMESTAMP(@end)"
        self.assertIn(f"DELETE FROM `{self.merges.target}` WHERE {predicate};", script)
        self.assertLess(script.index("DELETE"), script.index("INSERT"))
        self.assertTrue(script.rstrip().endswith("COMMIT TRANSACTION;"))
        self.assertTrue(writer.client.queries[-1].startswith("DROP "))  # the stage never stays

    def test_rows_outside_the_window_fail_before_any_write(self):
        writer = self.writer()
        with self.assertRaises(t.LoadError) as caught:
            writer.replace(self.merges, self.merges.target, t.Window(date(2026, 12, 2), date(2026, 12, 4)),
                           self.batches([1, 2]))
        self.assertEqual(caught.exception.code, "ROW_OUTSIDE_WINDOW")
        self.assertFalse(any(q.startswith("BEGIN") for q in writer.client.queries))

    def test_snapshots_replace_the_whole_table(self):
        self.assertEqual(warehouse.window_predicate(TABLES["dim_users"], t.Window(None, None)), "TRUE")
        self.assertEqual(warehouse.window_predicate(TABLES["google_ads_daily"], self.window),
                         "`date` >= @start AND `date` < @end")


class Hashing(unittest.TestCase):
    def test_the_same_user_id_hashes_alike_across_tables(self):
        users, referrals = TABLES["dim_users"], TABLES["fact_referrals"]
        user_row = {c.name: None for c in users.columns} | {"user_id": "u-42", "created_at": datetime(2026, 1, 1)}
        referral_row = {c.name: None for c in referrals.columns} | {"referee_id": "u-42", "referrer_id": "u-7"}
        hashed_users = id_hashing.hash_batch(users, SALT, t.convert_batch(users, snowflake_batch(users, [user_row])))
        hashed_refs = id_hashing.hash_batch(referrals, SALT, t.convert_batch(referrals, snowflake_batch(referrals, [referral_row])))
        user_hash = hashed_users.column("user_id")[0].as_py()
        self.assertEqual(user_hash, hashed_refs.column("referee_id")[0].as_py())
        self.assertNotEqual(user_hash, hashed_refs.column("referrer_id")[0].as_py())
        self.assertRegex(user_hash, r"^[0-9a-f]{64}$")
        self.assertIsNone(hashed_users.column("amplitude_id")[0].as_py())  # null stays null

    def test_amplitude_ids_from_numbers_and_text_hash_alike(self):
        number = t._id_text(pa.chunked_array([pa.array([Decimal(98765)], pa.decimal128(38, 0))]))
        text = pa.chunked_array([pa.array(["98765"])])
        self.assertEqual(id_hashing._hash_column(SALT, "amplitude_id", number).to_pylist(),
                         id_hashing._hash_column(SALT, "amplitude_id", text).to_pylist())

    def test_id_type_and_length_prefix_separate_hashes(self):
        self.assertNotEqual(id_hashing.hash_id(SALT, "app_user_id", "1"), id_hashing.hash_id(SALT, "device_id", "1"))
        self.assertNotEqual(id_hashing.hash_id(SALT, "app_user_id", "1"), id_hashing.hash_id(SALT + b"a", "pp_user_id", "1"))

    def test_aggregate_tables_and_waiting_events_are_not_hashed(self):
        writer = mock.Mock()
        waiting = dataclasses.replace(TABLES["stg_amplitude_events"], event_types={})
        id_hashing.run([TABLES["google_ads_daily"], waiting], mock.Mock(), writer, {}, SALT)
        writer.replace.assert_not_called()

    def test_short_salt_fails(self):
        with mock.patch.object(Path, "read_bytes", return_value=b"short"), self.assertRaises(t.LoadError) as caught:
            id_hashing.read_salt("/x")
        self.assertEqual(caught.exception.code, "SALT_INVALID")


if __name__ == "__main__":
    unittest.main()
