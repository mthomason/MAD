#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Financial exact-decimal differential acceptance harness.

Runs deterministic exact-decimal checks across live PostgreSQL, MySQL and SQL
Server test servers and a local SQLite fixture, plus document capture/refresh,
report predicates, rendering/exports and legacy mapping characterization.

The script creates uniquely named temporary databases/users on the stock test
servers, drops every one of them in a ``finally`` block, and writes only
sanitized results.  Credentials are read from a payroll state directory when
present, otherwise from the documented stock test-server values.  No password
is written to the output JSON or the console.
"""

from __future__ import annotations

import argparse
import csv
import datetime as _dt
import json
import os
import re
import secrets
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent.parent
DEFAULT_CLI = REPO_ROOT / "Mac" / "build" / "mad-cli" / "mad"
MESSAGES = REPO_ROOT / "CLI" / "Resources" / "Messages.json"

# Documented stock test-server defaults (TestDatabase/payroll/lib/payroll_live.py).
STOCK_DEFAULTS = {
    "mysql": {"container": "mad-mysql", "host": "127.0.0.1", "port": 13306,
              "user": "root", "password": "root"},
    "postgres": {"container": "mad-postgres", "host": "127.0.0.1", "port": 5432,
                 "user": "mad", "password": "mad_test_pw"},
    "sqlserver": {"container": "mad-mssql", "host": "127.0.0.1", "port": 1433,
                  "user": "sa", "password": "Root1@Root2"},
}

SECRETS: set[str] = set()


def sanitize(text: str) -> str:
    result = text or ""
    for secret in sorted((s for s in SECRETS if s and len(s) >= 3), key=len, reverse=True):
        result = result.replace(secret, "***")
    return result


def load_stock(state_dir: Path | None) -> dict:
    data = None
    candidates = []
    if state_dir:
        candidates.append(Path(state_dir) / "credentials.json")
    candidates.append(REPO_ROOT / "TestDatabase" / "payroll" / ".state" / "credentials.json")
    for path in candidates:
        if path.exists():
            data = json.loads(path.read_text(encoding="utf-8"))
            break
    stock = dict(STOCK_DEFAULTS)
    endpoints = {}
    if data:
        raw_stock = data.get("stock") or {}
        if raw_stock.get("mysqlRootPassword"):
            stock["mysql"]["password"] = raw_stock["mysqlRootPassword"]
        if raw_stock.get("postgresAdmin"):
            user, password = raw_stock["postgresAdmin"]
            stock["postgres"]["user"], stock["postgres"]["password"] = user, password
        if raw_stock.get("sqlserverSA"):
            user, password = raw_stock["sqlserverSA"]
            stock["sqlserver"]["user"], stock["sqlserver"]["password"] = user, password
        endpoints = data.get("endpoints") or {}
    for name in stock:
        SECRETS.add(stock[name]["password"])
    if isinstance(endpoints.get("postgresA"), dict):
        stock["postgres"]["host"] = endpoints["postgresA"].get("host", stock["postgres"]["host"])
        stock["postgres"]["port"] = int(endpoints["postgresA"].get("port", stock["postgres"]["port"]))
    return stock


def run_process(args: list[str], *, input_bytes: bytes | None = None,
                env_extra: dict | None = None, check: bool = True,
                timeout: int = 120):
    env = os.environ.copy()
    if env_extra:
        env.update(env_extra)
    proc = subprocess.run(args, input=input_bytes, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, env=env, timeout=timeout)
    if check and proc.returncode != 0:
        message = sanitize((proc.stderr or proc.stdout).decode("utf-8", "replace"))[:1200]
        raise RuntimeError(f"command failed ({proc.returncode}): {' '.join(args[:4])}: {message}")
    return proc


class StockClients:
    def __init__(self, stock: dict, docker: str = "docker"):
        self.stock = stock
        self.docker = docker

    def mysql(self, sql: str, database: str | None = None, *, user: str | None = None,
              password: str | None = None, check: bool = True) -> subprocess.CompletedProcess:
        cfg = self.stock["mysql"]
        user = user or cfg["user"]
        password = password if password is not None else cfg["password"]
        args = ["exec", "-i", "-e", "MYSQL_PWD", cfg["container"], "mysql",
                f"--user={user}", "--default-character-set=utf8mb4", "--batch", "--skip-column-names"]
        if database:
            args.append(database)
        return run_process([self.docker] + args, input_bytes=sql.encode("utf-8") + b"\n",
                           env_extra={"MYSQL_PWD": password}, check=check)

    def psql(self, sql: str, database: str = "postgres", *, user: str | None = None,
             password: str | None = None, host: str | None = None,
             check: bool = True) -> subprocess.CompletedProcess:
        cfg = self.stock["postgres"]
        user = user or cfg["user"]
        password = password if password is not None else cfg["password"]
        args = ["exec", "-i", "-e", "PGPASSWORD", cfg["container"], "psql", "-X",
                "-v", "ON_ERROR_STOP=1", f"--username={user}", f"--dbname={database}",
                "--tuples-only", "--no-align", "--quiet"]
        if host:
            args += [f"--host={host}"]
        return run_process([self.docker] + args, input_bytes=sql.encode("utf-8") + b"\n",
                           env_extra={"PGPASSWORD": password}, check=check)

    def sqlcmd(self, sql: str, database: str = "master", *, user: str | None = None,
               password: str | None = None, check: bool = True) -> subprocess.CompletedProcess:
        cfg = self.stock["sqlserver"]
        user = user or cfg["user"]
        password = password if password is not None else cfg["password"]
        if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", database):
            raise RuntimeError("unsafe database identifier")
        inner = f"/opt/mssql-tools18/bin/sqlcmd -S localhost -C -b -h -1 -W -d {database}"
        args = ["exec", "-i", "-e", "SQLCMDUSER", "-e", "SQLCMDPASSWORD",
                cfg["container"], "sh", "-c", inner]
        script = ("SET NOCOUNT ON;\n" + sql + "\n").encode("utf-8")
        return run_process([self.docker] + args, input_bytes=script,
                           env_extra={"SQLCMDUSER": user, "SQLCMDPASSWORD": password}, check=check)


@dataclass
class RunResult:
    rc: int
    ok: bool
    parsed: dict
    error_code: str | None
    error_reason: str | None
    error_message: str | None
    rows: list | None
    columns: list | None

    @property
    def error(self) -> dict:
        return {
            "code": self.error_code,
            "reason": self.error_reason,
            "message": self.error_message,
        }


class Harness:
    def __init__(self, cli: Path, stock: dict, work: Path, out_path: Path | None,
                 drivers: list[str] | None = None):
        self.cli = Path(cli)
        self.stock = stock
        self.clients = StockClients(stock)
        self.drivers = set(drivers or ["pg", "mysql", "mssql", "sqlite"])
        self.work = work
        self.out_path = out_path
        self.token = secrets.token_hex(4)
        self.pw = "Fin1!" + secrets.token_hex(12)
        SECRETS.add(self.pw)
        self.mysql_db = f"mad_fin_{self.token}"
        self.mysql_user = f"mad_fin_{self.token}"
        self.pg_db = f"mad_fin_{self.token}"
        self.pg_user = f"mad_fin_{self.token}"
        self.mssql_db = f"MadFin{self.token}"
        self.mssql_user = f"mad_fin_{self.token}"
        self.checks: list[dict] = []
        self.notes: list[str] = []
        self.created = {"mysql": False, "postgres": False, "sqlserver": False}
        self.bindings_path: Path | None = None
        self.live_map: Path | None = None
        self.live_secrets: Path | None = None
        self.local_bindings: Path | None = None
        self.snapshots: dict[str, Path] = {}
        self.env = os.environ.copy()
        if MESSAGES.exists():
            self.env["MAD_CLI_MESSAGES"] = str(MESSAGES)
        self._program_counter = 0
        self._doc_cred_counter = 0

    def live_drivers(self) -> list[str]:
        return [name for name in ("pg", "mysql", "mssql") if name in self.drivers]

    # ------------------------------------------------------------ recording ---

    def record(self, group: str, name: str, expected, observed, *,
               known_defect: bool = False, characterization: bool = False,
               detail: str | None = None) -> None:
        equal = observed == expected
        if equal:
            status = "pass"
        elif known_defect:
            status = "known-defect"
        elif characterization:
            status = "changed-characterization"
        else:
            status = "fail"
        entry = {
            "group": group,
            "name": name,
            "status": status,
            "expected": expected,
            "observed": observed,
        }
        if detail:
            entry["detail"] = sanitize(detail)
        self.checks.append(entry)
        if not equal and not known_defect:
            print(f"[{status}] {group}/{name}: expected {expected!r} observed {observed!r}")

    def record_error(self, group: str, name: str, result: RunResult,
                     expected_code: str, expected_reason: str | None = None,
                     known_defect: bool = False, require_message: str | None = None,
                     characterization: bool = False) -> None:
        expected = {"code": expected_code, "reason": expected_reason}
        observed = {"code": result.error_code, "reason": result.error_reason}
        if require_message:
            expected["message_contains"] = require_message
            observed["message"] = sanitize(result.error_message or "")
            ok = (observed["code"] == expected_code and
                  observed["reason"] == expected_reason and
                  require_message in observed["message"])
            status = ("pass" if ok else
                      ("known-defect" if known_defect else
                       ("changed-characterization" if characterization else "fail")))
            entry = {"group": group, "name": name, "status": status,
                     "expected": expected, "observed": observed}
            self.checks.append(entry)
            if not ok and not known_defect:
                print(f"[{status}] {group}/{name}: expected {expected!r} observed {observed!r}")
            return
        self.record(group, name, expected, observed,
                    known_defect=known_defect, characterization=characterization)

    # --------------------------------------------------------------- CLI ---

    def cli_json(self, args: list[str], *, timeout: int = 120) -> RunResult:
        proc = subprocess.run([str(self.cli)] + args, capture_output=True, text=True,
                              env=self.env, timeout=timeout)
        parsed = {}
        text = (proc.stdout or "").strip()
        if text:
            try:
                parsed = json.loads(text)
            except json.JSONDecodeError:
                parsed = {"_raw": sanitize(text)[:400]}
        error = parsed.get("error") if isinstance(parsed, dict) else None
        if not isinstance(error, dict):
            error = {}
        ok = bool(parsed.get("ok")) and proc.returncode == 0
        return RunResult(
            rc=proc.returncode, ok=ok, parsed=parsed,
            error_code=error.get("code"), error_reason=error.get("reason"),
            error_message=sanitize(error.get("message") or ""),
            rows=parsed.get("rows") if isinstance(parsed, dict) else None,
            columns=parsed.get("columns") if isinstance(parsed, dict) else None)

    def program(self, sql: str) -> Path:
        self._program_counter += 1
        path = self.work / f"program-{self._program_counter}.madql"
        path.write_text(sql, encoding="utf-8")
        return path

    def run_madql(self, sql: str, *, live: bool = False, params: list[str] | None = None,
                  bindings: Path | None = None) -> RunResult:
        program = self.program(sql)
        args = ["run", str(program), "--bindings", str(bindings or self.bindings_path), "--json"]
        if live:
            args += ["--credential-map", str(self.live_map),
                     "--credential-dir", str(self.live_secrets)]
        for param in params or []:
            args += ["--param", param]
        return self.cli_json(args)

    def run_local(self, sql: str, *, params: list[str] | None = None) -> RunResult:
        return self.run_madql(sql, live=False, params=params, bindings=self.local_bindings)

    # ------------------------------------------------------------- setup ---

    def setup(self) -> None:
        self._setup_live()
        self._setup_local()
        self._write_bindings()
        self._provision_live_credentials()

    def _setup_live(self) -> None:
        # PostgreSQL
        if "pg" in self.drivers:
            self.clients.psql(
                f"CREATE ROLE \"{self.pg_user}\" LOGIN PASSWORD '{self.pw}';\n"
                f"CREATE DATABASE \"{self.pg_db}\" OWNER \"{self.pg_user}\";")
            self.created["postgres"] = True
        pg_ddl = """
