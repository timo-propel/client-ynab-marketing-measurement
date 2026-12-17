"""What the Snowflake loader and the hashing job read: table specs, windows, and
the Arrow conversion and checks every batch passes before anything is written."""

from __future__ import annotations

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
    event_types: tuple[str, ...] | None = None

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
    def skipped(self) -> bool:
        """An empty event type list means JOB-003 hasn't approved any yet."""
        return self.event_types == ()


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
        columns = tuple(Column(f["name"], f["type"]) for f in entry["approved_fields"]) + tuple(
            Column(f["name"], "STRING", f["id_type"]) for f in entry["id_fields"] or [])
        event_types = spec.get("event_types", None)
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
            event_types=None if event_types is None else tuple(event_types),
        )
        names = [c.name for c in columns]
        if (table.date_column not in names or table.date_type not in ("DATE", "TIMESTAMP")
                or (table.mode == "window" and not (table.lookback_days > 0 and table.max_days > 0 and table.history_from))
                or (table.event_types is not None and "event_type" not in names)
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


def forbidden_text(table: Table, batch: pa.Table) -> str | None:
    """Email-like or IP-address values in approved text fail the whole run."""
    for name in table.text_columns:
        column = batch.column(name)
        if pc.any(pc.match_substring_regex(column, EMAIL_LIKE)).as_py():
            return "EMAIL_LIKE_TEXT"
        if pc.any(pc.match_substring_regex(column, IPV4)).as_py() or pc.any(pc.match_substring_regex(column, IPV6)).as_py():
            return "IP_LIKE_TEXT"
    return None


def convert_batch(table: Table, batch: pa.Table) -> pa.Table:
    """Snowflake's Arrow batch (upper-case names, Snowflake types) to the BigQuery shape."""
    expected = [c.name.upper() for c in table.columns]
    if batch.column_names != expected:
        raise LoadError("SOURCE_SHAPE_INVALID")
    converted = pa.table([_cast(batch.column(i), column) for i, column in enumerate(table.columns)],
                         schema=arrow_schema(table))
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
