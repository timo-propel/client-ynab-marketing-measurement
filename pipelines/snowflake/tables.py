"""What the Snowflake loader and the hashing job read: table specs, windows, and
the Arrow conversion and checks every batch passes before anything is written."""

from __future__ import annotations

import ipaddress
import re
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path
from typing import Mapping, Sequence

import pyarrow as pa
import pyarrow.compute as pc
import yaml

import field_lists

HERE = Path(__file__).resolve().parent
LOADS_FILE = HERE / "loads.yml"
RESTRICTED = "propel-ynab-restricted"
ANALYTICS = "propel-ynab-analytics"
LOCATION = "us-east4"
STAGING_DATASET = f"{RESTRICTED}.raw_snowflake"

# RE2 (pyarrow) has no lookbehind, so this is broader than an exact address
# match: anything shaped like an address fails, which is the safe direction.
EMAIL_LIKE = r"(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"
IPV4 = r"^\s*(?:\d{1,3}\.){3}\d{1,3}\s*$"
IPV6 = r"^\s*[0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7}\s*$"
# The same three patterns in Snowflake's POSIX syntax; REGEXP_LIKE matches the whole value.
EMAIL_LIKE_POSIX = r".*[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+[.][A-Za-z]{2,}.*"
IPV4_POSIX = r"[[:space:]]*([0-9]{1,3}[.]){3}[0-9]{1,3}[[:space:]]*"
IPV6_POSIX = r"[[:space:]]*[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7}[[:space:]]*"

ARROW_TYPES = {
    "STRING": pa.string(),
    "NUMERIC": pa.decimal128(38, 9),
    "FLOAT64": pa.float64(),
    "BOOL": pa.bool_(),
    "DATE": pa.date32(),
    "TIMESTAMP": pa.timestamp("us", tz="UTC"),
}


class LoadError(RuntimeError):
    """A bounded failure whose code contains no source value."""

    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


@dataclass(frozen=True)
class Column:
    name: str  # lowercase, as in BigQuery
    type: str  # BigQuery type; ID columns are STRING
    id_type: str | None = None  # set for ID columns, which are hashed into analytics
    source: str | None = None  # derived fields: the dropped JSON column they read
    path: str | None = None  # derived fields: the exact key in that column
    transform: str | None = None  # derived fields: text, domain, url_path or present


@dataclass(frozen=True)
class EventRule:
    """One approved event type: an optional named condition and an end date."""
    when: str | None = None  # a key of EVENT_CONDITIONS
    until: date | None = None  # exclusive


# Named conditions an event rule may require (JOB-003 D2). snowflake_loader
# turns each into SQL over the table's columns and derived fields.
EVENT_CONDITIONS = {"marketing_page_view", "event_utm_source"}


@dataclass(frozen=True)
class Window:
    start: date | None  # None: the whole table (snapshot)
    end: date | None  # exclusive

    def as_dict(self) -> dict | None:
        return None if self.start is None else {"from": self.start.isoformat(), "to": self.end.isoformat()}


@dataclass(frozen=True)
class Table:
    name: str
    snowflake_table: str
    raw: str | None  # restricted table, None for aggregate tables
    landing: str  # analytics table
    columns: tuple[Column, ...]
    field_list: Mapping
    mode: str  # snapshot | window
    date_column: str
    lookback_days: int = 0
    history_from: date | None = None
    max_days: int = 0
    partition: bool = False
    event_types: Mapping[str, EventRule] | None = None

    @property
    def target(self) -> str:
        """Where the loader writes: restricted when the table carries person IDs."""
        return self.raw or self.landing

    @property
    def id_columns(self) -> tuple[Column, ...]:
        return tuple(c for c in self.columns if c.id_type)

    @property
    def text_columns(self) -> tuple[str, ...]:
        return tuple(c.name for c in self.columns if c.type == "STRING" and not c.id_type)

    @property
    def date_type(self) -> str:
        return next(c.type for c in self.columns if c.name == self.date_column)

    @property
    def utm_columns(self) -> tuple[str, ...]:
        """UTM text, where an email-like (JOB-003, Timo, 25 Dec 2026) or IP-like value is nulled and counted."""
        return tuple(name for name in self.text_columns if "utm" in name.split("_"))

    @property
    def derived_columns(self) -> tuple[Column, ...]:
        return tuple(c for c in self.columns if c.source)

    @property
    def skipped(self) -> bool:
        """An empty event type list means JOB-003 hasn't approved any yet."""
        return self.event_types is not None and not self.event_types