CREATE TABLE "FinStandard" (id INT PRIMARY KEY, amount NUMERIC(18,4));
INSERT INTO "FinStandard" VALUES
 (1,12345678901234.5678),(2,0.0001),(3,-40.1000),(4,0.0000),(5,NULL),
 (6,99999999999999.9999),(7,-99999999999999.9999),(8,40.0000),(9,2.0000),(10,10.0000);
CREATE TABLE "FinWide" (id INT PRIMARY KEY, amount NUMERIC(38,10));
INSERT INTO "FinWide" VALUES
 (1,1234567890123456789012345678.0123456789),
 (2,-1234567890123456789012345678.0123456789),
 (3,0.0000000001),(4,9007199254740993.0000000000),(5,0.0000000000),(6,NULL);
CREATE TABLE "FinInteger" (id INT PRIMARY KEY, amount NUMERIC(38,0));
INSERT INTO "FinInteger" VALUES
 (1,99999999999999999999999999999999999999),
 (2,-99999999999999999999999999999999999999),
 (3,9007199254740993),(4,0),(5,NULL);
CREATE TABLE "FinTies" (id INT PRIMARY KEY, amount NUMERIC(18,6));
INSERT INTO "FinTies" VALUES
 (1,2.345000),(2,-2.345000),(3,1.235000),(4,-1.235000),
 (5,0.004999),(6,2.344999),(7,0.005000),(8,-0.005000);
CREATE TABLE "FinKeys" (id INT PRIMARY KEY, k NUMERIC(18,4));
INSERT INTO "FinKeys" VALUES
 (1,40.0000),(2,12345678901234.5678),(3,-40.1000),(4,0.0000),(5,NULL);
CREATE TABLE "FinJoin" (id INT PRIMARY KEY, k NUMERIC(18,4));
INSERT INTO "FinJoin" VALUES
 (1,40.0000),(2,40.0000),(3,12345678901234.5678),(4,NULL);
CREATE TABLE "FinMoney" (id INT PRIMARY KEY, amount MONEY);
INSERT INTO "FinMoney" VALUES
 (1,92233720368547758.07),(2,123456789012345.6789),(3,-1.2345),(4,0.00),(5,NULL);
CREATE TABLE "FinNumericSpecial" (id INT PRIMARY KEY, amount NUMERIC);
INSERT INTO "FinNumericSpecial" VALUES
 (1,'NaN'),(2,'Infinity'),(3,'-Infinity'),(4,'0.00'),
 (5,'12345678901234567890123456789012345678.9');
CREATE TABLE "FinFloat" (id INT PRIMARY KEY, amount DOUBLE PRECISION);
INSERT INTO "FinFloat" VALUES
 (1,0.1),(2,-123456789012345.6789),(3,'NaN'),(4,'Infinity'),(5,'-Infinity'),(6,NULL),(7,1.5);
"""
        if "pg" in self.drivers:
            self.clients.psql(pg_ddl, database=self.pg_db, user=self.pg_user,
                              password=self.pw, host="127.0.0.1")

        # MySQL
        if "mysql" in self.drivers:
            self.clients.mysql(f"CREATE DATABASE `{self.mysql_db}` CHARACTER SET utf8mb4;")
            self.clients.mysql(f"CREATE USER '{self.mysql_user}'@'%' IDENTIFIED BY '{self.pw}';")
            self.clients.mysql(f"GRANT SELECT ON `{self.mysql_db}`.* TO '{self.mysql_user}'@'%';")
            self.created["mysql"] = True
        mysql_ddl = """
CREATE TABLE FinStandard (id INT PRIMARY KEY, amount DECIMAL(18,4));
INSERT INTO FinStandard VALUES
 (1,12345678901234.5678),(2,0.0001),(3,-40.1000),(4,0.0000),(5,NULL),
 (6,99999999999999.9999),(7,-99999999999999.9999),(8,40.0000),(9,2.0000),(10,10.0000);
CREATE TABLE FinWide (id INT PRIMARY KEY, amount DECIMAL(38,10));
INSERT INTO FinWide VALUES
 (1,1234567890123456789012345678.0123456789),
 (2,-1234567890123456789012345678.0123456789),
 (3,0.0000000001),(4,9007199254740993.0000000000),(5,0.0000000000),(6,NULL);
CREATE TABLE FinInteger (id INT PRIMARY KEY, amount DECIMAL(38,0));
INSERT INTO FinInteger VALUES
 (1,99999999999999999999999999999999999999),
 (2,-99999999999999999999999999999999999999),
 (3,9007199254740993),(4,0),(5,NULL);
CREATE TABLE FinTies (id INT PRIMARY KEY, amount DECIMAL(18,6));
INSERT INTO FinTies VALUES
 (1,2.345000),(2,-2.345000),(3,1.235000),(4,-1.235000),
 (5,0.004999),(6,2.344999),(7,0.005000),(8,-0.005000);
CREATE TABLE FinKeys (id INT PRIMARY KEY, k DECIMAL(18,4));
INSERT INTO FinKeys VALUES
 (1,40.0000),(2,12345678901234.5678),(3,-40.1000),(4,0.0000),(5,NULL);
CREATE TABLE FinJoin (id INT PRIMARY KEY, k DECIMAL(18,4));
INSERT INTO FinJoin VALUES
 (1,40.0000),(2,40.0000),(3,12345678901234.5678),(4,NULL);
CREATE TABLE FinFloat (id INT PRIMARY KEY, amount DOUBLE);
INSERT INTO FinFloat VALUES (1,0.1),(2,-123456789012345.6789),(3,NULL),(4,1.5);
"""
        if "mysql" in self.drivers:
            self.clients.mysql(mysql_ddl, database=self.mysql_db)

        # SQL Server
        if "mssql" in self.drivers:
            self.clients.sqlcmd(f"CREATE DATABASE [{self.mssql_db}];")
            self.created["sqlserver"] = True
            self.clients.sqlcmd(f"CREATE LOGIN [{self.mssql_user}] WITH PASSWORD = N'{self.pw}';")
        mssql_ddl = f"""
CREATE USER [{self.mssql_user}] FOR LOGIN [{self.mssql_user}];
ALTER ROLE db_datareader ADD MEMBER [{self.mssql_user}];
CREATE TABLE FinStandard (id INT PRIMARY KEY, amount DECIMAL(18,4));
INSERT INTO FinStandard VALUES
 (1,12345678901234.5678),(2,0.0001),(3,-40.1000),(4,0.0000),(5,NULL),
 (6,99999999999999.9999),(7,-99999999999999.9999),(8,40.0000),(9,2.0000),(10,10.0000);
CREATE TABLE FinWide (id INT PRIMARY KEY, amount DECIMAL(38,10));
INSERT INTO FinWide VALUES
 (1,1234567890123456789012345678.0123456789),
 (2,-1234567890123456789012345678.0123456789),
 (3,0.0000000001),(4,9007199254740993.0000000000),(5,0.0000000000),(6,NULL);
CREATE TABLE FinInteger (id INT PRIMARY KEY, amount DECIMAL(38,0));
INSERT INTO FinInteger VALUES
 (1,99999999999999999999999999999999999999),
 (2,-99999999999999999999999999999999999999),
 (3,9007199254740993),(4,0),(5,NULL);
CREATE TABLE FinTies (id INT PRIMARY KEY, amount DECIMAL(18,6));
INSERT INTO FinTies VALUES
 (1,2.345000),(2,-2.345000),(3,1.235000),(4,-1.235000),
 (5,0.004999),(6,2.344999),(7,0.005000),(8,-0.005000);
CREATE TABLE FinKeys (id INT PRIMARY KEY, k DECIMAL(18,4));
INSERT INTO FinKeys VALUES
 (1,40.0000),(2,12345678901234.5678),(3,-40.1000),(4,0.0000),(5,NULL);
CREATE TABLE FinJoin (id INT PRIMARY KEY, k DECIMAL(18,4));
INSERT INTO FinJoin VALUES
 (1,40.0000),(2,40.0000),(3,12345678901234.5678),(4,NULL);
