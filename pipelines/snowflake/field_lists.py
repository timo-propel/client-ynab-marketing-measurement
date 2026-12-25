"""Load the Snowflake field lists and check them against the tables' described schemas."""
import json
import re
from pathlib import Path

import yaml

HERE = Path(__file__).parent
FIELD_LIST_DIR = HERE / "field_lists"
SCHEMA_FILE = HERE / "source_schemas.json"

ID_TYPES = {
    "app_user_id",
    "amplitude_id",
    "device_id",
    "advertising_id",
    "subscription_id",
    "family_id",
    "support_user_id",
}
# Snowflake type -> BigQuery type an approved field keeps.
BIGQUERY_TYPE = {
    "TEXT": "STRING",
    "NUMBER": "NUMERIC",
    "FLOAT": "FLOAT64",
    "BOOLEAN": "BOOL",
    "DATE": "DATE",
    "TIMESTAMP_TZ": "TIMESTAMP",
    "TIMESTAMP_NTZ": "TIMESTAMP",
    "TIMESTAMP_LTZ": "TIMESTAMP",
    "VARIANT": "JSON",
    "ARRAY": "JSON",
    "OBJECT": "JSON",
}
# Column names that hold contact details, IPs, precise location or credentials: always dropped.
MUST_DROP = re.compile(
    r"(^|_)EMAIL$|EMAIL_ADDRESS|(^|_)IP(_|$)|IP_ADDRESS|PHONE|"
    r"^(FIRST|LAST|FULL)_?NAME$|NAME_ON_CARD|FIRSTNAME|LASTNAME|"
    r"STREET|ADDRESS|(^|_)ZIP$|POSTAL|LOCATION_LAT|LOCATION_LNG|"
    r"PASSWORD|TOKEN|SECRET|RECEIPT|CARD_NUMBER"
)


# derived_fields read one path of a dropped JSON column. These paths carry full
# URLs, page titles or click IDs and never leave as text (JOB-003 D2).
JSON_TYPES = {"VARIANT", "OBJECT"}
FORBIDDEN_PATHS = {"[Amplitude] Page URL", "[Amplitude] Page Location", "[Amplitude] Page Title", "referrer"}
PRESENCE_ONLY_PATHS = {"gclid", "fbclid", "ttclid", "msclkid", "wbraid", "gbraid", "dclid", "twclid", "li_fat_id"}
TRANSFORMS = {"text": "STRING", "domain": "STRING", "url_path": "STRING", "present": "BOOL"}
JSON_PATH = re.compile(r"^[A-Za-z0-9_\[\] ]+$")


def load_schemas(path=SCHEMA_FILE):
    return json.loads(Path(path).read_text())


def load_field_list(path):
    return yaml.safe_load(Path(path).read_text())


def problems(field_list, schemas):
    """Return a list of problems; empty means the field list is valid."""
    if field_list.get("version") != 1 or len(field_list.get("sources") or []) != 1:
        return ["needs version 1 and exactly one source entry"]
    entry = field_list["sources"][0]
    table = entry.get("snowflake_table")
    if table not in schemas:
        return [f"{table}: no described schema"]
    columns = {c["name"].lower(): c["type"] for c in schemas[table]}
    out = []
    if not entry.get("destination"):
        out.append(f"{table}: missing destination")
    # Tables with person IDs land in restricted (source) and are hashed into
    # analytics; aggregate tables without IDs land straight in analytics.
    if bool(entry.get("source")) != bool(entry.get("id_fields")):
        out.append(f"{table}: needs a restricted source exactly when it has id_fields")
    seen = {}
    for group in ("approved_fields", "id_fields", "dropped_fields"):
        for field in entry.get(group) or []:
            name = field["name"]
            if name in seen:
                out.append(f"{table}.{name}: in {seen[name]} and {group}")
            seen[name] = group
            if name not in columns:
                out.append(f"{table}.{name}: not a column of the table")
                continue
            if group == "approved_fields" and field.get("type") != BIGQUERY_TYPE.get(columns[name]):
                out.append(f"{table}.{name}: type {field.get('type')} doesn't match {columns[name]}")
            if group == "id_fields" and field.get("id_type") not in ID_TYPES:
                out.append(f"{table}.{name}: unknown id_type {field.get('id_type')}")
            if group == "dropped_fields" and not field.get("reason"):
                out.append(f"{table}.{name}: dropped without a reason")
            if group != "dropped_fields" and MUST_DROP.search(name.upper()):
                out.append(f"{table}.{name}: must be dropped")
    for name in columns:
        if name not in seen:
            out.append(f"{table}.{name}: column in no group")
    for field in entry.get("derived_fields") or []:
        name, origin, path = field.get("name"), field.get("from"), field.get("path")
        if name in seen or name in columns:
            out.append(f"{table}.{name}: derived field name is already used")
            continue
        seen[name] = "derived_fields"
        if seen.get(origin) != "dropped_fields" or columns.get(origin) not in JSON_TYPES:
            out.append(f"{table}.{name}: must read a dropped JSON column")
        if not isinstance(path, str) or not JSON_PATH.fullmatch(path) or path in FORBIDDEN_PATHS:
            out.append(f"{table}.{name}: path not allowed")
        elif path in PRESENCE_ONLY_PATHS and field.get("transform") != "present":
            out.append(f"{table}.{name}: click IDs load only as present or not")
        if TRANSFORMS.get(field.get("transform")) != field.get("type"):
            out.append(f"{table}.{name}: transform and type don't match")
        if MUST_DROP.search(name.upper()):
            out.append(f"{table}.{name}: must be dropped")
    return out