def load_tables(field_list_dir: Path = field_lists.FIELD_LIST_DIR, loads_file: Path = LOADS_FILE) -> dict[str, Table]:
    loads = yaml.safe_load(Path(loads_file).read_text())
    if not isinstance(loads, dict) or loads.get("version") != 1:
        raise LoadError("CONFIG_INVALID")
    specs = loads.get("tables") or {}
    tables = {}
    for path in sorted(Path(field_list_dir).glob("*.yml")):
        name = path.stem
        entry = field_lists.load_field_list(path)["sources"][0]
        spec = specs.get(name)
        if not isinstance(spec, dict) or spec.get("mode") not in ("snapshot", "window"):
            raise LoadError("CONFIG_INVALID")
        # Approved, then IDs, then derived: the BigQuery tables add columns at the end.
        columns = tuple(Column(f["name"], f["type"]) for f in entry["approved_fields"]) + tuple(
            Column(f["name"], "STRING", f["id_type"]) for f in entry["id_fields"] or []) + tuple(
            Column(f["name"], f["type"], source=f["from"], path=f["path"], transform=f["transform"])
            for f in entry.get("derived_fields") or [])
        try:
            event_types = None if spec.get("event_types") is None else {
                name: EventRule(when=(rule or {}).get("when"),
                                until=date.fromisoformat((rule or {})["until"]) if (rule or {}).get("until") else None)
                for name, rule in spec["event_types"].items()}
        except (AttributeError, TypeError, ValueError):
            raise LoadError("CONFIG_INVALID") from None
        history = spec.get("history_from")
        table = Table(
            name=name,
            snowflake_table=entry["snowflake_table"],
            raw=entry.get("source"),
            landing=entry["destination"],
            columns=columns,
            field_list={"version": 1, "sources": [entry]},
            mode=spec["mode"],
            date_column=spec["date_column"],
            lookback_days=int(spec.get("lookback_days", 0)),
            history_from=date.fromisoformat(history) if history else None,
            max_days=int(spec.get("max_days", 0)),
            partition=bool(spec.get("partition", False)),
            event_types=event_types,
        )
        names = [c.name for c in columns]
        if (table.date_column not in names or table.date_type not in ("DATE", "TIMESTAMP")
                or (table.mode == "window" and not (table.lookback_days > 0 and table.max_days > 0 and table.history_from))
                or (table.event_types is not None and "event_type" not in names)
                or any(rule.when is not None and rule.when not in EVENT_CONDITIONS
                       for rule in (table.event_types or {}).values())
                or not table.landing.startswith(f"{ANALYTICS}.landing_snowflake.")
                or (table.raw and not table.raw.startswith(f"{RESTRICTED}.raw_snowflake."))):
            raise LoadError("CONFIG_INVALID")
        tables[name] = table
    if set(tables) != set(specs):
        raise LoadError("CONFIG_INVALID")
    return tables


def select_tables(tables: Mapping[str, Table], names: str | None) -> list[Table]:
    if not names or not names.strip():
        return list(tables.values())
    chosen = [name.strip() for name in names.split(",") if name.strip()]
    if any(name not in tables for name in chosen) or len(set(chosen)) != len(chosen):
        raise LoadError("TABLES_INVALID")
    return [tables[name] for name in chosen]


def resolve_window(table: Table, start: str | None, end: str | None, today: date) -> Window:
    """Snapshot tables are read whole. Window tables default to the last
    lookback_days completed UTC days; `start` may be a date or `history`."""
    if table.mode == "snapshot":
        return Window(None, None)
    try:
        last = date.fromisoformat(end) if end else today
        if start == "history":
            first = table.history_from
        else:
            first = date.fromisoformat(start) if start else last - timedelta(days=table.lookback_days)
    except ValueError:
        raise LoadError("WINDOW_INVALID") from None
    first = max(first, table.history_from)
    if last > today or first >= last:
        raise LoadError("WINDOW_INVALID")
    if (last - first).days > table.max_days:
        raise LoadError("WINDOW_TOO_LONG")
    return Window(first, last)