CREATE TABLE FinMoney (id INT PRIMARY KEY, amount MONEY);
INSERT INTO FinMoney VALUES
 (1,922337203685477.5807),(2,123456789012345.6789),(3,-1.2345),(4,0.00),(5,NULL);
CREATE TABLE FinSmallMoney (id INT PRIMARY KEY, amount SMALLMONEY);
INSERT INTO FinSmallMoney VALUES
 (1,214748.3647),(2,-214748.3648),(3,0.0000),(4,NULL);
CREATE TABLE FinFloat (id INT PRIMARY KEY, amount FLOAT);
INSERT INTO FinFloat VALUES (1,0.1),(2,-123456789012345.6789),(3,NULL),(4,1.5);
"""
        if "mssql" in self.drivers:
            self.clients.sqlcmd(mssql_ddl, database=self.mssql_db)

    def _setup_local(self) -> None:
        path = self.work / "local.sqlite3"
        connection = sqlite3.connect(path)
        try:
            connection.executescript("""
CREATE TABLE standard (id INTEGER, amount TEXT MAD_DECIMAL(18,4));
INSERT INTO standard VALUES
 (1,'12345678901234.5678'),(2,'0.0001'),(3,'-40.1000'),(4,'0.0000'),(5,NULL),
 (6,'99999999999999.9999'),(7,'-99999999999999.9999'),(8,'40.0000'),(9,'2.0000'),(10,'10.0000');
CREATE TABLE wide (id INTEGER, amount TEXT MAD_DECIMAL(38,10));
INSERT INTO wide VALUES
 (1,'1234567890123456789012345678.0123456789'),
 (2,'-1234567890123456789012345678.0123456789'),
 (3,'0.0000000001'),(4,'9007199254740993.0000000000'),(5,'0.0000000000'),(6,NULL);
CREATE TABLE integer_exact (id INTEGER, amount TEXT MAD_DECIMAL(38,0));
INSERT INTO integer_exact VALUES
 (1,'99999999999999999999999999999999999999'),
 (2,'-99999999999999999999999999999999999999'),
 (3,'9007199254740993'),(4,'0'),(5,NULL);
CREATE TABLE ties (id INTEGER, amount TEXT MAD_DECIMAL(18,6));
INSERT INTO ties VALUES
 (1,'2.345000'),(2,'-2.345000'),(3,'1.235000'),(4,'-1.235000'),
 (5,'0.004999'),(6,'2.344999'),(7,'0.005000'),(8,'-0.005000');
CREATE TABLE exact_dec (id INTEGER, amount TEXT MAD_DECIMAL(18,4));
INSERT INTO exact_dec VALUES
 (1,'12345678901234.5678'),(2,'40.00'),(3,'-40.10'),(4,'0.0000'),(5,NULL),
 (6,'-99999999999999.9999'),(7,'99999999999999.9999'),(8,'0.0001');
CREATE TABLE legacy_num (id INTEGER, amount NUMERIC(18,4));
INSERT INTO legacy_num VALUES
 (1,40.00),(2,-40.10),(3,9007199254740993),(4,12345678901234567890123456789012345678),
 (5,'abc'),(6,''),(7,NULL);
CREATE TABLE legacy_clean (id INTEGER, amount NUMERIC(18,4));
INSERT INTO legacy_clean VALUES
 (1,40.00),(2,-40.10),(3,9007199254740993),
 (4,12345678901234567890123456789012345678),(5,NULL);
CREATE TABLE legacy_filter (id INTEGER, amount NUMERIC(18,4));
INSERT INTO legacy_filter VALUES
 (1,12345678901234.5678),(2,40),(3,-40.10),(4,NULL);
CREATE TABLE typeless (id INTEGER, amount);
INSERT INTO typeless VALUES
 (1,40),(2,-40.5),(3,'abc'),(4,NULL),(5,'40.00');
CREATE TABLE join_a (id INTEGER, k TEXT MAD_DECIMAL(18,4));
INSERT INTO join_a VALUES (1,'40.00'),(2,'12345678901234.5678');
CREATE TABLE join_b (id INTEGER, k TEXT MAD_DECIMAL(18,4));
INSERT INTO join_b VALUES (1,'40.0'),(2,'40.0000'),(3,'12345678901234.5678');
CREATE TABLE group_keys (id INTEGER, k TEXT MAD_DECIMAL(18,4));
INSERT INTO group_keys VALUES (1,'40.00'),(2,'40.0'),(3,'40.0000'),(4,'-0.0'),(5,'0.0000');
CREATE TABLE malformed_exact (id INTEGER, amount TEXT MAD_DECIMAL(18,4));
INSERT INTO malformed_exact VALUES
 (1,'40.00'),(2,'not-a-number'),(3,''),(4,NULL);
CREATE TABLE malformed_numeric (id INTEGER, amount NUMERIC(18,4));
INSERT INTO malformed_numeric VALUES
 (1,40),(2,'abc'),(3,''),(4,NULL),(5,40);
CREATE TABLE overflow_sum (id INTEGER, amount TEXT MAD_DECIMAL(38,0));
INSERT INTO overflow_sum VALUES
 (1,'99999999999999999999999999999999999999'),
 (2,'99999999999999999999999999999999999999');
CREATE TABLE keys (id INTEGER, k TEXT MAD_DECIMAL(18,4));
INSERT INTO keys VALUES
 (1,'40.0000'),(2,'12345678901234.5678'),(3,'-40.1000'),(4,'0.0000'),(5,NULL);
CREATE TABLE joins (id INTEGER, k TEXT MAD_DECIMAL(18,4));
INSERT INTO joins VALUES
 (1,'40.0000'),(2,'40.0000'),(3,'12345678901234.5678'),(4,NULL);
