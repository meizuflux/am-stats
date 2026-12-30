"""Build snapshot tables without key indexes, then check the same key rules in bulk.

``schema.sql`` stays the one place that declares keys. DuckDB enforces PRIMARY KEY,
UNIQUE and FOREIGN KEY through indexes updated row by row, which dominated import time
and made up most of the file. The bulk tables keep their NOT NULL, CHECK and DEFAULT
rules inline; ``check`` runs one query per declared key instead.
"""

import re
from functools import lru_cache
from pathlib import Path

import duckdb

SCHEMA = Path(__file__).with_name("schema.sql")


@lru_cache(maxsize=1)
def _model():
    """Read the declared schema from a scratch database: (table DDL, key rules)."""
    with duckdb.connect() as db:
        db.execute(SCHEMA.read_text())
        columns, checks, keys = {}, {}, []
        for table, name, kind, nullable, default in db.execute("""
            SELECT table_name, column_name, data_type, is_nullable, column_default
            FROM duckdb_columns() WHERE NOT internal ORDER BY table_oid, column_index
        """).fetchall():
            columns.setdefault(table, []).append(
                f'"{name}" {kind}' + ("" if nullable else " NOT NULL")
                + (f" DEFAULT {default}" if default is not None else ""))
        for table, kind, text, names, parent, parent_names in db.execute("""
            SELECT table_name, constraint_type, constraint_text, constraint_column_names,
                   referenced_table, referenced_column_names
            FROM duckdb_constraints() ORDER BY table_oid, constraint_index
        """).fetchall():
            if kind == "CHECK":
                checks.setdefault(table, []).append(text)
            elif kind != "NOT NULL":
                keys.append((table, kind, tuple(names), parent, tuple(parent_names or ())))
        ddl = dict(db.execute("SELECT table_name, sql FROM duckdb_tables()").fetchall())
    # Parents first, as written; catalog ids change when a child references a table.
    full = {table: ddl[table] for table in re.findall(r"^CREATE TABLE (\w+)", SCHEMA.read_text(), re.M)}
    keyless = {table: f"CREATE TABLE {table} ({', '.join(columns[table] + checks.get(table, []))})"
               for table in full}
    return full, keyless, tuple(keys)


def create(db, bulk):
    """Create every table; those in ``bulk`` get no key indexes and must pass ``check``."""
    full, keyless, _ = _model()
    for table, ddl in full.items():
        db.execute(keyless[table] if table in bulk else ddl)


def rules(bulk):
    return [rule for rule in _model()[2] if rule[0] in bulk]


def check(db, bulk):
    """Raise if any declared key of a ``bulk`` table is violated."""
    for table, kind, names, parent, parent_names in rules(bulk):
        cols = ", ".join(names)
        # As in SQL keys, a NULL part exempts the row. Primary key columns are NOT NULL.
        present = " AND ".join(f"{name} IS NOT NULL" for name in names)
        if kind == "FOREIGN KEY":
            match = " AND ".join(f"p.{p}=c.{c}" for p, c in zip(parent_names, names, strict=True))
            sql = f"SELECT 1 FROM (SELECT {cols} FROM {table} WHERE {present}) c ANTI JOIN {parent} p ON {match} LIMIT 1"
        else:
            sql = f"SELECT 1 FROM {table} WHERE {present} GROUP BY {cols} HAVING count(*)>1 LIMIT 1"
        if db.execute(sql).fetchone():
            raise ValueError(f"{kind} violated: {table}({cols})")


def strip_report_keys(db):
    """Drop key indexes from the filled ``library_*`` report tables: 256 KB each for a few rows."""
    declared = _model()[0]
    for (table,) in db.execute("""
        SELECT table_name FROM duckdb_tables()
        WHERE has_primary_key AND NOT temporary ORDER BY table_name
    """).fetchall():
        if table not in declared:
            db.execute(f"CREATE OR REPLACE TABLE {table} AS FROM {table}")