def check_schema(table: Table, live: Sequence[tuple[str, str]]) -> None:
    """The live Snowflake columns must match the field list exactly (fail closed)."""
    schemas = {table.snowflake_table: [{"name": name, "type": kind} for name, kind in live]}
    found = field_lists.problems(table.field_list, schemas)
    if any(problem.endswith("column in no group") for problem in found):
        raise LoadError("UNKNOWN_SOURCE_FIELDS")
    if found:
        raise LoadError("SOURCE_SCHEMA_INVALID")


def arrow_schema(table: Table) -> pa.Schema:
    return pa.schema([pa.field(c.name, ARROW_TYPES[c.type]) for c in table.columns])


def _id_text(array: pa.ChunkedArray) -> pa.ChunkedArray:
    kind = array.type
    if pa.types.is_string(kind) or pa.types.is_large_string(kind):
        return array.cast(pa.string())
    if pa.types.is_integer(kind) or (pa.types.is_decimal(kind) and kind.scale == 0):
        return array.cast(pa.string())  # 123, never 123.0, so text and number IDs hash alike
    raise LoadError("ID_TYPE_INVALID")


def _cast(array: pa.ChunkedArray, column: Column) -> pa.ChunkedArray:
    if column.id_type:
        return _id_text(array)
    if column.transform in CLEANERS:
        if not (pa.types.is_string(array.type) or pa.types.is_large_string(array.type) or pa.types.is_null(array.type)):
            raise LoadError("CAST_FAILED")
        clean = CLEANERS[column.transform]
        return pa.chunked_array([pa.array([clean(v) for v in array.to_pylist()], pa.string())])
    target = ARROW_TYPES[column.type]
    try:
        if column.type == "TIMESTAMP":
            if not pa.types.is_timestamp(array.type):
                raise LoadError("CAST_FAILED")
            if array.type.tz is None:
                array = pc.assume_timezone(array, "UTC")  # Snowflake TIMESTAMP_NTZ holds UTC
            return pc.cast(array, target, safe=False)  # ns to us drops only sub-microseconds
        return array.cast(target)
    except LoadError:
        raise
    except (pa.ArrowInvalid, pa.ArrowNotImplementedError, pa.ArrowTypeError):
        raise LoadError("CAST_FAILED") from None


# Path segments that are, or are followed by, a personal token: invite, reset,
# confirmation and referral links, emails, UUIDs, and long opaque or numeric IDs.
TOKEN_PREFIXES = {
    "invite", "invites", "invitation", "invitations", "join", "accept", "reset", "reset-password", "reset_password",
    "password", "passwords", "confirm", "confirmation", "confirmations", "verify", "verification", "token", "tokens",
    "unsubscribe", "magic", "magic-link", "login-link", "referral", "referrals", "refer", "r", "gift", "gifts",
    "redeem", "share", "shared", "users", "user", "u", "family", "email",
}
UUID = re.compile(r"^[0-9a-fA-F]{8}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{12}$")
MASK = ":token"


SEPARATORS = re.compile(r"[-_.~+]")


def token_reason(segment: str, previous: str | None) -> str | None:
    """Why a path segment may carry a personal token, or None for site structure.
    Hyphenated lowercase slugs such as 34-day-free-trial stay readable."""
    if not segment:
        return None
    if previous is not None and previous.lower() in TOKEN_PREFIXES:
        return "after token keyword"
    if "@" in segment or "%40" in segment.lower():
        return "email-like"
    if UUID.match(segment):
        return "uuid"
    if segment.isdigit() and len(segment) >= 6:
        return "long number"
    # Opaque tokens and hashes: one run of 12+ characters mixing letters and digits.
    if any(len(piece) >= 12 and any(c.isdigit() for c in piece) and any(c.isalpha() for c in piece)
           for piece in SEPARATORS.split(segment)):
        return "opaque letters and digits"
    # Base64-style tokens whose separators split them into short runs; slugs are lowercase.
    if (len(segment) >= 16 and any(c.isdigit() for c in segment) and any(c.isupper() for c in segment)
            and any(c.islower() for c in segment)):
        return "mixed case with digits"
    return None