""")
            connection.commit()
        finally:
            connection.close()
        self.local_sqlite = path

    def _write_bindings(self) -> None:
        bindings = {}
        if "pg" in self.drivers:
            bindings["pg"] = {"driver": "postgres", "host": "127.0.0.1",
                              "port": self.stock["postgres"]["port"],
                              "database": self.pg_db, "transport": "prefer"}
        if "mysql" in self.drivers:
            bindings["mysql"] = {"driver": "mysql", "host": "127.0.0.1",
                                 "port": self.stock["mysql"]["port"],
                                 "database": self.mysql_db, "transport": "prefer"}
        if "mssql" in self.drivers:
            bindings["mssql"] = {"driver": "sqlserver", "host": "127.0.0.1",
                                 "port": self.stock["sqlserver"]["port"],
                                 "database": self.mssql_db, "transport": "prefer"}
        self.bindings_path = self.work / "bindings.json"
        self.bindings_path.write_text(json.dumps(bindings), encoding="utf-8")
        self.local_bindings = self.work / "local-bindings.json"
        self.local_bindings.write_text(json.dumps(
            {"src": {"driver": "sqlite3", "file": str(self.local_sqlite)}}), encoding="utf-8")

    def _write_private(self, path: Path, data: dict) -> None:
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, (json.dumps(data, indent="\t") + "\n").encode("utf-8"))
            os.fchmod(fd, 0o600)
        finally:
            os.close(fd)

    def _provision_live_credentials(self) -> None:
        if not self.live_drivers():
            return
        map_path = self.work / "live-map.json"
        proc = subprocess.run([str(self.cli), "credentials", "template",
                               "--bindings", str(self.bindings_path),
                               "--out", str(map_path), "--json"],
                              capture_output=True, text=True, env=self.env, timeout=60, check=True)
        receipt = json.loads(proc.stdout)
        map_data = json.loads(map_path.read_text(encoding="utf-8"))
        for profile in map_data.get("profiles", []):
            profile["enabled"] = True
        self._write_private(map_path, map_data)
        versions = {p["id"]: p.get("versionId") for p in map_data.get("profiles", [])}
        secrets_dir = self.work / "live-secrets"
        secrets_dir.mkdir(mode=0o700)
        creds = {
            "pg": (self.pg_user, self.pw),
            "mysql": (self.mysql_user, self.pw),
            "mssql": (self.mssql_user, self.pw),
        }
        for entry in receipt.get("profiles", []):
            if entry["source"] not in creds:
                continue
            user, password = creds[entry["source"]]
            envelope = {
                "version": 1, "profileId": entry["profile"],
                "versionId": versions.get(entry["profile"]),
                "endpointSha256": entry["fingerprint"],
                "user": user, "password": password,
            }
            self._write_private(secrets_dir / entry["secretRef"], envelope)
        self.live_map = map_path
        self.live_secrets = secrets_dir

    def capture(self, source: str) -> tuple[Path, dict]:
        snapshot = self.work / f"{source}.snapshot.json"
        result = self.cli_json(["sources", "capture", "--bindings", str(self.bindings_path),
                                "--source", source, "--out", str(snapshot), "--live", "--json",
                                "--credential-map", str(self.live_map),
                                "--credential-dir", str(self.live_secrets)])
        if not result.ok:
            raise RuntimeError(f"capture {source} failed: {result.error}")
        self.snapshots[source] = snapshot
        return snapshot, json.loads(snapshot.read_text(encoding="utf-8"))

    def _doc_credentials(self, doc: Path, name: str) -> tuple[Path, Path]:
        self._doc_cred_counter += 1
        directory = self.work / f"doc-cred-{name}-{self._doc_cred_counter}"
        directory.mkdir(mode=0o700, exist_ok=True)
        map_path = directory / "map.json"
        proc = subprocess.run([str(self.cli), "credentials", "template", str(doc),
                               "--out", str(map_path), "--json"],
                              capture_output=True, text=True, env=self.env, timeout=60, check=True)
        entries = json.loads(proc.stdout).get("profiles", [])
        # Provide prefer-transport fingerprints matching the stock test servers.
        pre_bindings: dict[str, dict] = {}
        targets: dict[str, dict] = {}
        hint = f"{name} {doc.stem}".lower()
        for entry in entries:
            source = entry["source"]
            source_lower = source.lower()
            if "mssql" in hint or "sqlserver" in hint or source_lower.startswith("mssql"):
                target = {"driver": "sqlserver", "host": "127.0.0.1",
                          "port": self.stock["sqlserver"]["port"], "database": self.mssql_db,
                          "transport": "prefer"}
                creds = (self.mssql_user, self.pw)
            elif "mysql" in hint or source_lower.startswith("mysql"):
                target = {"driver": "mysql", "host": "127.0.0.1",
                          "port": self.stock["mysql"]["port"], "database": self.mysql_db,
                          "transport": "prefer"}
                creds = (self.mysql_user, self.pw)
            elif "pg" in hint or "postgres" in hint or source_lower.startswith("pg"):
                target = {"driver": "postgres", "host": "127.0.0.1",
                          "port": self.stock["postgres"]["port"], "database": self.pg_db,
                          "transport": "prefer"}
                creds = (self.pg_user, self.pw)
            else:
                raise RuntimeError(f"unknown document source {source!r} for {name!r}")
            pre_bindings[source] = target
            targets[source] = creds
        pre_path = directory / "pre-bindings.json"
        pre_map = directory / "pre-map.json"
        self._write_private(pre_path, pre_bindings)
        proc = subprocess.run([str(self.cli), "credentials", "template",
                               "--bindings", str(pre_path), "--out", str(pre_map), "--json"],
                              capture_output=True, text=True, env=self.env, timeout=60, check=True)
        fingerprints = {e["source"]: e["fingerprint"]
                        for e in json.loads(proc.stdout).get("profiles", [])}
        map_data = json.loads(map_path.read_text(encoding="utf-8"))
        profile_source = {e["profile"]: e["source"] for e in entries}
        for profile in map_data.get("profiles", []):
            source = profile_source.get(profile.get("id"))
            if source:
                endpoint = profile.get("endpoint")
                if isinstance(endpoint, dict):
                    endpoint["transportMode"] = "prefer"
                profile["enabled"] = True
        for binding in map_data.get("bindings", []):
            source = profile_source.get(binding.get("profileId"))
            if source and isinstance(binding.get("endpoint"), dict):
                binding["endpoint"]["transportMode"] = "prefer"
        self._write_private(map_path, map_data)
        versions = {p["id"]: p.get("versionId") for p in map_data.get("profiles", [])}
        secrets_dir = directory / "secrets"
        secrets_dir.mkdir(mode=0o700)
        for entry in entries:
            source = entry["source"]
            user, password = targets[source]
            envelope = {
                "version": 1, "profileId": entry["profile"],
                "versionId": versions.get(entry["profile"]),
                "endpointSha256": fingerprints[source],
                "user": user, "password": password,
            }
            self._write_private(secrets_dir / entry["secretRef"], envelope)
        return map_path, secrets_dir

    def save_document(self, name: str, program_sql: str, *, snapshot: Path | None = None,
                      source_bindings: Path | None = None) -> Path:
        program = self.work / f"{name}.madql"
        program.write_text(program_sql, encoding="utf-8")
        doc = self.work / f"{name}.mad"
        args = ["madql", "save", str(program), "--bindings",
                str(source_bindings or self.local_bindings),
                "--out", str(doc), "--json"]
        if snapshot is not None:
            args += ["--snapshot", str(snapshot)]
        result = self.cli_json(args)
        if not result.ok:
            raise RuntimeError(f"save {name} failed: {result.error}")
        return doc

    def refresh(self, doc: Path, *, live: bool = False, name: str | None = None) -> RunResult:
        args = ["refresh", str(doc), "--json"]
        if live:
            map_path, secrets_dir = self._doc_credentials(doc, name or doc.stem)
            args += ["--credential-map", str(map_path), "--credential-dir", str(secrets_dir),
                     "--transport", "prefer"]
        return self.cli_json(args)

    def export(self, doc: Path, fmt: str, *, filename: str | None = None,
               live: bool = False, name: str | None = None) -> tuple[RunResult, Path]:
        out = self.work / (filename or f"{doc.stem}.{fmt}")
        args = ["export", str(doc), "--cached", "--format", fmt, "--out", str(out), "--json"]
        result = self.cli_json(args)
        return result, out

    def export_live_preview(self, doc: Path, fmt: str, *, name: str | None = None) -> tuple[RunResult, Path]:
        out = self.work / f"{doc.stem}-live.{fmt}"
        map_path, secrets_dir = self._doc_credentials(doc, name or doc.stem)
        args = ["export", str(doc), "--format", fmt, "--out", str(out), "--json",
                "--credential-map", str(map_path), "--credential-dir", str(secrets_dir),
                "--transport", "prefer"]
        result = self.cli_json(args)
        return result, out

    # ------------------------------------------------------------ checks ---

    def run_checks(self) -> None:
        self.check_cross_driver_values()
        self.check_decimal_filters_and_ordering()
        self.check_parameters()
        self.check_joins_and_grouping()
        self.check_aggregates_and_overflow()
        self.check_malformed_and_legacy()
        self.check_non_finite_float_and_numeric()
        self.check_metadata_and_documents()
        self.check_sqlite_report_predicates()
        self.check_local_document_lifecycle()
        self.check_composed_queries()
        self.check_characterizations()

    def _rows(self, result: RunResult):
        return result.rows if result.ok else {"error": result.error}

    def _sorted_rows(self, result: RunResult):
        rows = self._rows(result)
        if not isinstance(rows, list):
            return rows
        def key(row):
            return tuple((0, v) if isinstance(v, (int, float)) else (1, "" if v is None else str(v))
                         for v in row)
        return sorted(rows, key=key)

    def check_cross_driver_values(self) -> None:
        standard = [[1, "12345678901234.5678"], [2, "0.0001"], [3, "-40.1000"],
                    [4, "0.0000"], [5, None], [6, "99999999999999.9999"],
                    [7, "-99999999999999.9999"], [8, "40.0000"], [9, "2.0000"], [10, "10.0000"]]
        wide = [[1, "1234567890123456789012345678.0123456789"],
                [2, "-1234567890123456789012345678.0123456789"],
                [3, "0.0000000001"], [4, "9007199254740993.0000000000"],
                [5, "0.0000000000"], [6, None]]
        integer = [[1, "99999999999999999999999999999999999999"],
                   [2, "-99999999999999999999999999999999999999"],
                   [3, "9007199254740993"], [4, "0"], [5, None]]
        ties = [[1, "2.345000"], [2, "-2.345000"], [3, "1.235000"], [4, "-1.235000"],
                [5, "0.004999"], [6, "2.344999"], [7, "0.005000"], [8, "-0.005000"]]
        cases = {"FinStandard": ("standard", standard), "FinWide": ("wide", wide),
                 "FinInteger": ("integer_exact", integer), "FinTies": ("ties", ties)}
        for driver in self.live_drivers() + ["sqlite"]:
            for table, (local_table, expected) in cases.items():
                if driver == "sqlite":
                    sql = f"SELECT t.id AS id, t.amount AS amount FROM src.{local_table} AS t ORDER BY t.id ASC;"
                    result = self.run_local(sql)
                    observed = self._rows(result)
                else:
                    sql = (f"SELECT t.id AS id, t.amount AS amount FROM {driver}.{table} AS t;")
                    result = self.run_madql(sql, live=True)
                    observed = self._sorted_rows(result)
                self.record("values", f"{driver}/{table}", expected, observed)

    def _filter_queries(self, driver: str, table: str, value: str, *,
                        source_table: str | None = None) -> list[tuple[str, str, str]]:
        if driver == "sqlite":
            local_table = source_table or table
            return [
                ("source", f"SELECT t.id AS id FROM src.{local_table} AS t WHERE t.amount = {value} ORDER BY t.id ASC;"),
                ("local", f"SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM src.{local_table} AS t) AS d WHERE d.amount = {value} ORDER BY d.id ASC;"),
            ]
        return [
            ("source", f"SELECT t.id AS id FROM {driver}.{table} AS t WHERE t.amount = {value};"),
            ("local", f"SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM {driver}.{table} AS t) AS d WHERE d.amount = {value} ORDER BY d.id ASC;"),
        ]

    def check_decimal_filters_and_ordering(self) -> None:
        expected_filters = {
            "high": ("12345678901234.5678", [[1]]),
            "negative": ("-40.1000", [[3]]),
            "integer_scale": ("40", [[8]]),
        }
        sorted_ids = [[7, "-99999999999999.9999"], [3, "-40.1000"], [4, "0.0000"],
                      [2, "0.0001"], [9, "2.0000"], [10, "10.0000"], [8, "40.0000"],
                      [1, "12345678901234.5678"], [6, "99999999999999.9999"], [5, None]]
        for driver in self.live_drivers():
            for key, (value, expected) in expected_filters.items():
                for mode, sql in self._filter_queries(driver, "FinStandard", value):
                    result = self.run_madql(sql, live=True)
                    self.record("filters", f"{driver}/{key}/{mode}", expected, self._sorted_rows(result))
            for key, value, expected in [
                ("between", "40 AND 12345678901234.5678", [[1], [8]]),
                ("in", "(40, 12345678901234.5678, -40.1)", [[1], [3], [8]]),
            ]:
                op = "BETWEEN" if key == "between" else "IN"
                for mode, sql in [
                    ("source", f"SELECT t.id AS id FROM {driver}.FinStandard AS t WHERE t.amount {op} {value};"),
                    ("local", f"SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM {driver}.FinStandard AS t) AS d WHERE d.amount {op} {value} ORDER BY d.id ASC;"),
                ]:
                    result = self.run_madql(sql, live=True)
                    self.record("filters", f"{driver}/{key}/{mode}", expected, self._sorted_rows(result))
            # NULL predicate local and source
            for mode, sql in [
                ("source", f"SELECT t.id AS id FROM {driver}.FinStandard AS t WHERE t.amount IS NULL;"),
                ("local", f"SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM {driver}.FinStandard AS t) AS d WHERE d.amount IS NULL ORDER BY d.id ASC;"),
            ]:
                result = self.run_madql(sql, live=True)
                self.record("filters", f"{driver}/null/{mode}", [[5]], self._sorted_rows(result))
            # Comparison > 40
            for mode, sql in [
                ("source", f"SELECT t.id AS id FROM {driver}.FinStandard AS t WHERE t.amount > 40;"),
                ("local", f"SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM {driver}.FinStandard AS t) AS d WHERE d.amount > 40 ORDER BY d.id ASC;"),
            ]:
                result = self.run_madql(sql, live=True)
                self.record("filters", f"{driver}/gt40/{mode}", [[1], [6]], self._sorted_rows(result))
            # Local order, all live drivers
            result = self.run_madql(
                f"SELECT d.id AS id, d.amount AS amount FROM (SELECT t.id AS id, t.amount AS amount FROM {driver}.FinStandard AS t) AS d ORDER BY d.amount ASC NULLS LAST;",
                live=True)
            self.record("sorting", f"{driver}/local", sorted_ids, self._rows(result))
        # Source-local ordering: native clause (PG) and null-rank emulation
        # (MySQL/SQL Server) must agree with the local result.
        if "pg" in self.drivers:
            result = self.run_madql(
                "SELECT t.id AS id, t.amount AS amount FROM pg.FinStandard AS t ORDER BY t.amount ASC NULLS LAST;",
                live=True)
            self.record("sorting", "pg/source", sorted_ids, self._rows(result))
        for driver in [d for d in ("mysql", "mssql") if d in self.drivers]:
            result = self.run_madql(
                f"SELECT t.id AS id, t.amount AS amount FROM {driver}.FinStandard AS t ORDER BY t.amount ASC;",
                live=True)
            self.record("sorting", f"{driver}/source", sorted_ids, self._rows(result))
        # SQLite local and source ordering.
        result = self.run_local(
            "SELECT d.id AS id, d.amount AS amount FROM (SELECT t.id AS id, t.amount AS amount FROM src.standard AS t) AS d ORDER BY d.amount ASC NULLS LAST;")
        self.record("sorting", "sqlite/local", sorted_ids, self._rows(result))
        result = self.run_local(
            "SELECT t.id AS id, t.amount AS amount FROM src.standard AS t ORDER BY t.amount ASC;")
        self.record("sorting", "sqlite/source", sorted_ids, self._rows(result))
        # SQLite exact decimal source/local filters (known executor defect).
        for key, value, expected in [
            ("high", "12345678901234.5678", [[1]]),
            ("integer_scale", "40", [[2]]),
            ("negative", "-40.10", [[3]]),
            ("gt40", "40", [[1], [7]]),
        ]:
            if key == "gt40":
                for mode, sql in [
                    ("source", "SELECT t.id AS id FROM src.exact_dec AS t WHERE t.amount > 40 ORDER BY t.id ASC;"),
                    ("local", "SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM src.exact_dec AS t) AS d WHERE d.amount > 40 ORDER BY d.id ASC;"),
                ]:
                    result = self.run_local(sql)
                    self.record("filters", f"sqlite/{key}/{mode}", expected, self._rows(result))
            else:
                for mode, sql in self._filter_queries("sqlite", "standard", value, source_table="standard"):
                    result = self.run_local(sql)
                    target = {"high": [[1]], "integer_scale": [[8]], "negative": [[3]]}[key]
                    self.record("filters", f"sqlite/standard-{key}/{mode}", target, self._rows(result))
                for mode, sql in self._filter_queries("sqlite", "exact_dec", value):
                    result = self.run_local(sql)
                    # Exact fixture stores 40.00/40.10 with fewer zeros; local normalizes.
                    target = {"high": [[1]], "integer_scale": [[2]], "negative": [[3]]}[key]
                    self.record("filters", f"sqlite/exact-{key}/{mode}", target, self._rows(result))

        # SQLite exact Decimal IN / BETWEEN / NOT IN / IS NULL parity.
        for mode, prefix, alias in [
            ("source", "SELECT t.id AS id FROM src.standard AS t", "t"),
            ("local", "SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM src.standard AS t) AS d", "d"),
        ]:
            for label, clause, expected in [
                ("between", f"{alias}.amount BETWEEN 40 AND 12345678901234.5678", [[1], [8]]),
                ("in", f"{alias}.amount IN (40, 12345678901234.5678, -40.1)", [[1], [3], [8]]),
                ("not-in", f"{alias}.amount NOT IN (40, 12345678901234.5678, -40.1)", [[2], [4], [6], [7], [9], [10]]),
                ("is-null", f"{alias}.amount IS NULL", [[5]]),
            ]:
                result = self.run_local(
                    f"{prefix} WHERE {clause} ORDER BY {alias}.id ASC;")
                self.record("filters", f"sqlite/{label}/{mode}", expected,
                            self._rows(result))

    def check_parameters(self) -> None:
        for driver in self.live_drivers() + ["sqlite"]:
            for mode in ("source", "local"):
                if driver == "sqlite":
                    table = "src.standard"
                    prefix = "SELECT t.id AS id FROM src.standard AS t" if mode == "source" else \
                        "SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM src.standard AS t) AS d"
                    where = f"WHERE {'t' if mode == 'source' else 'd'}.amount = :p"
                    sql = f"PARAMETER p DECIMAL(18,4);\n{prefix} {where} ORDER BY {'t' if mode == 'source' else 'd'}.id ASC;"
                    result = self.run_local(sql, params=['p="12345678901234.5678"'])
                else:
                    sql = (
                        "PARAMETER p DECIMAL(18,4);\n"
                        + (f"SELECT t.id AS id FROM {driver}.FinStandard AS t WHERE t.amount = :p;"
                           if mode == "source" else
                           f"SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM {driver}.FinStandard AS t) AS d WHERE d.amount = :p ORDER BY d.id ASC;")
                    )
                    result = self.run_madql(sql, live=True, params=['p="12345678901234.5678"'])
                self.record("parameters", f"{driver}/{mode}/high", [[1]], self._sorted_rows(result))
        # Parameter malformed and out-of-range rejections.
        bad_sql = ("PARAMETER p DECIMAL(18,4);\n"
                   "SELECT t.id AS id FROM src.standard AS t WHERE t.amount = :p ORDER BY t.id ASC;")
        for label, value, code, reason in [
            ("not-decimal", '"not-a-number"', "E_TYPE", "invalid_decimal"),
            ("too-many-fraction-digits", '"1.23456"', "E_UNREPRESENTABLE", "numeric_loss"),
            ("too-many-integer-digits", '"12345678901234567890.1234"', "E_UNREPRESENTABLE", "numeric_loss"),
        ]:
            result = self.run_local(bad_sql, params=[f"p={value}"])
            self.record_error("parameters", f"reject/{label}", result, code, reason)
        # Non-canonical stored text scale with parameter (SQLite source-local defect).
        param_sql = ("PARAMETER p DECIMAL(18,4);\n"
                     "SELECT t.id AS id FROM src.exact_dec AS t WHERE t.amount = :p ORDER BY t.id ASC;")
        result = self.run_local(param_sql, params=['p="40"'])
        self.record("parameters", "sqlite/noncanonical/source", [[2]], self._rows(result))
        local_sql = ("PARAMETER p DECIMAL(18,4);\n"
                     "SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM src.exact_dec AS t) AS d WHERE d.amount = :p ORDER BY d.id ASC;")
        result = self.run_local(local_sql, params=['p="40"'])
        self.record("parameters", "sqlite/noncanonical/local", [[2]], self._rows(result))

    def check_joins_and_grouping(self) -> None:
        expected_join = [[1, 1], [1, 2], [2, 3]]
        for driver in self.live_drivers():
            result = self.run_madql(
                f"SELECT a.id AS aid, b.id AS bid FROM {driver}.FinKeys AS a INNER JOIN {driver}.FinJoin AS b ON a.k = b.k;",
                live=True)
            self.record("joins", f"{driver}/source", expected_join, self._sorted_rows(result))
            result = self.run_madql(
                f"SELECT a.id AS aid, b.id AS bid FROM (SELECT x.id AS id, x.k AS k FROM {driver}.FinKeys AS x) AS a INNER JOIN (SELECT y.id AS id, y.k AS k FROM {driver}.FinJoin AS y) AS b ON a.k = b.k ORDER BY a.id ASC, b.id ASC;",
                live=True)
            self.record("joins", f"{driver}/local", expected_join, self._rows(result))
        # SQLite canonical same-value join (source and local).
        for mode, sql in [
            ("source", "SELECT a.id AS aid, b.id AS bid FROM src.keys AS a INNER JOIN src.joins AS b ON a.k = b.k ORDER BY a.id ASC, b.id ASC;"),
            ("local", "SELECT a.id AS aid, b.id AS bid FROM (SELECT x.id AS id, x.k AS k FROM src.keys AS x) AS a INNER JOIN (SELECT y.id AS id, y.k AS k FROM src.joins AS y) AS b ON a.k = b.k ORDER BY a.id ASC, b.id ASC;"),
        ]:
            result = self.run_local(sql)
            self.record("joins", f"sqlite/canonical/{mode}", expected_join, self._rows(result))
        # SQLite differing stored scale exact decimal join (known source-local defect).
        for mode, sql in [
            ("source", "SELECT a.id AS aid, b.id AS bid FROM src.join_a AS a INNER JOIN src.join_b AS b ON a.k = b.k ORDER BY a.id ASC, b.id ASC;"),
            ("local", "SELECT a.id AS aid, b.id AS bid FROM (SELECT x.id AS id, x.k AS k FROM src.join_a AS x) AS a INNER JOIN (SELECT y.id AS id, y.k AS k FROM src.join_b AS y) AS b ON a.k = b.k ORDER BY a.id ASC, b.id ASC;"),
        ]:
            result = self.run_local(sql)
            self.record("joins", f"sqlite/scale-normalized/{mode}", expected_join,
                        self._rows(result))
        # Grouping local normalization across stored scales.
        result = self.run_local(
            "SELECT d.k AS k, COUNT(*) AS c FROM (SELECT t.id AS id, t.k AS k FROM src.group_keys AS t) AS d GROUP BY d.k ORDER BY d.k ASC;")
        self.record("grouping", "sqlite/local-normalized", [["0.0000", 2], ["40.0000", 3]],
                    self._rows(result))
        result = self.run_local(
            "SELECT t.k AS k, COUNT(*) AS c FROM src.group_keys AS t GROUP BY t.k ORDER BY t.k ASC;")
        self.record("grouping", "sqlite/source", [["0.0000", 2], ["40.0000", 3]],
                    self._rows(result))

    def check_aggregates_and_overflow(self) -> None:
        std_agg = [["12345678901246.4679", "1371742100138.496433",
                    "-99999999999999.9999", "99999999999999.9999"]]
        wide_agg = [["9007199254740993.0000000001", "1801439850948198.600000",
                     "-1234567890123456789012345678.0123456789",
                     "1234567890123456789012345678.0123456789"]]
        for driver in self.live_drivers():
            for mode, sql in [
                ("source", f"SELECT SUM(t.amount) AS s, AVG(t.amount) AS a, MIN(t.amount) AS mn, MAX(t.amount) AS mx FROM {driver}.FinStandard AS t;"),
                ("local", f"SELECT SUM(d.amount) AS s, AVG(d.amount) AS a, MIN(d.amount) AS mn, MAX(d.amount) AS mx FROM (SELECT t.amount AS amount FROM {driver}.FinStandard AS t) AS d;"),
            ]:
                result = self.run_madql(sql, live=True)
                self.record("aggregates", f"{driver}/standard/{mode}", std_agg, self._rows(result))
            result = self.run_madql(
                f"SELECT SUM(d.amount) AS s, AVG(d.amount) AS a, MIN(d.amount) AS mn, MAX(d.amount) AS mx FROM (SELECT t.amount AS amount FROM {driver}.FinWide AS t) AS d;",
                live=True)
            self.record("aggregates", f"{driver}/wide/local", wide_agg, self._rows(result))
        for mode, sql in [
            ("source", "SELECT SUM(t.amount) AS s, AVG(t.amount) AS a, MIN(t.amount) AS mn, MAX(t.amount) AS mx FROM src.standard AS t;"),
            ("local", "SELECT SUM(d.amount) AS s, AVG(d.amount) AS a, MIN(d.amount) AS mn, MAX(d.amount) AS mx FROM (SELECT t.amount AS amount FROM src.standard AS t) AS d;"),
        ]:
            result = self.run_local(sql)
            self.record("aggregates", f"sqlite/standard/{mode}", std_agg, self._rows(result))
        result = self.run_local(
            "SELECT SUM(d.amount) AS s, AVG(d.amount) AS a, MIN(d.amount) AS mn, MAX(d.amount) AS mx FROM (SELECT t.amount AS amount FROM src.wide AS t) AS d;")
        self.record("aggregates", "sqlite/wide/local", wide_agg, self._rows(result))
        # Division scale and half-away tie rounding.
        result = self.run_local(
            "SELECT t.id AS id, t.amount / 3 AS x FROM src.ties AS t WHERE t.id IN (1, 2) ORDER BY t.id ASC;")
        self.record("arithmetic", "sqlite/divide-by-3-scale", [[1, "0.781667"], [2, "-0.781667"]],
                    self._rows(result))
        # 38-digit overflow in arithmetic and SUM.
        for label, sql in [
            ("multiply", "SELECT t.id AS id, t.amount * 10 AS x FROM src.integer_exact AS t WHERE t.id = 1 ORDER BY t.id ASC;"),
            ("add", "SELECT t.id AS id, t.amount + t.amount AS x FROM src.integer_exact AS t WHERE t.id = 1 ORDER BY t.id ASC;"),
        ]:
            result = self.run_local(sql)
            self.record_error("overflow", f"sqlite/{label}", result,
                              "E_UNREPRESENTABLE", "numeric_loss")
        result = self.run_local(
            "SELECT SUM(t.amount) AS s FROM src.overflow_sum AS t;")
        self.record_error("overflow", "sqlite/sum", result,
                          "E_UNREPRESENTABLE", "numeric_loss")

    def check_malformed_and_legacy(self) -> None:
        # Mixed table with malformed and empty exact decimal text.
        for label, row_filter in [("malformed", "t.id = 2"), ("empty", "t.id = 3")]:
            result = self.run_local(
                f"SELECT t.id AS id, t.amount AS amount FROM src.malformed_exact AS t WHERE {row_filter};")
            self.record_error("malformed", f"exact/{label}/source", result,
                              "E_UNREPRESENTABLE", "numeric_loss")
            self.record("malformed", f"exact/{label}/no-value-in-diagnostic",
                        False, "not-a-number" in (result.error_message or ""))
        # A source-local predicate must not hide malformed rows; both paths
        # reject the malformed source value.
        result = self.run_local(
            "SELECT t.id AS id, t.amount AS amount FROM src.malformed_exact AS t WHERE t.amount = 40 ORDER BY t.id ASC;")
        self.record_error("malformed", "exact/source-filter-excludes-bad", result,
                          "E_UNREPRESENTABLE", "numeric_loss")
        result = self.run_local(
            "SELECT d.id AS id, d.amount AS amount FROM (SELECT t.id AS id, t.amount AS amount FROM src.malformed_exact AS t) AS d WHERE d.amount = 40 ORDER BY d.id ASC;")
        self.record_error("malformed", "exact/local-filter-rejects-bad", result,
                          "E_UNREPRESENTABLE", "numeric_loss")
        # Legacy NUMERIC value parity: source-local and local must be identical
        # through the SQLite numeric lowering path.
        legacy_expected = [[1, "40.0000"], [2, "-40.1000"],
                           [3, "9007199254740993.0000"],
                           [4, "12345678901234570000000000000000000000.0000"],
                           [5, None]]
        result = self.run_local(
            "SELECT t.id AS id, t.amount AS amount FROM src.legacy_clean AS t ORDER BY t.id ASC;")
        self.record("legacy", "numeric/clean-source", legacy_expected, self._rows(result))
        result = self.run_local(
            "SELECT d.id AS id, d.amount AS amount FROM (SELECT t.id AS id, t.amount AS amount FROM src.legacy_clean AS t) AS d ORDER BY d.id ASC;")
        self.record("legacy", "numeric/clean-local", legacy_expected, self._rows(result))
        # Legacy predicate parity: source-local currently compares the stored REAL
        # while the local materialized path compares the rounded double.
        for label, value, expected in [
            ("high", "12345678901234.5678", []),
            ("integer", "40", [[2]]),
            ("negative", "-40.10", [[3]]),
        ]:
            result = self.run_local(
                f"SELECT t.id AS id FROM src.legacy_filter AS t WHERE t.amount = {value} ORDER BY t.id ASC;")
            self.record("legacy", f"filter-{label}/source", expected, self._rows(result))
            result = self.run_local(
                f"SELECT d.id AS id FROM (SELECT t.id AS id, t.amount AS amount FROM src.legacy_filter AS t) AS d WHERE d.amount = {value} ORDER BY d.id ASC;")
            self.record("legacy", f"filter-{label}/local", expected, self._rows(result))
        # Legacy NUMERIC malformed predicate: both source-local and local must
        # reject the malformed rows identically.
        result = self.run_local(
            "SELECT t.id AS id, t.amount AS amount FROM src.malformed_numeric AS t WHERE t.amount = 40 ORDER BY t.id ASC;")
        self.record_error("legacy", "numeric/source-filter", result,
                          "E_UNREPRESENTABLE", "numeric_loss")
        result = self.run_local(
            "SELECT d.id AS id, d.amount AS amount FROM (SELECT t.id AS id, t.amount AS amount FROM src.malformed_numeric AS t) AS d WHERE d.amount = 40 ORDER BY d.id ASC;")
        self.record_error("legacy", "numeric/local-filter", result,
                          "E_UNREPRESENTABLE", "numeric_loss")

    def check_non_finite_float_and_numeric(self) -> None:
        # PostgreSQL float8 special values are rejected explicitly with no 0 substitution.
        if "pg" in self.drivers:
            result = self.run_madql(
                "SELECT t.id AS id, t.amount AS amount FROM pg.FinFloat AS t ORDER BY t.id ASC;",
                live=True)
            self.record_error("non-finite", "pg/float-whole-table", result,
                              "E_SOURCE", None, require_message="not a finite number")
            result = self.run_madql(
                "SELECT t.id AS id, t.amount AS amount FROM pg.FinFloat AS t WHERE t.id = 1 OR t.id = 2 OR t.id = 6 OR t.id = 7;",
                live=True)
            self.record("non-finite", "pg/float-finite-rows",
                        [[1, "0.1"], [2, "-123456789012345.7"], [6, None], [7, "1.5"]],
                        self._sorted_rows(result), characterization=True)
            # PostgreSQL numeric NaN/Infinity and out-of-range numeric.
            result = self.run_madql(
                "SELECT t.id AS id, t.amount AS amount FROM pg.FinNumericSpecial AS t WHERE t.id = 4;",
                live=True)
            self.record("non-finite", "pg/numeric-finite-row", [[4, "0"]], self._rows(result))
            result = self.run_madql(
                "SELECT t.id AS id, t.amount AS amount FROM pg.FinNumericSpecial AS t WHERE t.id = 1;",
                live=True)
            self.record_error("non-finite", "pg/numeric-nan", result,
                              "E_UNREPRESENTABLE", "numeric_loss",
                              require_message="non-finite")
            result = self.run_madql(
                "SELECT t.id AS id, t.amount AS amount FROM pg.FinNumericSpecial AS t WHERE t.id = 5;",
                live=True)
            self.record_error("non-finite", "pg/numeric-too-many-digits", result,
                              "E_SOURCE", None)
            result = self.run_madql(
                "SELECT d.id AS id, d.amount AS amount FROM (SELECT t.id AS id, t.amount AS amount FROM pg.FinMoney AS t) AS d ORDER BY d.id ASC;",
                live=True)
            self.record("legacy", "pg/money-characterization",
                        [[1, "9.223372036854776e+16"], [2, "123456789012345.7"],
                         [3, "-1.23"], [4, "0"], [5, None]],
                        self._rows(result), characterization=True)
        # MySQL float finite values (decimals=31 metadata fixed).
        if "mysql" in self.drivers:
            result = self.run_madql(
                "SELECT t.id AS id, t.amount AS amount FROM mysql.FinFloat AS t;",
                live=True)
            self.record("non-finite", "mysql/float-finite-rows",
                        [[1, "0.1"], [2, "-123456789012345.7"], [3, None], [4, "1.5"]],
                        self._sorted_rows(result), characterization=True)
        # SQL Server MONEY and SMALLMONEY legacy mappings.
        if "mssql" in self.drivers:
            result = self.run_madql(
                "SELECT d.id AS id, d.amount AS amount FROM (SELECT t.id AS id, t.amount AS amount FROM mssql.FinMoney AS t) AS d ORDER BY d.id ASC;",
                live=True)
            self.record("legacy", "mssql/money-characterization",
                        [[1, "922337203685477.6"], [2, "123456789012345.7"],
                         [3, "-1.2345"], [4, "0"], [5, None]],
                        self._rows(result), characterization=True)
            result = self.run_madql(
                "SELECT d.id AS id, d.amount AS amount FROM (SELECT t.id AS id, t.amount AS amount FROM mssql.FinSmallMoney AS t) AS d ORDER BY d.id ASC;",
                live=True)
            self.record("legacy", "mssql/smallmoney-characterization",
                        [[1, "214748.3647"], [2, "-214748.3648"], [3, "0"], [4, None]],
                        self._rows(result), characterization=True)

    def check_metadata_and_documents(self) -> None:
        # Snapshot metadata: exact decimal scale/width; MySQL float scale=0.
        expected_fields = {
            "pg": {"FinStandard": (4, 18), "FinWide": (10, 38)},
            "mysql": {"FinStandard": (4, None), "FinWide": (10, None)},
            "mssql": {"dbo.FinStandard": (4, 18), "dbo.FinWide": (10, 38)},
        }
        for source in ("pg", "mysql", "mssql"):
            if source not in self.drivers:
                continue
            _, snapshot = self.capture(source)
            tables = {".".join(t["name"]): t for t in snapshot["catalog"]["tables"]}
            for table_name, (scale, width) in expected_fields[source].items():
                table = tables.get(table_name)
                if table is None:
                    table = tables.get(table_name.split(".")[-1])
                fields = {f["name"]: f for f in table["fields"]}
                field = fields["amount"]
                self.record("metadata", f"{source}/{table_name}/type", "Decimal", field.get("type"))
                self.record("metadata", f"{source}/{table_name}/scale", scale, field.get("scale"))
                if width is not None:
                    self.record("metadata", f"{source}/{table_name}/width", width, field.get("width"))
                else:
                    self.notes.append(f"{source} {table_name} snapshot width={field.get('width')} "
                                      "(provider display width; scale is authoritative)")
            if source == "mysql":
                float_fields = {f["name"]: f for f in tables["FinFloat"]["fields"]}
                self.record("metadata", "mysql/FinFloat/scale", 0,
                            float_fields["amount"].get("scale"))
            if source == "mssql":
                float_fields = {f["name"]: f for f in tables["dbo.FinFloat"]["fields"]}
                self.record("metadata", "mssql/FinFloat/scale", 0,
                            float_fields["amount"].get("scale"))
            if source == "pg":
                float_fields = {f["name"]: f for f in tables["FinFloat"]["fields"]}
                self.record("metadata", "pg/FinFloat/scale", 0,
                            float_fields["amount"].get("scale"))

        # Live documents: save from snapshot, refresh with document credentials,
        # read result and export CSV/JSON.
        standard_values = [["12345678901234.5678", 1], ["0.0001", 2], ["-40.1000", 3],
                           ["0.0000", 4], [None, 5], ["99999999999999.9999", 6],
                           ["-99999999999999.9999", 7], ["40.0000", 8], ["2.0000", 9], ["10.0000", 10]]
        for source, table_ref in [("pg", "FinStandard"), ("mysql", "FinStandard"),
                                  ("mssql", '"dbo.FinStandard"')]:
            if source not in self.drivers:
                continue
            name = f"doc-{source}-standard"
            program = (f"MADQL 1;\nSOURCE {source};\nQUERY q ON {source} AS\n"
                       f"  SELECT t.id, t.amount FROM {table_ref} AS t ORDER BY t.id ASC;\nROOT q;\n")
            doc = self.save_document(name, program, snapshot=self.snapshots[source],
                                     source_bindings=self.bindings_path)
            refreshed = self.refresh(doc, live=True, name=name)
            attempt = refreshed.parsed.get("attempt") if isinstance(refreshed.parsed, dict) else {}
            self.record("documents", f"{source}/refresh-preview",
                        {"ok": True, "rowCount": len(standard_values), "published": False},
                        {"ok": refreshed.ok,
                         "rowCount": (attempt or {}).get("rowCount"),
                         "published": refreshed.parsed.get("published")
                         if isinstance(refreshed.parsed, dict) else None},
                        detail=json.dumps(refreshed.error))
            if refreshed.ok:
                csv_result, csv_path = self.export_live_preview(doc, "csv", name=name)
                self.record("documents", f"{source}/export-csv-preview", True,
                            csv_result.ok and csv_path.exists() and
                            "12345678901234.5678" in csv_path.read_text(encoding="utf-8"))
                json_result, json_path = self.export_live_preview(doc, "json", name=name)
                self.record("documents", f"{source}/export-json-preview", True,
                            json_result.ok and json_path.exists() and
                            "12345678901234.5678" in json_path.read_text(encoding="utf-8"))
        # PostgreSQL wide document preserves 38 digits through result and JSON export.
        if "pg" in self.drivers:
            program = ("MADQL 1;\nSOURCE pg;\nQUERY q ON pg AS\n"
                       "  SELECT t.id, t.amount FROM FinWide AS t ORDER BY t.id ASC;\nROOT q;\n")
            doc = self.save_document("doc-pg-wide", program, snapshot=self.snapshots["pg"],
                                     source_bindings=self.bindings_path)
            refreshed = self.refresh(doc, live=True, name="doc-pg-wide")
            attempt = refreshed.parsed.get("attempt") if isinstance(refreshed.parsed, dict) else {}
            self.record("documents", "pg/wide-refresh-preview",
                        {"ok": True, "rowCount": 6, "published": False},
                        {"ok": refreshed.ok,
                         "rowCount": (attempt or {}).get("rowCount"),
                         "published": refreshed.parsed.get("published")
                         if isinstance(refreshed.parsed, dict) else None},
                        detail=json.dumps(refreshed.error))
            if refreshed.ok:
                json_result, json_path = self.export_live_preview(doc, "json", name="doc-pg-wide")
                raw = json_path.read_text(encoding="utf-8") if json_path.exists() else ""
                self.record("documents", "pg/wide-json-exact-token", True,
                            json_result.ok and "1234567890123456789012345678.0123456789" in raw)
        self.notes.append("JSON export writes exact Decimal as a bare JSON number token; "
                          "RFC 8259 consumers that parse numbers as binary64 will round it.")

    def check_sqlite_report_predicates(self) -> None:
        snapshot = self.work / "local.snapshot.json"
        result = self.cli_json(["sources", "capture", "--bindings", str(self.local_bindings),
                                "--source", "src", "--out", str(snapshot), "--json"])
        self.record("predicates", "sqlite/snapshot", True, result.ok)
        if not result.ok:
            return
        cases = [
            ("eq40", "WHERE e.amount = 40", "mad_decimal_compare", [["40.0000", 2]]),
            ("gt40", "WHERE e.amount > 40", "mad_decimal_compare", [["99999999999999.9999", 7], ["12345678901234.5678", 1]]),
            ("legacy40", None, None, None),
        ]
        for name, where, expected_sql, expected_rows in cases:
            table = "exact_dec" if name != "legacy40" else "legacy_num"
            predicate = "WHERE e.amount = 40" if name == "legacy40" else where
            program = (f"MADQL 1;\nSOURCE src;\nQUERY q ON src AS\n"
                       f"  SELECT e.id, e.amount FROM {table} AS e {predicate} ORDER BY e.id ASC;\nROOT q;\n")
            doc = self.save_document(f"pred-{name}", program, snapshot=snapshot)
            refreshed = self.refresh(doc)
            self.record("predicates", f"{name}/refresh", True, refreshed.ok,
                        detail=json.dumps(refreshed.error))
            if not refreshed.ok:
                continue
            query = self.cli_json(["query", str(doc), "--json"])
            sql = query.parsed.get("sql", "")
            if expected_sql:
                self.record("predicates", f"{name}/sql", True, expected_sql in sql,
                            detail=sql)
            else:
                self.record("predicates", f"{name}/sql", False, "mad_decimal_compare" in sql,
                            characterization=True, detail=sql)
            result_json = self.cli_json(["result", str(doc), "--json"])
            rows = sorted(result_json.rows or [], key=lambda r: r[1])
            if expected_rows is not None:
                # row 7 is the max; sorted by id should be id 1 then 7, expected_rows sorted
                expected_sorted = sorted(expected_rows, key=lambda r: r[1])
                self.record("predicates", f"{name}/result", expected_sorted, rows)
            else:
                self.record("predicates", f"{name}/result", [["40.0000", 1]], rows,
                            characterization=True)

    def check_local_document_lifecycle(self) -> None:
        snapshot = self.work / "local.snapshot.json"
        if not snapshot.exists():
            self.cli_json(["sources", "capture", "--bindings", str(self.local_bindings),
                           "--source", "src", "--out", str(snapshot), "--json"])
        docs = {
            "exact": ("SELECT t.id, t.amount FROM exact_dec AS t ORDER BY t.id ASC;",
                      [["12345678901234.5678", 1], ["40.0000", 2], ["-40.1000", 3],
                       ["0.0000", 4], [None, 5], ["-99999999999999.9999", 6],
                       ["99999999999999.9999", 7], ["0.0001", 8]]),
            "wide": ("SELECT t.id, t.amount FROM wide AS t ORDER BY t.id ASC;",
                     [["1234567890123456789012345678.0123456789", 1],
                      ["-1234567890123456789012345678.0123456789", 2],
                      ["0.0000000001", 3], ["9007199254740993.0000000000", 4],
                      ["0.0000000000", 5], [None, 6]]),
            "ties": ("SELECT t.id, t.amount FROM ties AS t ORDER BY t.id ASC;",
                     [["2.345000", 1], ["-2.345000", 2], ["1.235000", 3],
                      ["-1.235000", 4], ["0.004999", 5], ["2.344999", 6],
                      ["0.005000", 7], ["-0.005000", 8]]),
        }
        for name, (select_sql, expected_rows) in docs.items():
            program = (f"MADQL 1;\nSOURCE src;\nQUERY q ON src AS\n  {select_sql}\nROOT q;\n")
            doc = self.save_document(f"life-{name}", program, snapshot=snapshot)
            refreshed = self.refresh(doc)
            self.record("lifecycle", f"{name}/refresh", True, refreshed.ok,
                        detail=json.dumps(refreshed.error))
            if not refreshed.ok:
                continue
            result = self.cli_json(["result", str(doc), "--json"])
            self.record("lifecycle", f"{name}/result", expected_rows,
                        sorted(result.rows or [], key=lambda r: r[1]))
            for fmt in ("csv", "json", "text", "html"):
                export_result, out_path = self.export(doc, fmt, filename=f"life-{name}.{fmt}")
                content = out_path.read_text(encoding="utf-8", errors="replace") if out_path.exists() else ""
                token = {"exact": "12345678901234.5678",
                         "wide": "9007199254740993.0000000000",
                         "ties": "2.345000"}[name]
                ok = export_result.ok and out_path.exists() and out_path.stat().st_size > 0
                if fmt in ("csv", "json", "text", "html"):
                    ok = ok and token in content
                self.record("lifecycle", f"{name}/export-{fmt}", True, ok,
                            detail="missing token" if not ok else None)
            pdf_result, pdf_path = self.export(doc, "pdf", filename=f"life-{name}.pdf")
            pdf_ok = pdf_result.ok and pdf_path.exists() and pdf_path.read_bytes()[:4] == b"%PDF"
            if pdf_ok and shutil.which("pdftotext"):
                proc = subprocess.run(["pdftotext", str(pdf_path), "-"], capture_output=True, text=True)
                pdf_ok = proc.returncode == 0 and token in proc.stdout
            self.record("lifecycle", f"{name}/export-pdf", True, pdf_ok)
        # Legacy document (now including malformed, empty and large numeric values).
        program = "MADQL 1;\nSOURCE src;\nQUERY q ON src AS\n  SELECT t.id, t.amount FROM legacy_num AS t ORDER BY t.id ASC;\nROOT q;\n"
        doc = self.save_document("life-legacy", program, snapshot=snapshot)
        refreshed = self.refresh(doc)
        self.record("lifecycle", "legacy/refresh", True, refreshed.ok,
                    detail=json.dumps(refreshed.error))
        if refreshed.ok:
            result = self.cli_json(["result", str(doc), "--json"])
            observed_doc = []
            for row in (result.rows or []):
                amount = row[0]
                if amount is not None:
                    try:
                        amount = float(amount)
                    except (TypeError, ValueError):
                        pass
                observed_doc.append([amount, row[1]])
            self.record("legacy", "sqlite/numeric-document-result",
                        [[40.0, 1], [-40.1, 2], [9007199254740992.0, 3],
                         [1.234567890123457e37, 4], [0.0, 5], [0.0, 6], [None, 7]],
                        observed_doc, characterization=True)
            export_result, csv_path = self.export(doc, "csv", filename="life-legacy.csv")
            content = csv_path.read_text(encoding="utf-8") if csv_path.exists() else ""
            self.record("legacy", "sqlite/numeric-document-csv", True,
                        export_result.ok and "9007199254740992.0000" in content and "0.0000" in content,
                        detail=content[:300], characterization=True)
        # Typeless document mapping.
        program = "MADQL 1;\nSOURCE src;\nQUERY q ON src AS\n  SELECT t.id, t.amount FROM typeless AS t ORDER BY t.id ASC;\nROOT q;\n"
        doc = self.save_document("life-typeless", program, snapshot=snapshot)
        refreshed = self.refresh(doc)
        self.record("lifecycle", "typeless/refresh", True, refreshed.ok,
                    detail=json.dumps(refreshed.error))
        if refreshed.ok:
            export_result, csv_path = self.export(doc, "csv", filename="life-typeless.csv")
            content = csv_path.read_text(encoding="utf-8") if csv_path.exists() else ""
            lines = [line for line in content.splitlines()[1:] if line.strip()]
            self.record("legacy", "sqlite/typeless-csv-characterization",
                        ["40,1", "-40,2", "0,3", ",4", "40,5"],
                        lines, characterization=True, detail=content[:300])

    def check_composed_queries(self) -> None:
        if not ("pg" in self.drivers and "mysql" in self.drivers):
            return
        result = self.run_madql(
            "SELECT a.id AS aid, b.id AS bid FROM pg.FinKeys AS a INNER JOIN mysql.FinJoin AS b ON a.k = b.k ORDER BY a.id ASC, b.id ASC;",
            live=True)
        self.record("composition", "pg+mysql/join", [[1, 1], [1, 2], [2, 3]],
                    self._rows(result))
        result = self.run_madql(
            "SELECT a.id AS aid, b.id AS bid FROM pg.FinKeys AS a INNER JOIN mysql.FinJoin AS b ON a.k = b.k WHERE a.k = 40 ORDER BY a.id ASC, b.id ASC;",
            live=True)
        self.record("composition", "pg+mysql/filter", [[1, 1], [1, 2]], self._rows(result))

    def check_characterizations(self) -> None:
        # Document note: SQLite declared NUMERIC/DECIMAL values materialize through
        # double binding; exact values and malformed input are characterized above.
        result = self.run_local(
            "SELECT t.id AS id, t.amount AS amount FROM src.legacy_num AS t WHERE t.id IN (1,2,3,4,7) ORDER BY t.id ASC;")
        self.notes.append("legacy NUMERIC SQLite source rows: " +
                          json.dumps(self._rows(result), default=str)[:400])
        # Exact-decimal report predicate generated SQL is asserted in the predicate
        # checks; record the predicate helper contract here for the evidence JSON.
        self.notes.append("SQLite exact-decimal report predicates use mad_decimal_compare(); "
                          "legacy NUMERIC predicates remain native SQLite comparisons.")

    def cleanup(self) -> None:
        errors = []
        if self.created["mysql"]:
            try:
                self.clients.mysql(f"DROP DATABASE IF EXISTS `{self.mysql_db}`;")
                self.clients.mysql(f"DROP USER IF EXISTS '{self.mysql_user}'@'%';")
            except Exception as error:  # noqa: BLE001
                errors.append("mysql: " + sanitize(str(error))[:200])
        if self.created["postgres"]:
            try:
                self.clients.psql(f'DROP DATABASE IF EXISTS "{self.pg_db}";')
                self.clients.psql(f'DROP ROLE IF EXISTS "{self.pg_user}";')
            except Exception as error:  # noqa: BLE001
                errors.append("postgres: " + sanitize(str(error))[:200])
        if self.created["sqlserver"]:
            try:
                self.clients.sqlcmd(
                    f"IF DB_ID(N'{self.mssql_db}') IS NOT NULL BEGIN "
                    f"ALTER DATABASE [{self.mssql_db}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; "
                    f"DROP DATABASE [{self.mssql_db}]; END; "
                    f"IF SUSER_ID(N'{self.mssql_user}') IS NOT NULL DROP LOGIN [{self.mssql_user}];")
            except Exception as error:  # noqa: BLE001
                errors.append("sqlserver: " + sanitize(str(error))[:200])
        for error in errors:
            print("CLEANUP FAILED:", error)

    def write(self) -> None:
        counts = {}
        for check in self.checks:
            counts[check["status"]] = counts.get(check["status"], 0) + 1
        payload = {
            "generatedAt": _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "token": self.token,
            "cli": str(self.cli),
            "summary": counts,
            "checks": self.checks,
            "notes": self.notes,
        }
        text = sanitize(json.dumps(payload, indent="\t")) + "\n"
        if self.out_path:
            self.out_path.parent.mkdir(parents=True, exist_ok=True)
            self.out_path.write_text(text, encoding="utf-8")
        print("SUMMARY", json.dumps(counts, sort_keys=True))
        for check in self.checks:
            if check["status"] in ("fail", "known-defect", "changed-characterization"):
                print(f"{check['status']}: {check['group']}/{check['name']} "
                      f"expected={json.dumps(check['expected'])[:160]} "
                      f"observed={json.dumps(check['observed'])[:160]}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", default=str(DEFAULT_CLI))
    parser.add_argument("--state", default=None, help="payroll .state directory")
    parser.add_argument("--out", default=None, help="write machine-readable results JSON")
    parser.add_argument("--drivers", default="pg,mysql,mssql,sqlite",
                        help="comma-separated subset: pg,mysql,mssql,sqlite")
    parser.add_argument("--keep-work", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    chosen = [d.strip() for d in args.drivers.split(",") if d.strip()]
    unknown = [d for d in chosen if d not in {"pg", "mysql", "mssql", "sqlite"}]
    if unknown:
        parser.error(f"unknown drivers: {', '.join(unknown)}")
    stock = load_stock(Path(args.state) if args.state else None)
    work = Path(tempfile.mkdtemp(prefix="mad-financial-parity-"))
    os.chmod(work, 0o700)
    harness = Harness(Path(args.cli), stock, work,
                      Path(args.out) if args.out else None, drivers=chosen)
    try:
        harness.setup()
        harness.run_checks()
    finally:
        harness.cleanup()
        if not args.keep_work:
            shutil.rmtree(work, ignore_errors=True)
    harness.write()
    return 1 if any(c["status"] in ("fail", "changed-characterization") for c in harness.checks) else 0


if __name__ == "__main__":
    sys.exit(main())