def path_segments(value: str | None) -> list[str] | None:
    """The path's segments without query string or fragment, or None."""
    if value is None:
        return None
    path = re.split(r"[?#;]", value.strip(), maxsplit=1)[0]
    return path.split("/") if path else None


def mask_path(value: str | None) -> str | None:
    """Keep only the path; replace segments that may carry personal tokens with :token."""
    segments = path_segments(value)
    if segments is None:
        return None
    return "/".join(MASK if token_reason(segment, segments[i - 1] if i else None) else segment
                    for i, segment in enumerate(segments))


def clean_domain(value: str | None) -> str | None:
    """Lowercase host only; IP literals are dropped (decision 6)."""
    if value is None:
        return None
    host = value.strip().lower().split("/", 1)[0].rsplit("@", 1)[-1]
    host = host.rsplit(":", 1)[0] if host.count(":") == 1 else host
    if not host:
        return None
    # Anything the IP check would stop on goes too, such as 010.0.0.1 or 999.1.1.1, which aren't valid addresses.
    if re.search(IPV4, host) or re.search(IPV6, host.strip("[]").split("%", 1)[0]):
        return None
    try:
        ipaddress.ip_address(host.strip("[]"))
        return None
    except ValueError:
        return host


def clean_text(value: str | None) -> str | None:
    text = value.strip() if value is not None else None
    return text or None


CLEANERS = {"text": clean_text, "domain": clean_domain, "url_path": mask_path}


def forbidden_text(table: Table, batch: pa.Table) -> str | None:
    """Email-like or IP-address values in approved text fail the whole run."""
    for name in table.text_columns:
        column = batch.column(name)
        # The table and column names come from the field list, so they are fixed text, never values.
        if pc.any(pc.match_substring_regex(column, EMAIL_LIKE)).as_py():
            return f"EMAIL_LIKE_TEXT_{table.name}.{name}"
        if pc.any(pc.match_substring_regex(column, IPV4)).as_py() or pc.any(pc.match_substring_regex(column, IPV6)).as_py():
            return f"IP_LIKE_TEXT_{table.name}.{name}"
    return None


NULLED_UTMS = "personal_utm_nulled"


def null_personal_utms(table: Table, batch: pa.Table, stats: dict[str, int] | None) -> pa.Table:
    """An email-like or IP-like UTM value becomes null and is counted instead of failing the run,
    so one newsletter link can't stop every daily load. Only the count is kept."""
    for name in table.utm_columns:
        column = batch.column(name)
        hits = pc.or_(pc.or_(pc.match_substring_regex(column, EMAIL_LIKE), pc.match_substring_regex(column, IPV4)),
                      pc.match_substring_regex(column, IPV6))
        hits = pc.fill_null(hits, False)
        nulled = pc.sum(hits).as_py() or 0
        if nulled:
            index = batch.column_names.index(name)
            batch = batch.set_column(index, batch.field(index), pc.if_else(hits, pa.scalar(None, pa.string()), column))
        if stats is not None:
            stats[NULLED_UTMS] = stats.get(NULLED_UTMS, 0) + nulled
    return batch


def convert_batch(table: Table, batch: pa.Table, stats: dict[str, int] | None = None) -> pa.Table:
    """Snowflake's Arrow batch (upper-case names, Snowflake types) to the BigQuery shape."""
    expected = [c.name.upper() for c in table.columns]
    if batch.column_names != expected:
        raise LoadError("SOURCE_SHAPE_INVALID")
    converted = pa.table([_cast(batch.column(i), column) for i, column in enumerate(table.columns)],
                         schema=arrow_schema(table))
    converted = null_personal_utms(table, converted, stats)
    if code := forbidden_text(table, converted):
        raise LoadError(code)
    return converted


def day_keys(table: Table, batch: pa.Table) -> pa.ChunkedArray:
    """The UTC day of each row's date column as YYYY-MM-DD, or `null`."""
    days = pc.strftime(batch.column(table.date_column), format="%Y-%m-%d")
    return pc.fill_null(days, "null")


def count_days(table: Table, batch: pa.Table, into: dict[str, int]) -> None:
    counts = pc.value_counts(day_keys(table, batch))
    for item in counts.to_pylist():
        into[item["values"]] = into.get(item["values"], 0) + item["counts"]
