# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Live provisioning, seeding and verification for the payroll lab.

Creates only clearly named, ownership-marked lab objects: an optional second
PostgreSQL container from the same pinned image (loopback only, own volume), and
isolated databases, least-privilege read-only roles and tables inside the three
stock test servers.  Never touches stock datasets, stock logins or unrelated
containers.  Run through TestDatabase/payroll/payroll-lab.sh.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import payroll_recipe as recipe  # noqa: E402
import payroll_generate as generate  # noqa: E402
import payroll_oracle as oracle  # noqa: E402

LAB_OWNER = "mad-payroll-lab"
LAB_TOKEN = "mad-payroll-lab-owner-v1"
NULL_SENTINEL = "<<NULL>>"
DELIMITER = "|"

STOCK_MYSQL_CONTAINER = "mad-mysql"
STOCK_MYSQL_PORT = 13306
STOCK_MYSQL_ROOT = ("root", "root")
STOCK_SQLSERVER_CONTAINER = "mad-mssql"
STOCK_SQLSERVER_PORT = 1433
STOCK_SQLSERVER_SA = ("sa", "Root1@Root2")
STOCK_PG_CONTAINER = "mad-postgres"
STOCK_PG_PORT = 5432
STOCK_PG_ADMIN = ("mad", "mad_test_pw")
STOCK_MYSQL_DB = "employees"
STOCK_TDS_DB = "AdventureWorksLT2022"
STOCK_PG_DB = "chinook"

LAB_PG_CONTAINER = "mad-payroll-pg-b"
LAB_PG_VOLUME = "mad-payroll-pg-b-data"
LAB_PG_PORT_DEFAULT = 15432
LAB_PG_ADMIN = "mad_lab_admin"

IDENTIFIER_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


class LabError(RuntimeError):
    pass


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent.parent.parent


def default_state() -> Path:
    return Path(__file__).resolve().parent.parent / ".state"


def read_db_conf(relative: str) -> dict:
    path = repo_root() / relative
    values = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _eq, value = line.partition("=")
        key = key.strip()
        value = value.strip()
        if value.startswith('"') and value.endswith('"'):
            value = value[1:-1]
        values[key] = value
    return values


SECRETS: set[str] = set()


def sanitize(text: str) -> str:
    result = text
    for secret in list(SECRETS):
        if secret and len(secret) >= 3:
            result = result.replace(secret, "***")
    return result


def new_password() -> str:
    # Four character classes so it satisfies SQL Server's default password
    # policy; only safe SQL-shell characters.
    password = "Mp1!" + secrets.token_hex(12)
    SECRETS.add(password)
    return password


class Docker:
    def __init__(self):
        self.binary = os.environ.get("MAD_PAYROLL_DOCKER", "docker")

    def run(self, args: list[str], input_bytes: bytes | None = None,
            env_extra: dict | None = None, check: bool = True):
        env = os.environ.copy()
        if os.name == "nt":
            env["MSYS_NO_PATHCONV"] = "1"
        if env_extra:
            env.update(env_extra)
        proc = subprocess.run([self.binary] + args, input=input_bytes,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        if check and proc.returncode != 0:
            raise LabError(f"docker {' '.join(args[:4])} failed ({proc.returncode}): "
                           + sanitize(proc.stderr.decode("utf-8", "replace")[:1500]))
        return proc

    def stdout(self, args: list[str], env_extra: dict | None = None) -> str:
        return self.run(args, env_extra=env_extra).stdout.decode("utf-8", "replace")

    def inspect(self, kind: str, name: str, fmt: str) -> str | None:
        proc = self.run([kind, "inspect", "--format", fmt, name], check=False)
        if proc.returncode != 0:
            return None
        return proc.stdout.decode("utf-8", "replace").strip()


# ---------------------------------------------------------------- clients ---

class LiveClients:
    def __init__(self, docker: Docker, credentials: dict):
        self.docker = docker
        self.credentials = credentials
        self._aliases: dict[str, str] = {}

    def host_alias(self, container: str) -> str:
        """A name inside the container that reaches the host's published ports.

        Connections through 127.0.0.1 inside a PostgreSQL container match its
        trust rule and would not exercise password authentication; the
        published loopback port does."""
        if container in self._aliases:
            return self._aliases[container]
        probe = ("getent hosts host.docker.internal >/dev/null 2>&1 && echo host.docker.internal || "
                 "(ip route 2>/dev/null | awk '/default/ {print $3; exit}')")
        proc = self.docker.run(["exec", container, "sh", "-c", probe], check=False)
        alias = proc.stdout.decode("utf-8", "replace").strip().splitlines()
        chosen = alias[0].strip() if alias else ""
        if not chosen or not re.match(r"^[A-Za-z0-9._-]+$", chosen):
            chosen = "host.docker.internal"
        self._aliases[container] = chosen
        return chosen

    # MySQL -------------------------------------------------------------
    def mysql(self, sql: str, database: str | None = None, user: str | None = None,
              password: str | None = None, host: str | None = None,
              port: int | None = None,
              container: str = STOCK_MYSQL_CONTAINER, check: bool = True,
              stream_rows: bool = False):
        if user is None:
            user = STOCK_MYSQL_ROOT[0]
            password = self.credentials["stock"]["mysqlRootPassword"]
        args = ["exec", "-i", "-e", "MYSQL_PWD", container, "mysql",
                f"--user={user}", "--default-character-set=utf8mb4"]
        if host:
            args += [f"--host={host}", "--protocol=TCP"]
        if port:
            args += [f"--port={port}"]
        if stream_rows:
            args += ["--batch", "--raw", "--skip-column-names"]
        else:
            args += ["--batch", "--skip-column-names"]
        if database:
            args.append(database)
        proc = self.docker.run(args, input_bytes=sql.encode("utf-8") + b"\n",
                               env_extra={"MYSQL_PWD": password or ""}, check=check)
        return proc

    # PostgreSQL --------------------------------------------------------
    def psql(self, sql: str, database: str, user: str | None = None,
             password: str | None = None, host: str | None = None,
             container: str = STOCK_PG_CONTAINER, check: bool = True,
             input_bytes: bytes | None = None, quiet_rows: bool = True):
        if user is None:
            user, password = self.credentials["stock"]["postgresAdmin"]
        args = ["exec", "-i", "-e", "PGPASSWORD", container, "psql",
                "-X", "-v", "ON_ERROR_STOP=1", f"--username={user}",
                f"--dbname={database}"]
        if host:
            args += [f"--host={host}"]
        if quiet_rows:
            args += ["--tuples-only", "--no-align", "--quiet"]
        else:
            args += ["--quiet"]
        payload = input_bytes if input_bytes is not None else sql.encode("utf-8") + b"\n"
        proc = self.docker.run(args, input_bytes=payload,
                               env_extra={"PGPASSWORD": password or ""}, check=check)
        return proc

    def psql_b(self, sql: str, database: str = "postgres", user: str | None = None,
               password: str | None = None, host: str | None = None,
               check: bool = True, input_bytes: bytes | None = None,
               quiet_rows: bool = True):
        pb = self.credentials["postgresB"]
        if user is None:
            user, password = pb["adminUser"], pb["adminPassword"]
        return self.psql(sql, database, user=user, password=password, host=host,
                         container=LAB_PG_CONTAINER, check=check,
                         input_bytes=input_bytes, quiet_rows=quiet_rows)

    # SQL Server --------------------------------------------------------
    def sqlcmd(self, sql: str, database: str = "master", user: str | None = None,
               password: str | None = None, check: bool = True,
               container: str = STOCK_SQLSERVER_CONTAINER):
        if user is None:
            user, password = self.credentials["stock"]["sqlserverSA"]
        if not IDENTIFIER_RE.match(database):
            raise LabError(f"unsafe database identifier {database!r}")
        script = ("SET NOCOUNT ON;\n" + sql + "\n").encode("utf-8")
        # sqlcmd reads stdin when no -i file is given; keeping the script on stdin
        # avoids password-bearing SQL in a container temporary file.
        inner = (
            "/opt/mssql-tools18/bin/sqlcmd -S localhost -C -b -h -1 -W "
            f"-d {database}"
        )
        args = ["exec", "-i", "-e", "SQLCMDUSER", "-e", "SQLCMDPASSWORD",
                container, "sh", "-c", inner]
        proc = self.docker.run(args, input_bytes=script,
                               env_extra={"SQLCMDUSER": user or "",
                                          "SQLCMDPASSWORD": password or ""},
                               check=check)
        return proc


# ---------------------------------------------------------- credentials ---

def default_role_layout() -> dict:
    return {
        "mysqlPeople": "mad_people_ro",
        "mysqlPeriod": "mad_period_ro",
        "mysqlPeopleB": "mad_people_b_ro",
        "mysqlPeopleEmpty": "mad_people_empty_ro",
        "sqlserverPayroll": "mad_payroll_ro",
        "sqlserverPayrollB": "mad_payroll_b_ro",
        "sqlserverPayrollNeg": "mad_payroll_neg_ro",
        "pgAssign": "mad_assign_ro",
        "pgAssignMissing": "mad_assign_missing_ro",
        "pgAssignDuplicate": "mad_assign_duplicate_ro",
        "pgAssignInvalid": "mad_assign_invalid_ro",
        "pgCollisionA": "mad_collision_ro",
        "pgAltAssign": "mad_alt_assign_ro",
        "pgAltCenter": "mad_alt_center_ro",
        "pgAltSharedAssign": "mad_alt_shared_assign_ro",
        "pgAltSharedCenter": "mad_alt_shared_center_ro",
        "pgCenter": "mad_center_ro",
        "pgCenterEmpty": "mad_center_empty_ro",
        "pgBudget": "mad_budget_ro",
        "pgCollisionB": "mad_collision_ro",
    }


MYSQL_DATABASES = {
    "people": "mad_payroll_people",
    "people_b": "mad_payroll_people_b",
    "people_empty": "mad_payroll_people_empty",
}
MYSQL_TABLES = {
    "people": ["EmployeeDirectory", "FiscalPeriods"],
    "people_b": ["EmployeeDirectory", "FiscalPeriods"],
    "people_empty": ["EmployeeDirectory", "FiscalPeriods"],
}

SQLSERVER_DATABASES = {
    "payroll": "MADPayroll",
    "payroll_b": "MADPayrollB",
    "payroll_neg": "MADPayrollNegative",
}

PG_A_DATABASES = {
    "assignments": ("mad_payroll_assignments", ["EmployeeAssignment"]),
    "assignments_missing": ("mad_payroll_assignments_missing", ["EmployeeAssignment"]),
    "assignments_duplicate": ("mad_payroll_assignments_duplicate", ["EmployeeAssignment"]),
    "assignments_invalid": ("mad_payroll_assignments_invalid", ["EmployeeAssignment"]),
    "collision": ("madpayroll_collision", ["EmployeeAssignment", "CostCenter"]),
    "alt_assignments": ("mad_payroll_alt_assignments", ["EmployeeAssignment"]),
    "alt_centers": ("mad_payroll_alt_centers", ["CostCenter"]),
    "alt_shared": ("mad_payroll_alt_shared", ["EmployeeAssignment", "CostCenter"]),
}
PG_B_DATABASES = {
    "centers": ("mad_payroll_centers", ["CostCenter", "RegionalBudgets"]),
    "centers_empty": ("mad_payroll_centers_empty", ["CostCenter"]),
    "collision": ("madpayroll_collision", ["EmployeeAssignment", "CostCenter"]),
}

MYSQL_EMPLOYEE_DDL = """
CREATE TABLE IF NOT EXISTS EmployeeDirectory (
    EmployeeId INT NOT NULL PRIMARY KEY,
    FirstName VARCHAR(64) NOT NULL,
    LastName VARCHAR(64) NOT NULL,
    FullName VARCHAR(128) NOT NULL,
    Gender VARCHAR(1) NOT NULL,
    HireDate VARCHAR(10) NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
CREATE TABLE IF NOT EXISTS FiscalPeriods (
    PeriodCode VARCHAR(7) NOT NULL PRIMARY KEY,
    PeriodName VARCHAR(40) NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;
"""
SQLSERVER_POSTINGS_DDL = """
CREATE TABLE dbo.PayrollPostings (
    PostingId INT NOT NULL PRIMARY KEY,
    EmployeeId INT NOT NULL,
    PayPeriod VARCHAR(7) NOT NULL,
    GrossCents BIGINT NOT NULL,
    GrossAmount DECIMAL(14,2) NOT NULL
);
"""
PG_ASSIGNMENT_DDL = """
CREATE TABLE IF NOT EXISTS public."EmployeeAssignment" (
    "EmployeeId" INTEGER NOT NULL,
    "CostCenterId" INTEGER NOT NULL,
    PRIMARY KEY ("EmployeeId", "CostCenterId")
);
"""
PG_CENTER_DDL = """
CREATE TABLE IF NOT EXISTS public."CostCenter" (
    "CostCenterId" INTEGER NOT NULL PRIMARY KEY,
    "CenterName" VARCHAR(64) NOT NULL,
    "RegionId" INTEGER NOT NULL,
    "RegionName" VARCHAR(64) NOT NULL
);
"""
PG_BUDGET_DDL = """
CREATE TABLE IF NOT EXISTS public."RegionalBudgets" (
    "BudgetId" INTEGER NOT NULL PRIMARY KEY,
    "RegionId" INTEGER NOT NULL,
    "PeriodCode" VARCHAR(7) NOT NULL,
    "BudgetCents" BIGINT NOT NULL,
    "BudgetAmount" DECIMAL(14,2) NOT NULL
);
CREATE INDEX IF NOT EXISTS "RegionalBudgetsRegionPeriod" ON public."RegionalBudgets" ("RegionId", "PeriodCode");
"""


def credentials_path(state_dir: Path) -> Path:
    return state_dir / "credentials.json"


def write_json_private(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temporary = path.with_suffix(path.suffix + ".tmp")
    payload = (json.dumps(data, indent="\t", sort_keys=True) + "\n").encode("utf-8")
    fd = os.open(str(temporary), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, payload)
        os.fchmod(fd, 0o600)
    finally:
        os.close(fd)
    try:
        os.replace(temporary, path)
    except Exception:
        temporary.unlink(missing_ok=True)
        raise


def load_credentials(state_dir: Path) -> dict:
    path = credentials_path(state_dir)
    if not path.exists():
        raise LabError(f"no credentials state at {path}; run 'payroll-lab.sh up' first")
    data = json.loads(path.read_text(encoding="utf-8"))
    for value in _all_secrets(data):
        SECRETS.add(value)
    return data


def _all_secrets(credentials: dict) -> list[str]:
    found = []
    for section in ("roles", "targets"):
        for entry in (credentials.get(section) or {}).values():
            if isinstance(entry, dict) and entry.get("password"):
                found.append(entry["password"])
    pb = credentials.get("postgresB") or {}
    if pb.get("adminPassword"):
        found.append(pb["adminPassword"])
    return found


def fresh_credentials(state_dir: Path, port: int | None) -> dict:
    layout = default_role_layout()
    roles = {key: {"user": user, "password": new_password()} for key, user in layout.items()}
    # Two accounts with the same username on the two PostgreSQL servers must not
    # share a secret.
    while roles["pgCollisionB"]["password"] == roles["pgCollisionA"]["password"]:
        roles["pgCollisionB"]["password"] = new_password()
    return {
        "owner": LAB_OWNER,
        "token": LAB_TOKEN,
        "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "stock": {
            "mysqlRootPassword": STOCK_MYSQL_ROOT[1],
            "sqlserverSA": list(STOCK_SQLSERVER_SA),
            "postgresAdmin": list(STOCK_PG_ADMIN),
        },
        "postgresB": {
            "container": LAB_PG_CONTAINER,
            "volume": LAB_PG_VOLUME,
            "host": "127.0.0.1",
            "port": port or LAB_PG_PORT_DEFAULT,
            "adminUser": LAB_PG_ADMIN,
            "adminPassword": new_password(),
        },
        "roles": roles,
        "endpoints": {
            "mysql": {"host": "127.0.0.1", "port": STOCK_MYSQL_PORT},
            "sqlserver": {"host": "127.0.0.1", "port": STOCK_SQLSERVER_PORT},
            "postgresA": {"host": "127.0.0.1", "port": STOCK_PG_PORT},
            "postgresB": {"host": "127.0.0.1", "port": port or LAB_PG_PORT_DEFAULT},
        },
    }


def build_targets(credentials: dict, scale: str | None) -> dict:
    roles = credentials["roles"]
    ep = credentials["endpoints"]
    def entry(role_key, driver, host, port, database, table):
        return {
            "driver": driver, "host": host, "port": port, "database": database,
            "table": table, "username": roles[role_key]["user"],
            "password": roles[role_key]["password"], "role": role_key,
        }
    targets = {
        "payroll": entry("sqlserverPayroll", "sqlserver", "127.0.0.1", ep["sqlserver"]["port"], SQLSERVER_DATABASES["payroll"], "PayrollPostings"),
        "payroll_b": entry("sqlserverPayrollB", "sqlserver", "127.0.0.1", ep["sqlserver"]["port"], SQLSERVER_DATABASES["payroll_b"], "PayrollPostings"),
        "payroll_negative": entry("sqlserverPayrollNeg", "sqlserver", "127.0.0.1", ep["sqlserver"]["port"], SQLSERVER_DATABASES["payroll_neg"], "PayrollPostings"),
        "employees": entry("mysqlPeople", "mysql", "127.0.0.1", ep["mysql"]["port"], MYSQL_DATABASES["people"], "EmployeeDirectory"),
        "employees_b": entry("mysqlPeopleB", "mysql", "127.0.0.1", ep["mysql"]["port"], MYSQL_DATABASES["people_b"], "EmployeeDirectory"),
        "employees_empty": entry("mysqlPeopleEmpty", "mysql", "127.0.0.1", ep["mysql"]["port"], MYSQL_DATABASES["people_empty"], "EmployeeDirectory"),
        "periods": entry("mysqlPeriod", "mysql", "127.0.0.1", ep["mysql"]["port"], MYSQL_DATABASES["people"], "FiscalPeriods"),
        "assignments": entry("pgAssign", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["assignments"][0], "EmployeeAssignment"),
        "assignments_missing": entry("pgAssignMissing", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["assignments_missing"][0], "EmployeeAssignment"),
        "assignments_duplicate": entry("pgAssignDuplicate", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["assignments_duplicate"][0], "EmployeeAssignment"),
        "assignments_invalid": entry("pgAssignInvalid", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["assignments_invalid"][0], "EmployeeAssignment"),
        "collision_a_assignments": entry("pgCollisionA", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["collision"][0], "EmployeeAssignment"),
        "collision_a_centers": entry("pgCollisionA", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["collision"][0], "CostCenter"),
        "collision_b_assignments": entry("pgCollisionB", "postgres", "127.0.0.1", ep["postgresB"]["port"], PG_B_DATABASES["collision"][0], "EmployeeAssignment"),
        "collision_b_centers": entry("pgCollisionB", "postgres", "127.0.0.1", ep["postgresB"]["port"], PG_B_DATABASES["collision"][0], "CostCenter"),
        "centers": entry("pgCenter", "postgres", "127.0.0.1", ep["postgresB"]["port"], PG_B_DATABASES["centers"][0], "CostCenter"),
        "centers_empty": entry("pgCenterEmpty", "postgres", "127.0.0.1", ep["postgresB"]["port"], PG_B_DATABASES["centers_empty"][0], "CostCenter"),
        "budgets": entry("pgBudget", "postgres", "127.0.0.1", ep["postgresB"]["port"], PG_B_DATABASES["centers"][0], "RegionalBudgets"),
        "alt_assignments": entry("pgAltAssign", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["alt_assignments"][0], "EmployeeAssignment"),
        "alt_centers": entry("pgAltCenter", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["alt_centers"][0], "CostCenter"),
        "alt_shared_assignments": entry("pgAltSharedAssign", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["alt_shared"][0], "EmployeeAssignment"),
        "alt_shared_centers": entry("pgAltSharedCenter", "postgres", "127.0.0.1", ep["postgresA"]["port"], PG_A_DATABASES["alt_shared"][0], "CostCenter"),
    }
    return targets


# ------------------------------------------------------------ ports/state ---

def port_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.settimeout(0.3)
        return sock.connect_ex(("127.0.0.1", port)) != 0


def choose_port(preferred: int) -> int:
    for port in range(preferred, preferred + 100):
        if port_free(port):
            return port
    raise LabError("no free loopback port found for the second PostgreSQL server")


def stock_preflight(credentials: dict, docker_bin: str = "docker") -> None:
    """Refuses unowned collisions before anything is created or altered."""
    docker = Docker()
    docker.binary = docker_bin
    clients = LiveClients(docker, credentials)
    existing_dbs = []
    mysql_out = clients.mysql("SHOW DATABASES").stdout.decode()
    mysql_dbs = set(mysql_out.split())
    for name in MYSQL_DATABASES.values():
        if name in mysql_dbs:
            existing_dbs.append(("mysql", name))
    pg_out = clients.psql("SELECT datname FROM pg_database WHERE datistemplate = false",
                          "postgres").stdout.decode()
    pg_dbs = set(pg_out.split())
    for name, _tables in PG_A_DATABASES.values():
        if name in pg_dbs:
            existing_dbs.append(("postgresA", name))
    tds_out = clients.sqlcmd(
        "SELECT name FROM sys.databases WHERE database_id > 4").stdout.decode()
    tds_dbs = set(tds_out.split())
    for name in SQLSERVER_DATABASES.values():
        if name in tds_dbs:
            existing_dbs.append(("sqlserver", name))
    tds_logins = set(clients.sqlcmd(
        "SELECT name FROM sys.server_principals WHERE type = 'S'").stdout.decode().split())
    for role in ("sqlserverPayroll", "sqlserverPayrollB", "sqlserverPayrollNeg"):
        if credentials["roles"][role]["user"] in tds_logins:
            existing_dbs.append(("sqlserver-login", credentials["roles"][role]["user"]))
    pg_roles = set(clients.psql(
        "SELECT rolname FROM pg_roles", "postgres").stdout.decode().split())
    for key in ("pgAssign", "pgAssignMissing", "pgAssignDuplicate", "pgAssignInvalid",
                "pgCollisionA", "pgAltAssign", "pgAltCenter", "pgAltSharedAssign",
                "pgAltSharedCenter"):
        if credentials["roles"][key]["user"] in pg_roles:
            existing_dbs.append(("postgresA-role", credentials["roles"][key]["user"]))
    mysql_users = set(line.split("\t")[0] for line in
                      clients.mysql("SELECT User FROM mysql.user").stdout.decode().splitlines())
    for key in ("mysqlPeople", "mysqlPeriod", "mysqlPeopleB", "mysqlPeopleEmpty"):
        if credentials["roles"][key]["user"] in mysql_users:
            existing_dbs.append(("mysql-user", credentials["roles"][key]["user"]))
    docker = clients.docker
    if docker.inspect("container", LAB_PG_CONTAINER, "{{.Id}}") is not None:
        existing_dbs.append(("container", LAB_PG_CONTAINER))
    if docker.inspect("volume", LAB_PG_VOLUME, "{{.Name}}") is not None:
        existing_dbs.append(("volume", LAB_PG_VOLUME))
    if existing_dbs:
        formatted = ", ".join(f"{kind}:{name}" for kind, name in existing_dbs)
        raise LabError("refusing to provision over unowned or pre-existing lab resources without "
                       "credentials state: " + formatted +
                       ". Run 'payroll-lab.sh cleanup' if these are leftovers from this lab.")


# ------------------------------------------------------------ provisioning ---

def ensure_lab_pg(clients: LiveClients, credentials: dict) -> None:
    docker = clients.docker
    pb = credentials["postgresB"]
    container = pb["container"]
    volume = pb["volume"]
    port = pb["port"]
    label = f"{{{{index .Config.Labels \"mad.lab.owner\"}}}}"
    owner = docker.inspect("container", container, label)
    vowner = docker.inspect("volume", volume, label)
    if volume == "mad-postgres-test-data" or container == STOCK_PG_CONTAINER:
        raise LabError("refusing to manage a stock container or volume")
    if vowner is not None and vowner != LAB_OWNER:
        raise LabError(f"volume {volume} exists and is not owned by {LAB_OWNER}")
    if owner is not None and owner != LAB_OWNER:
        raise LabError(f"container {container} exists and is not owned by {LAB_OWNER}")
    if vowner is None:
        docker.run(["volume", "create", "--label", f"mad.lab.owner={LAB_OWNER}", volume])
    image_tag = read_db_conf("MADPostgres/TestDatabase/db.conf")
    image = f"{image_tag['POSTGRES_IMAGE_TAG']}@{image_tag['POSTGRES_IMAGE_DIGEST']}"
    if owner is None:
        if not port_free(port):
            port = choose_port(port)
            pb["port"] = port
            credentials["endpoints"]["postgresB"]["port"] = port
        docker.run([
            "run", "-d", "--name", container,
            "--label", f"mad.lab.owner={LAB_OWNER}",
            "--env", "POSTGRES_USER",
            "--env", "POSTGRES_PASSWORD",
            "--env", "POSTGRES_DB=postgres",
            "--publish", f"127.0.0.1:{port}:5432",
            "--volume", f"{volume}:/var/lib/postgresql/data",
            image,
        ], env_extra={
            "POSTGRES_USER": pb["adminUser"],
            "POSTGRES_PASSWORD": pb["adminPassword"],
        })
    else:
        state = docker.inspect("container", container, "{{.State.Status}}") or ""
        if state != "running":
            docker.run(["start", container])
    deadline = time.time() + 90
    last_error = ""
    while time.time() < deadline:
        proc = clients.psql_b("SELECT 1", check=False)
        if proc.returncode == 0:
            return
        last_error = proc.stderr.decode("utf-8", "replace")
        time.sleep(1)
    raise LabError("lab PostgreSQL did not become ready: " + sanitize(last_error[:500]))


def _mysql_db_owned(clients: LiveClients, name: str) -> bool:
    proc = clients.mysql(f"SELECT owner FROM `{name}`.mad_lab_owner", check=False)
    return proc.returncode == 0 and LAB_TOKEN in proc.stdout.decode()


def _mysql_db_exists(clients: LiveClients, name: str) -> bool:
    proc = clients.mysql(f"SHOW DATABASES LIKE '{name}'")
    return name in proc.stdout.decode().split()


def provision_mysql(clients: LiveClients, credentials: dict) -> None:
    roles = credentials["roles"]
    for key, db_name in MYSQL_DATABASES.items():
        if _mysql_db_exists(clients, db_name) and not _mysql_db_owned(clients, db_name):
            raise LabError(f"MySQL database {db_name} exists without the lab ownership marker; refusing")
        clients.mysql(
            f"CREATE DATABASE IF NOT EXISTS `{db_name}` CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;\n"
        )
        clients.mysql(
            "CREATE TABLE IF NOT EXISTS mad_lab_owner (owner VARCHAR(64) NOT NULL) ENGINE=InnoDB;\n"
            f"REPLACE INTO mad_lab_owner (owner) VALUES ('{LAB_TOKEN}');\n"
            + MYSQL_EMPLOYEE_DDL,
            database=db_name,
        )
    grants = [
        ("mysqlPeople", MYSQL_DATABASES["people"], "EmployeeDirectory"),
        ("mysqlPeriod", MYSQL_DATABASES["people"], "FiscalPeriods"),
        ("mysqlPeopleB", MYSQL_DATABASES["people_b"], "EmployeeDirectory"),
        ("mysqlPeopleEmpty", MYSQL_DATABASES["people_empty"], "EmployeeDirectory"),
    ]
    for role_key, db_name, table in grants:
        role = roles[role_key]
        sql = (
            f"DROP USER IF EXISTS '{role['user']}'@'%';\n"
            f"CREATE USER '{role['user']}'@'%' IDENTIFIED BY '{role['password']}';\n"
            f"GRANT SELECT ON `{db_name}`.`{table}` TO '{role['user']}'@'%';\n"
        )
        clients.mysql(sql)


def _tds_db_exists(clients: LiveClients, name: str) -> bool:
    proc = clients.sqlcmd(f"SELECT CASE WHEN DB_ID(N'{name}') IS NULL THEN 0 ELSE 1 END")
    return "1" in proc.stdout.decode().split()


def _tds_db_owned(clients: LiveClients, name: str) -> bool:
    proc = clients.sqlcmd(f"SELECT owner FROM [{name}].dbo.mad_lab_owner", check=False)
    return proc.returncode == 0 and LAB_TOKEN in proc.stdout.decode()


def provision_sqlserver(clients: LiveClients, credentials: dict) -> None:
    roles = credentials["roles"]
    logins = [
        ("sqlserverPayroll", "payroll"),
        ("sqlserverPayrollB", "payroll_b"),
        ("sqlserverPayrollNeg", "payroll_neg"),
    ]
    for role_key, db_key in logins:
        role = roles[role_key]
        db_name = SQLSERVER_DATABASES[db_key]
        if _tds_db_exists(clients, db_name) and not _tds_db_owned(clients, db_name):
            raise LabError(f"SQL Server database {db_name} exists without the lab ownership marker; refusing")
        exists = "1" in clients.sqlcmd(
            f"SELECT CASE WHEN SUSER_ID(N'{role['user']}') IS NULL THEN 0 ELSE 1 END").stdout.decode().split()
        if exists:
            login_sql = (f"ALTER LOGIN [{role['user']}] WITH PASSWORD = N'{role['password']}', "
                         "CHECK_EXPIRATION = OFF;")
        else:
            login_sql = (f"CREATE LOGIN [{role['user']}] WITH PASSWORD = N'{role['password']}', "
                         "CHECK_POLICY = ON, CHECK_EXPIRATION = OFF;")
        clients.sqlcmd(login_sql, database="master")
        db_sql = (
            f"IF DB_ID(N'{db_name}') IS NULL CREATE DATABASE [{db_name}];\n"
        )
        clients.sqlcmd(db_sql, database="master")
        schema_sql = f"""
IF OBJECT_ID(N'dbo.mad_lab_owner', N'U') IS NULL
    CREATE TABLE dbo.mad_lab_owner (owner NVARCHAR(64) NOT NULL);
DELETE FROM dbo.mad_lab_owner;
INSERT INTO dbo.mad_lab_owner (owner) VALUES (N'{LAB_TOKEN}');
IF OBJECT_ID(N'dbo.PayrollPostings', N'U') IS NULL
BEGIN
    {SQLSERVER_POSTINGS_DDL.strip()}
END
IF DATABASE_PRINCIPAL_ID(N'{role['user']}') IS NULL
    CREATE USER [{role['user']}] FOR LOGIN [{role['user']}];
GRANT SELECT ON dbo.PayrollPostings TO [{role['user']}];
"""
        clients.sqlcmd(schema_sql, database=db_name)


def _pg_db_exists(clients: LiveClients, db: str, server: str) -> bool:
    if server == "A":
        out = clients.psql(f"SELECT 1 FROM pg_database WHERE datname = '{db}'", "postgres").stdout.decode()
    else:
        out = clients.psql_b(f"SELECT 1 FROM pg_database WHERE datname = '{db}'", "postgres").stdout.decode()
    return out.strip() == "1"


def _pg_db_owned(clients: LiveClients, db: str, server: str) -> bool:
    proc = (clients.psql if server == "A" else clients.psql_b)(
        "SELECT owner FROM public.mad_lab_owner", db, check=False)
    return proc.returncode == 0 and LAB_TOKEN in proc.stdout.decode()


def _pg_run(clients: LiveClients, server: str, sql: str, db: str, check: bool = True):
    if server == "A":
        return clients.psql(sql, db, check=check)
    return clients.psql_b(sql, db, check=check)


def provision_pg(clients: LiveClients, credentials: dict, server: str,
                 database_map: dict, role_grants: list[tuple[str, str, list[str]]]) -> None:
    roles = credentials["roles"]
    for db_key, (db_name, tables) in database_map.items():
        if not IDENTIFIER_RE.match(db_name):
            raise LabError(f"unsafe database name {db_name!r}")
        exists = _pg_db_exists(clients, db_name, server)
        if exists and not _pg_db_owned(clients, db_name, server):
            raise LabError(f"PostgreSQL database {db_name} exists without the lab ownership marker; refusing")
        if not exists:
            _pg_run(clients, server, f'CREATE DATABASE "{db_name}"', "postgres")
        ddl = ("CREATE TABLE IF NOT EXISTS public.mad_lab_owner (owner TEXT NOT NULL);\n"
               "DELETE FROM public.mad_lab_owner;\n"
               f"INSERT INTO public.mad_lab_owner (owner) VALUES ('{LAB_TOKEN}');\n")
        for table in tables:
            if table == "EmployeeAssignment":
                ddl += PG_ASSIGNMENT_DDL
            elif table == "CostCenter":
                ddl += PG_CENTER_DDL
            elif table == "RegionalBudgets":
                ddl += PG_BUDGET_DDL
        _pg_run(clients, server, ddl, db_name)
    # Roles and privileges: only the roles granted on this server.
    server_role_keys = sorted({key for key, _db, _tables in role_grants})
    for key in server_role_keys:
        role = roles[key]
        proc = _pg_run(clients, server,
                       f"SELECT 1 FROM pg_roles WHERE rolname = '{role['user']}'",
                       "postgres")
        exists = proc.stdout.decode().strip() == "1"
        if exists:
            _pg_run(clients, server,
                    f"ALTER ROLE \"{role['user']}\" WITH LOGIN PASSWORD '{role['password']}'",
                    "postgres")
        else:
            _pg_run(clients, server,
                    f"CREATE ROLE \"{role['user']}\" LOGIN PASSWORD '{role['password']}'",
                    "postgres")
    # Database-level connect is granted only to the roles that use that database.
    connect_roles: dict[str, set[str]] = {}
    for key, db_name, _tables in role_grants:
        connect_roles.setdefault(db_name, set()).add(roles[key]["user"])
    for db_name in [value[0] for value in database_map.values()]:
        sql = f'REVOKE ALL ON DATABASE "{db_name}" FROM PUBLIC;\n'
        for user in sorted(connect_roles.get(db_name, set())):
            sql += f'GRANT CONNECT ON DATABASE "{db_name}" TO "{user}";\n'
        _pg_run(clients, server, sql, "postgres")
    # Table privileges.
    grants_by_db: dict[str, list[tuple[str, list[str]]]] = {}
    for key, db_name, tables in role_grants:
        grants_by_db.setdefault(db_name, []).append((roles[key]["user"], tables))
    for db_name, entries in grants_by_db.items():
        sql = "REVOKE ALL ON SCHEMA public FROM PUBLIC;\nGRANT USAGE ON SCHEMA public TO PUBLIC;\n"
        for user, tables in entries:
            for table in tables:
                sql += (f'REVOKE ALL ON TABLE public."{table}" FROM PUBLIC;\n'
                        f'GRANT SELECT ON TABLE public."{table}" TO "{user}";\n')
        _pg_run(clients, server, sql, db_name)


def provision_pg_a(clients: LiveClients, credentials: dict) -> None:
    grants = [
        ("pgAssign", PG_A_DATABASES["assignments"][0], ["EmployeeAssignment"]),
        ("pgAssignMissing", PG_A_DATABASES["assignments_missing"][0], ["EmployeeAssignment"]),
        ("pgAssignDuplicate", PG_A_DATABASES["assignments_duplicate"][0], ["EmployeeAssignment"]),
        ("pgAssignInvalid", PG_A_DATABASES["assignments_invalid"][0], ["EmployeeAssignment"]),
        ("pgCollisionA", PG_A_DATABASES["collision"][0], ["EmployeeAssignment", "CostCenter"]),
        ("pgAltAssign", PG_A_DATABASES["alt_assignments"][0], ["EmployeeAssignment"]),
        ("pgAltCenter", PG_A_DATABASES["alt_centers"][0], ["CostCenter"]),
        ("pgAltSharedAssign", PG_A_DATABASES["alt_shared"][0], ["EmployeeAssignment"]),
        ("pgAltSharedCenter", PG_A_DATABASES["alt_shared"][0], ["CostCenter"]),
    ]
    provision_pg(clients, credentials, "A", PG_A_DATABASES, grants)


def provision_pg_b(clients: LiveClients, credentials: dict) -> None:
    grants = [
        ("pgCenter", PG_B_DATABASES["centers"][0], ["CostCenter"]),
        ("pgBudget", PG_B_DATABASES["centers"][0], ["RegionalBudgets"]),
        ("pgCenterEmpty", PG_B_DATABASES["centers_empty"][0], ["CostCenter"]),
        ("pgCollisionB", PG_B_DATABASES["collision"][0], ["EmployeeAssignment", "CostCenter"]),
    ]
    provision_pg(clients, credentials, "B", PG_B_DATABASES, grants)


def command_up(state_dir: Path, docker_bin: str = "docker") -> dict:
    docker = Docker()
    docker.binary = docker_bin
    cred_path = credentials_path(state_dir)
    state_existed = cred_path.exists()
    if state_existed:
        credentials = load_credentials(state_dir)
    else:
        # Refuse before generating state if any of our resources already exist.
        probe = {
            "stock": {"mysqlRootPassword": STOCK_MYSQL_ROOT[1],
                      "sqlserverSA": list(STOCK_SQLSERVER_SA),
                      "postgresAdmin": list(STOCK_PG_ADMIN)},
            "roles": {key: {"user": user, "password": "-"} for key, user in default_role_layout().items()},
            "postgresB": {"adminUser": LAB_PG_ADMIN, "adminPassword": "-",
                          "container": LAB_PG_CONTAINER, "volume": LAB_PG_VOLUME,
                          "port": LAB_PG_PORT_DEFAULT},
            "endpoints": {"postgresB": {"port": LAB_PG_PORT_DEFAULT}},
        }
        stock_preflight(probe, docker_bin=docker_bin)
        credentials = fresh_credentials(state_dir, None)
        write_json_private(cred_path, credentials)
        for secret in _all_secrets(credentials):
            SECRETS.add(secret)
    clients = LiveClients(docker, credentials)
    ensure_lab_pg(clients, credentials)
    provision_mysql(clients, credentials)
    provision_sqlserver(clients, credentials)
    provision_pg_a(clients, credentials)
    provision_pg_b(clients, credentials)
    credentials["targets"] = build_targets(credentials, credentials.get("scale"))
    credentials["provisionedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    write_json_private(cred_path, credentials)
    return {"ok": True, "owner": LAB_OWNER, "postgresBPort": credentials["postgresB"]["port"],
            "credentials": str(cred_path)}


# ---------------------------------------------------------------- seeding ---

def _write_csv(path: Path, rows) -> tuple[int, str, int]:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    sha = hashlib.sha256()
    count = 0
    with open(temporary, "w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle, lineterminator="\n")
        for row in rows:
            writer.writerow(list(row))
            count += 1
    data = temporary.read_bytes()
    sha.update(data)
    size = len(data)
    os.replace(temporary, path)
    return count, sha.hexdigest(), size


def _employee_csv_rows(employees: list[recipe.Employee]):
    for employee in employees:
        yield (employee.employee_id, employee.first_name, employee.last_name,
               employee.full_name, employee.gender, employee.hire_date)


def _posting_csv_rows(scale: str, employees: list[recipe.Employee], variant: str):
    for posting_id, employee_id, period_code, cents, amount in recipe.posting_rows(
            scale, employees, variant):
        yield (posting_id, employee_id, period_code, cents, amount)


def _sql_table_exists_pg(clients: LiveClients, server: str, db: str, table: str) -> bool:
    proc = _pg_run(clients, server,
                   f"SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='{table}'",
                   db, check=False)
    return proc.returncode == 0 and proc.stdout.decode().strip() == "1"


def _truncate_pg(clients: LiveClients, server: str, db: str, tables: list[str]) -> None:
    present = [t for t in tables if _sql_table_exists_pg(clients, server, db, t)]
    if present:
        joined = ", ".join(f'public."{t}"' for t in present)
        _pg_run(clients, server, f"TRUNCATE TABLE {joined};", db)


def _copy_file_into_pg(clients: LiveClients, server: str, db: str, table: str,
                       columns: list[str], csv_path: Path) -> None:
    header = ("COPY public.\"" + table + "\" (" + ", ".join(f'"{c}"' for c in columns) +
              ") FROM STDIN WITH (FORMAT csv);\n").encode("utf-8")
    footer = b"\\.\n"
    data = csv_path.read_bytes()
    if server == "A":
        result = clients.psql("", db, check=False, input_bytes=header + data + footer)
    else:
        result = clients.psql_b("", db, check=False, input_bytes=header + data + footer)
    if result.returncode != 0:
        raise LabError(f"PostgreSQL COPY into {db}.{table} failed: "
                       + sanitize(result.stderr.decode("utf-8", "replace")[:1200]))


def _sqlserver_copy_csv(docker: Docker, container_path: str, csv_path: Path) -> None:
    inner = f"cat > {container_path}"
    proc = docker.run(["exec", "-i", STOCK_SQLSERVER_CONTAINER, "sh", "-c", inner],
                      input_bytes=csv_path.read_bytes(), check=False)
    if proc.returncode != 0:
        raise LabError("could not stage CSV in the SQL Server container: "
                       + sanitize(proc.stderr.decode("utf-8", "replace")[:500]))


def _mysql_stage_csv(docker: Docker, container_path: str, csv_path: Path) -> None:
    inner = f"cat > '{container_path}'"
    proc = docker.run(["exec", "-i", STOCK_MYSQL_CONTAINER, "sh", "-c", inner],
                      input_bytes=csv_path.read_bytes(), check=False)
    if proc.returncode != 0:
        raise LabError("could not stage CSV in the MySQL container: "
                       + sanitize(proc.stderr.decode("utf-8", "replace")[:500]))


def seed(state_dir: Path, scale: str, docker_bin: str = "docker",
         skip_generate: bool = False) -> dict:
    docker = Docker()
    docker.binary = docker_bin
    credentials = load_credentials(state_dir)
    clients = LiveClients(docker, credentials)
    employees = recipe.employees_for_scale(scale, state_dir, docker_bin=docker_bin)
    load_dir = state_dir / "load" / scale
    load_dir.mkdir(parents=True, exist_ok=True)

    if not skip_generate:
        variants = (generate.VARIANTS_SMALL if scale == "small" else ["base"])
        generate.generate(state_dir, scale, variants=variants, docker_bin=docker_bin,
                          write_reference_database=(scale == "small"))
        sections = None if scale == "small" else ["flagship"]
        expected = oracle.generate_expected(scale, employees, sections=sections)
        expected_path = state_dir / f"expected-{scale}.json"
        temporary = expected_path.with_suffix(".json.tmp")
        temporary.write_text(json.dumps(expected, ensure_ascii=False, separators=(",", ":")) + "\n",
                             encoding="utf-8")
        os.replace(temporary, expected_path)

    # Prepare CSV load files once (deterministic, never committed).
    employees_csv = load_dir / "employees.csv"
    emp_count, emp_sha, emp_size = _write_csv(employees_csv, _employee_csv_rows(employees))
    postings_csv = load_dir / "postings.csv"
    post_count, post_sha, post_size = _write_csv(postings_csv, _posting_csv_rows(scale, employees, "base"))
    assignments_csv = load_dir / "assignments.csv"
    assign_count, assign_sha, assign_size = _write_csv(assignments_csv,
                                                       recipe.assignment_rows(scale, employees, "base"))
    centers_csv = load_dir / "centers.csv"
    center_count, center_sha, center_size = _write_csv(centers_csv, recipe.center_rows("base"))
    centers_b_csv = load_dir / "centers_collision_b.csv"
    _write_csv(centers_b_csv, recipe.center_rows("collision_b"))
    assignments_b_csv = load_dir / "assignments_collision_b.csv"
    _write_csv(assignments_b_csv, recipe.assignment_rows(scale, employees, "collision_b"))
    budgets_csv = load_dir / "budgets.csv"
    budget_count, budget_sha, budget_size = _write_csv(budgets_csv,
                                                      recipe.budget_rows(scale, employees))
    periods_csv = load_dir / "periods.csv"
    period_count, period_sha, period_size = _write_csv(periods_csv, recipe.period_rows(scale))

    summary = {"scale": scale, "employees": emp_count, "postings": post_count,
               "assignments": assign_count, "centers": center_count, "budgets": budget_count,
               "periods": period_count, "startedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}

    # MySQL: employees + periods.
    staged_path = "/var/lib/mysql-files/mad_payroll_employees.csv"
    _mysql_stage_csv(docker, staged_path, employees_csv)
    for db_key, db_name in MYSQL_DATABASES.items():
        clients.mysql("DELETE FROM FiscalPeriods;\nDELETE FROM EmployeeDirectory;", database=db_name)
        if db_key != "people_empty":
            load_sql = (
                "SET unique_checks=0; SET foreign_key_checks=0;\n"
                f"LOAD DATA INFILE '{staged_path}' INTO TABLE EmployeeDirectory "
                "FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '\"' "
                "LINES TERMINATED BY '\\n' "
                "(EmployeeId, FirstName, LastName, FullName, Gender, HireDate);\n"
            )
            clients.mysql(load_sql, database=db_name)
        if period_count:
            values = ",".join(
                "('" + code.replace("'", "''") + "','" + name.replace("'", "''") + "')"
                for code, name in recipe.period_rows(scale))
            clients.mysql(f"INSERT INTO FiscalPeriods (PeriodCode, PeriodName) VALUES {values};",
                          database=db_name)
    clients.mysql(f"SELECT 1;", check=True)
    # Remove the staged file from the container.
    docker.run(["exec", STOCK_MYSQL_CONTAINER, "sh", "-c",
                f"rm -f '{staged_path}'"], check=False)

    # SQL Server: base postings, then server-side copies for the variants.
    container_postings = "/tmp/mad_payroll_postings.csv"
    _sqlserver_copy_csv(docker, container_postings, postings_csv)
    bulk = (
        "DELETE FROM dbo.PayrollPostings;\n"
        f"BULK INSERT dbo.PayrollPostings FROM '{container_postings}' "
        "WITH (FORMAT = 'CSV', FIELDTERMINATOR = ',', ROWTERMINATOR = '\\n', "
        "FIELDQUOTE = '\"', TABLOCK, BATCHSIZE = 50000);\n"
    )
    clients.sqlcmd(bulk, database=SQLSERVER_DATABASES["payroll"])
    docker.run(["exec", STOCK_SQLSERVER_CONTAINER, "sh", "-c",
                f"rm -f {container_postings}"], check=False)
    first_employee = employees[0].employee_id
    for db_key in ("payroll_b", "payroll_neg"):
        db_name = SQLSERVER_DATABASES[db_key]
        clients.sqlcmd(
            "DELETE FROM dbo.PayrollPostings;\n"
            f"INSERT INTO dbo.PayrollPostings (PostingId, EmployeeId, PayPeriod, GrossCents, GrossAmount) "
            f"SELECT PostingId, EmployeeId, PayPeriod, GrossCents, GrossAmount FROM [{SQLSERVER_DATABASES['payroll']}].dbo.PayrollPostings;\n",
            database=db_name)
    clients.sqlcmd(
        f"UPDATE dbo.PayrollPostings SET GrossCents = GrossCents + {recipe.COLLISION_B_POSTING_DELTA_CENTS}, "
        f"GrossAmount = CAST((GrossCents + {recipe.COLLISION_B_POSTING_DELTA_CENTS}) AS DECIMAL(14,2)) / 100 "
        "WHERE PostingId = 1;",
        database=SQLSERVER_DATABASES["payroll_b"])
    clients.sqlcmd(
        f"UPDATE dbo.PayrollPostings SET GrossCents = {recipe.NEGATIVE_GROSS_CENTS}, "
        f"GrossAmount = CAST({recipe.NEGATIVE_GROSS_CENTS} AS DECIMAL(14,2)) / 100 "
        f"WHERE PostingId = {recipe.NEGATIVE_POSTING_ID};",
        database=SQLSERVER_DATABASES["payroll_neg"])

    # PostgreSQL A: assignments + collision A centers + alt arrangement copies.
    a_assignment_cols = ["EmployeeId", "CostCenterId"]
    a_center_cols = ["CostCenterId", "CenterName", "RegionId", "RegionName"]
    assignment_dbs = [
        ("assignments", "base"),
        ("assignments_missing", "base"),
        ("assignments_duplicate", "base"),
        ("assignments_invalid", "base"),
        ("collision", "base"),
        ("alt_assignments", "base"),
        ("alt_shared", "base"),
    ]
    for db_key, _variant in assignment_dbs:
        db_name, tables = PG_A_DATABASES[db_key]
        _truncate_pg(clients, "A", db_name, tables)
        _copy_file_into_pg(clients, "A", db_name, "EmployeeAssignment", a_assignment_cols,
                           assignments_csv)
    first_key = employees[0].employee_id
    second_key = employees[1].employee_id
    _pg_run(clients, "A",
            f'DELETE FROM public."EmployeeAssignment" WHERE "EmployeeId" = {first_key};',
            PG_A_DATABASES["assignments_missing"][0])
    _pg_run(clients, "A",
            f'INSERT INTO public."EmployeeAssignment" ("EmployeeId", "CostCenterId") '
            f'VALUES ({first_key}, {recipe.DUPLICATE_EXTRA_CENTER_ID});',
            PG_A_DATABASES["assignments_duplicate"][0])
    _pg_run(clients, "A",
            f'UPDATE public."EmployeeAssignment" SET "CostCenterId" = {recipe.INVALID_CENTER_ID} '
            f'WHERE "EmployeeId" = {second_key};',
            PG_A_DATABASES["assignments_invalid"][0])
    for db_key in ("collision", "alt_centers", "alt_shared"):
        db_name, tables = PG_A_DATABASES[db_key]
        if "CostCenter" in tables:
            _truncate_pg(clients, "A", db_name, ["CostCenter"])
            _copy_file_into_pg(clients, "A", db_name, "CostCenter", a_center_cols, centers_csv)

    # PostgreSQL B: centers, budgets, empty centers, and the collision endpoint.
    _truncate_pg(clients, "B", PG_B_DATABASES["centers"][0], ["CostCenter", "RegionalBudgets"])
    _truncate_pg(clients, "B", PG_B_DATABASES["centers_empty"][0], ["CostCenter"])
    _copy_file_into_pg(clients, "B", PG_B_DATABASES["centers"][0], "CostCenter",
                       a_center_cols, centers_csv)
    _copy_file_into_pg(clients, "B", PG_B_DATABASES["centers"][0], "RegionalBudgets",
                       ["BudgetId", "RegionId", "PeriodCode", "BudgetCents", "BudgetAmount"],
                       budgets_csv)
    collision_b_db = PG_B_DATABASES["collision"][0]
    _truncate_pg(clients, "B", collision_b_db, ["EmployeeAssignment", "CostCenter"])
    _copy_file_into_pg(clients, "B", collision_b_db, "EmployeeAssignment",
                       a_assignment_cols, assignments_b_csv)
    _copy_file_into_pg(clients, "B", collision_b_db, "CostCenter",
                       a_center_cols, centers_b_csv)

    summary.update({
        "finishedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "loadFiles": {
            "employees": {"bytes": emp_size, "sha256": emp_sha},
            "postings": {"bytes": post_size, "sha256": post_sha},
            "assignments": {"bytes": assign_size, "sha256": assign_sha},
            "centers": {"bytes": center_size, "sha256": center_sha},
            "budgets": {"bytes": budget_size, "sha256": budget_sha},
            "periods": {"bytes": period_size, "sha256": period_sha},
        },
        "variantScope": ("all variants" if scale == "small"
                         else "base, collision_b, missing/duplicate/invalid assignments"),
    })
    credentials["scale"] = scale
    credentials["targets"] = build_targets(credentials, scale)
    credentials["seededAt"] = summary["finishedAt"]
    write_json_private(credentials_path(state_dir), credentials)
    seed_record = state_dir / f"seed-{scale}.json"
    seed_record.write_text(json.dumps(summary, indent="\t", sort_keys=True) + "\n", encoding="utf-8")
    return summary


# --------------------------------------------------------------- verifying ---

def _live_query(clients: LiveClients, target: dict, sql: str, check: bool = True):
    driver = target["driver"]
    if driver == "mysql":
        alias = clients.host_alias(STOCK_MYSQL_CONTAINER)
        return clients.mysql(sql, database=target["database"], user=target["username"],
                             password=target["password"], host=alias,
                             port=target["port"], check=check)
    if driver == "postgres":
        container = STOCK_PG_CONTAINER if target["port"] == STOCK_PG_PORT else LAB_PG_CONTAINER
        alias = clients.host_alias(container)
        args = ["exec", "-i", "-e", "PGPASSWORD", container, "psql", "-X",
                "-v", "ON_ERROR_STOP=1", f"--username={target['username']}",
                f"--dbname={target['database']}", "--host", alias,
                "--port", str(target["port"]),
                "--tuples-only", "--no-align", "--quiet"]
        return clients.docker.run(args, input_bytes=sql.encode("utf-8") + b"\n",
                                  env_extra={"PGPASSWORD": target["password"]}, check=check)
    # sqlserver
    alias = clients.host_alias(STOCK_SQLSERVER_CONTAINER)
    server = f"{alias},{target['port']}"
    inner = (
        f"/opt/mssql-tools18/bin/sqlcmd -S '{server}' -C -b -h -1 -W "
        f"-d {target['database']}"
    )
    args = ["exec", "-i", "-e", "SQLCMDUSER", "-e", "SQLCMDPASSWORD",
            STOCK_SQLSERVER_CONTAINER, "sh", "-c", inner]
    script = ("SET NOCOUNT ON;\n" + sql + "\n").encode("utf-8")
    return clients.docker.run(args, input_bytes=script,
                              env_extra={"SQLCMDUSER": target["username"],
                                         "SQLCMDPASSWORD": target["password"]}, check=check)


ROW_SELECTS = {
    "PayrollPostings": (
        ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount"],
        ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount"],
    ),
    "EmployeeDirectory": (
        ["EmployeeId", "FirstName", "LastName", "FullName", "Gender", "HireDate"],
        ["EmployeeId", "FirstName", "LastName", "FullName", "Gender", "HireDate"],
    ),
    "EmployeeAssignment": (
        ["EmployeeId", "CostCenterId"],
        ["EmployeeId", "CostCenterId"],
    ),
    "CostCenter": (
        ["CostCenterId", "CenterName", "RegionId", "RegionName"],
        ["CostCenterId", "CenterName", "RegionId", "RegionName"],
    ),
    "FiscalPeriods": (
        ["PeriodCode", "PeriodName"],
        ["PeriodCode", "PeriodName"],
    ),
    "RegionalBudgets": (
        ["BudgetId", "RegionId", "PeriodCode", "BudgetCents", "BudgetAmount"],
        ["BudgetId", "RegionId", "PeriodCode", "BudgetCents", "BudgetAmount"],
    ),
}


def _quote(driver: str, name: str) -> str:
    if driver == "mysql":
        return f"`{name}`"
    if driver == "postgres":
        return f'"{name}"'
    return f"[{name}]"


def _row_select_sql(driver: str, table: str, columns: list[str], order_by: list[str]) -> str:
    def q(name: str) -> str:
        return _quote(driver, name)

    def cast(col: str) -> str:
        qc = q(col)
        if driver == "mysql":
            if col == "HireDate":
                return f"DATE_FORMAT({qc}, '%Y-%m-%d')"
            return f"CAST({qc} AS CHAR)"
        if driver == "postgres":
            if col == "HireDate":
                return f"to_char({qc}, 'YYYY-MM-DD')"
            if col == "GrossAmount" or col == "BudgetAmount":
                return f"to_char({qc}, 'FM9999999999990.00')"
            return f"CAST({qc} AS text)"
        # sqlserver
        if col == "HireDate":
            return f"CONVERT(varchar(10), {qc}, 23)"
        if col in ("GrossAmount", "BudgetAmount"):
            return f"CAST({qc} AS varchar(40))"
        return f"CAST({qc} AS varchar(400))"

    def coalesce(expr: str) -> str:
        if driver == "mysql":
            return f"IFNULL({expr}, '{NULL_SENTINEL}')"
        if driver == "postgres":
            return f"COALESCE({expr}, '{NULL_SENTINEL}')"
        return f"ISNULL({expr}, '{NULL_SENTINEL}')"

    parts = [coalesce(cast(col)) for col in columns]
    if driver == "mysql":
        separator = "CONCAT_WS('|', " + ", ".join(parts) + ")"
    elif driver == "postgres":
        separator = "concat_ws('|', " + ", ".join(parts) + ")"
    else:
        separator = " + '|' + ".join(parts)
    order = ", ".join(q(name) for name in order_by)
    return f"SELECT {separator} FROM {q(table)} ORDER BY {order};"


def _parse_value(column: str, raw: str):
    if raw == NULL_SENTINEL:
        return None
    if column in ("GrossAmount", "BudgetAmount"):
        return raw
    if column in ("PayrollPostings", "PostingId", "EmployeeId", "CostCenterId", "RegionId",
                  "GrossCents", "BudgetId", "BudgetCents", "CostCenterId"):
        return int(raw)
    return raw


NUMERIC_COLUMNS = {"PostingId", "EmployeeId", "CostCenterId", "RegionId", "GrossCents",
                   "BudgetId", "BudgetCents"}


def _parse_row(columns: list[str], line: str):
    parts = line.split(DELIMITER)
    if len(parts) != len(columns):
        raise LabError(f"unexpected column count in live row: {len(parts)} for {columns}")
    values = []
    for column, raw in zip(columns, parts):
        if raw == NULL_SENTINEL:
            values.append(None)
        elif column in NUMERIC_COLUMNS:
            values.append(int(raw))
        else:
            values.append(raw)
    return tuple(values)


def _stream_live_rows(clients: LiveClients, target: dict, table: str, columns: list[str],
                      order_by: list[str], sql: str):
    driver = target["driver"]
    if driver == "mysql":
        alias = clients.host_alias(STOCK_MYSQL_CONTAINER)
        args = ["exec", "-i", "-e", "MYSQL_PWD", STOCK_MYSQL_CONTAINER, "mysql",
                f"--user={target['username']}", "--default-character-set=utf8mb4",
                f"--host={alias}", f"--port={target['port']}", "--protocol=TCP",
                "--batch", "--raw", "--skip-column-names", target["database"]]
        env_extra = {"MYSQL_PWD": target["password"]}
    elif driver == "postgres":
        container = STOCK_PG_CONTAINER if target["port"] == STOCK_PG_PORT else LAB_PG_CONTAINER
        alias = clients.host_alias(container)
        args = ["exec", "-i", "-e", "PGPASSWORD", container, "psql", "-X",
                "-v", "ON_ERROR_STOP=1", f"--username={target['username']}",
                f"--dbname={target['database']}", "--host", alias,
                "--port", str(target["port"]),
                "--tuples-only", "--no-align", "--quiet"]
        env_extra = {"PGPASSWORD": target["password"]}
    else:
        alias = clients.host_alias(STOCK_SQLSERVER_CONTAINER)
        server = f"{alias},{target['port']}"
        inner = (
            f"/opt/mssql-tools18/bin/sqlcmd -S '{server}' -C -b -h -1 -W "
            f"-d {target['database']}"
        )
        args = ["exec", "-i", "-e", "SQLCMDUSER", "-e", "SQLCMDPASSWORD",
                STOCK_SQLSERVER_CONTAINER, "sh", "-c", inner]
        env_extra = {"SQLCMDUSER": target["username"], "SQLCMDPASSWORD": target["password"]}
        sql = "SET NOCOUNT ON;\n" + sql
    env = os.environ.copy()
    if os.name == "nt":
        env["MSYS_NO_PATHCONV"] = "1"
    env.update(env_extra)
    proc = subprocess.Popen([clients.docker.binary] + args, stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    assert proc.stdin is not None and proc.stdout is not None
    proc.stdin.write(sql.encode("utf-8") + b"\n")
    proc.stdin.close()
    digest = hashlib.sha256()
    domain = f"live-verify:{target['database']}:{table}"
    digest.update(domain.encode("utf-8") + b"\n")
    digest.update(recipe.canonical_json(columns).encode("utf-8") + b"\n")
    count = 0
    for raw_line in proc.stdout:
        line = raw_line.decode("utf-8", "replace").rstrip("\r\n")
        if line == "":
            continue
        row = _parse_row(columns, line)
        digest.update(recipe.canonical_json(list(row)).encode("utf-8") + b"\n")
        count += 1
    stderr = proc.stderr.read().decode("utf-8", "replace") if proc.stderr else ""
    returncode = proc.wait()
    if returncode != 0:
        raise LabError(f"live row stream failed on {target['database']}.{table}: "
                       + sanitize(stderr[:1000]))
    return count, digest.hexdigest()


def _expected_digest(table: str, rows, columns: list[str], domain: str) -> tuple[int, str]:
    rows_list = list(rows)
    body = recipe.rows_digest(columns, rows_list, domain)
    return len(rows_list), body


def verify(state_dir: Path, scale: str, docker_bin: str = "docker") -> dict:
    docker = Docker()
    docker.binary = docker_bin
    credentials = load_credentials(state_dir)
    clients = LiveClients(docker, credentials)
    targets = build_targets(credentials, scale)
    employees = recipe.employees_for_scale(scale, state_dir, docker_bin=docker_bin)
    checks = []

    def check(name: str, ok: bool, detail: str = ""):
        checks.append({"name": name, "ok": bool(ok), "detail": detail})
        if not ok:
            raise LabError(f"verification failed: {name}: {detail}")

    def compare_table(target_name: str, table: str, expected_rows, columns: list[str],
                      order_by: list[str]):
        target = targets[target_name]
        sql = _row_select_sql(target["driver"], table, columns, order_by)
        count, observed_digest = _stream_live_rows(clients, target, table, columns,
                                                    order_by, sql)
        domain = f"live-verify:{target['database']}:{table}"
        expected_list = list(expected_rows)
        for row in expected_list:
            for value in row:
                if isinstance(value, str) and DELIMITER in value:
                    raise LabError("fixture value contains the verification delimiter")
        expected_digest = recipe.rows_digest(columns, expected_list, domain)
        check(f"{target_name}.{table}.count", count == len(expected_list),
              f"observed {count} expected {len(expected_list)}")
        check(f"{target_name}.{table}.digest", observed_digest == expected_digest,
              f"observed {observed_digest[:16]} expected {expected_digest[:16]}")

    # Flagship base leaves and variants.
    compare_table("payroll", "PayrollPostings",
                  recipe.posting_rows(scale, employees, "base"), *ROW_SELECTS["PayrollPostings"])
    compare_table("payroll_b", "PayrollPostings",
                  recipe.posting_rows(scale, employees, "collision_b"),
                  *ROW_SELECTS["PayrollPostings"])
    compare_table("payroll_negative", "PayrollPostings",
                  recipe.posting_rows(scale, employees, "negative"),
                  *ROW_SELECTS["PayrollPostings"])
    compare_table("employees", "EmployeeDirectory",
                  _employee_csv_rows(employees), *ROW_SELECTS["EmployeeDirectory"])
    compare_table("employees_b", "EmployeeDirectory",
                  _employee_csv_rows(employees), *ROW_SELECTS["EmployeeDirectory"])
    compare_table("employees_empty", "EmployeeDirectory", [], *ROW_SELECTS["EmployeeDirectory"])
    compare_table("periods", "FiscalPeriods",
                  recipe.period_rows(scale), *ROW_SELECTS["FiscalPeriods"])
    compare_table("centers", "CostCenter",
                  recipe.center_rows("base"), *ROW_SELECTS["CostCenter"])
    compare_table("centers_empty", "CostCenter", [], *ROW_SELECTS["CostCenter"])
    compare_table("budgets", "RegionalBudgets",
                  recipe.budget_rows(scale, employees), *ROW_SELECTS["RegionalBudgets"])

    def assignment_expected(variant):
        return list(recipe.assignment_rows(scale, employees, variant))

    compare_table("assignments", "EmployeeAssignment", assignment_expected("base"),
                  *ROW_SELECTS["EmployeeAssignment"])
    compare_table("assignments_missing", "EmployeeAssignment", assignment_expected("missing"),
                  *ROW_SELECTS["EmployeeAssignment"])
    compare_table("assignments_duplicate", "EmployeeAssignment", assignment_expected("duplicate"),
                  *ROW_SELECTS["EmployeeAssignment"])
    compare_table("assignments_invalid", "EmployeeAssignment", assignment_expected("invalid_center"),
                  *ROW_SELECTS["EmployeeAssignment"])
    compare_table("alt_assignments", "EmployeeAssignment", assignment_expected("base"),
                  *ROW_SELECTS["EmployeeAssignment"])
    compare_table("alt_centers", "CostCenter", recipe.center_rows("base"), *ROW_SELECTS["CostCenter"])
    compare_table("alt_shared_assignments", "EmployeeAssignment", assignment_expected("base"),
                  *ROW_SELECTS["EmployeeAssignment"])
    compare_table("alt_shared_centers", "CostCenter", recipe.center_rows("base"),
                  *ROW_SELECTS["CostCenter"])
    compare_table("collision_a_assignments", "EmployeeAssignment", assignment_expected("base"),
                  *ROW_SELECTS["EmployeeAssignment"])
    compare_table("collision_a_centers", "CostCenter", recipe.center_rows("base"),
                  *ROW_SELECTS["CostCenter"])
    compare_table("collision_b_assignments", "EmployeeAssignment",
                  assignment_expected("collision_b"), *ROW_SELECTS["EmployeeAssignment"])
    compare_table("collision_b_centers", "CostCenter", recipe.center_rows("collision_b"),
                  *ROW_SELECTS["CostCenter"])

    # Permission and identity checks: each read-only login must fail against the
    # other leaf's protected data.
    deny = verify_denials(clients, credentials, targets)
    for entry in deny:
        check(entry["name"], entry["ok"], entry.get("detail", ""))

    result = {"ok": True, "scale": scale, "checks": len(checks), "checksPassed": len(checks),
              "verifiedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
              "denials": deny, "summary": checks}
    report = state_dir / f"verify-{scale}.json"
    report.write_text(json.dumps(result, indent="\t", sort_keys=True) + "\n", encoding="utf-8")
    return result


def verify_denials(clients: LiveClients, credentials: dict, targets: dict) -> list[dict]:
    results = []

    def expect_denied(name: str, proc, needle: str | None = None):
        text = (proc.stderr + proc.stdout).decode("utf-8", "replace")
        ok = proc.returncode != 0 and (needle is None or needle.lower() in text.lower())
        results.append({"name": name, "ok": ok, "exit": proc.returncode,
                        "detail": sanitize(text.strip().splitlines()[-1][:200] if text.strip() else "")})

    # MySQL: another table in the same database and the other database.
    mysql_people = targets["employees"]
    alias = clients.host_alias(STOCK_MYSQL_CONTAINER)
    expect_denied("deny.mysql.people->periods",
                  clients.mysql("SELECT COUNT(*) FROM FiscalPeriods",
                                database=MYSQL_DATABASES["people"],
                                user=mysql_people["username"],
                                password=mysql_people["password"], host=alias,
                                port=mysql_people["port"], check=False),
                  "SELECT command denied")
    expect_denied("deny.mysql.periods->employees",
                  clients.mysql("SELECT COUNT(*) FROM EmployeeDirectory",
                                database=MYSQL_DATABASES["people"],
                                user=targets["periods"]["username"],
                                password=targets["periods"]["password"], host=alias,
                                port=targets["periods"]["port"], check=False),
                  "SELECT command denied")
    expect_denied("deny.mysql.people->other-database",
                  clients.mysql("SELECT COUNT(*) FROM EmployeeDirectory",
                                database=MYSQL_DATABASES["people_b"],
                                user=mysql_people["username"],
                                password=mysql_people["password"], host=alias,
                                port=mysql_people["port"], check=False),
                  "ERROR 1044")

    # PostgreSQL A: cross-database connect and cross-table within a shared database.
    def pg_exec(target_name, sql, check=False, password_override=None, port_override=None,
                database_override=None):
        t = dict(targets[target_name])
        if password_override is not None:
            t["password"] = password_override
        if port_override is not None:
            t["port"] = port_override
        if database_override is not None:
            t["database"] = database_override
        return _live_query(clients, t, sql, check=check)

    expect_denied("deny.pg.assign->centers-database",
                  pg_exec("assignments", 'SELECT COUNT(*) FROM public."CostCenter"',
                          database_override=PG_A_DATABASES["alt_centers"][0]),
                  "permission denied")
    expect_denied("deny.pg.center->assignments-database",
                  pg_exec("alt_centers", 'SELECT COUNT(*) FROM public."EmployeeAssignment"',
                          database_override=PG_A_DATABASES["assignments"][0]),
                  "permission denied")
    expect_denied("deny.pg.center-b->collision-database",
                  pg_exec("centers", 'SELECT COUNT(*) FROM public."CostCenter"',
                          database_override=PG_B_DATABASES["collision"][0]),
                  "permission denied")
    expect_denied("deny.pg.alt-shared-assign->centers-table",
                  pg_exec("alt_shared_assignments", 'SELECT COUNT(*) FROM public."CostCenter"'),
                  "permission denied")
    expect_denied("deny.pg.alt-shared-center->assignments-table",
                  pg_exec("alt_shared_centers", 'SELECT COUNT(*) FROM public."EmployeeAssignment"'),
                  "permission denied")
    # Same username, different secret on the two PostgreSQL servers.
    expect_denied("deny.pg.collision-same-username-different-secret",
                  pg_exec("collision_a_assignments",
                          'SELECT COUNT(*) FROM public."EmployeeAssignment"',
                          password_override=targets["collision_b_centers"]["password"]),
                  "authentication failed")
    expect_denied("deny.pg.collision-b-same-username-different-secret",
                  pg_exec("collision_b_centers",
                          'SELECT COUNT(*) FROM public."CostCenter"',
                          password_override=targets["collision_a_assignments"]["password"]),
                  "authentication failed")
    # SQL Server: another lab database and the stock database are denied.
    sql_target = targets["payroll"]
    expect_denied("deny.sqlserver.payroll->other-lab-database",
                  _live_query(clients, sql_target,
                              f"SELECT COUNT(*) FROM [{SQLSERVER_DATABASES['payroll_b']}].dbo.PayrollPostings",
                              check=False),
                  "not able to access")
    expect_denied("deny.sqlserver.payroll->stock-database",
                  _live_query(clients, sql_target,
                              f"SELECT COUNT(*) FROM [{STOCK_TDS_DB}].SalesLT.Product",
                              check=False),
                  "not able to access")
    return results


# ---------------------------------------------------------------- cleanup ---

def _drop_mysql_lab(clients: LiveClients, credentials: dict) -> None:
    for db_name in MYSQL_DATABASES.values():
        if _mysql_db_exists(clients, db_name):
            if not _mysql_db_owned(clients, db_name):
                raise LabError(f"refusing to drop unowned MySQL database {db_name}")
            clients.mysql(f"DROP DATABASE `{db_name}`;")
    for key in ("mysqlPeople", "mysqlPeriod", "mysqlPeopleB", "mysqlPeopleEmpty"):
        user = credentials["roles"][key]["user"]
        clients.mysql(f"DROP USER IF EXISTS '{user}'@'%';")


def _drop_sqlserver_lab(clients: LiveClients, credentials: dict) -> None:
    for key, db_name in SQLSERVER_DATABASES.items():
        if _tds_db_exists(clients, db_name):
            if not _tds_db_owned(clients, db_name):
                raise LabError(f"refusing to drop unowned SQL Server database {db_name}")
            clients.sqlcmd(
                "ALTER DATABASE [" + db_name + "] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;",
                database="master")
            clients.sqlcmd(f"DROP DATABASE [{db_name}];", database="master")
    for role_key in ("sqlserverPayroll", "sqlserverPayrollB", "sqlserverPayrollNeg"):
        user = credentials["roles"][role_key]["user"]
        clients.sqlcmd(f"IF SUSER_ID(N'{user}') IS NOT NULL DROP LOGIN [{user}];", database="master")


def _drop_pg_lab(clients: LiveClients, server: str, database_map: dict,
                 role_keys: list[str], credentials: dict) -> None:
    for db_key, (db_name, _tables) in database_map.items():
        exists = _pg_db_exists(clients, db_name, server)
        if exists:
            if not _pg_db_owned(clients, db_name, server):
                raise LabError(f"refusing to drop unowned PostgreSQL database {db_name}")
            _pg_run(clients, server,
                    f"SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '{db_name}' AND pid <> pg_backend_pid();",
                    "postgres", check=False)
            _pg_run(clients, server, f'DROP DATABASE "{db_name}"', "postgres")
    seen = set()
    for key in role_keys:
        user = credentials["roles"][key]["user"]
        if user in seen:
            continue
        seen.add(user)
        proc = _pg_run(clients, server,
                       f"SELECT 1 FROM pg_roles WHERE rolname = '{user}'", "postgres", check=False)
        if proc.returncode == 0 and proc.stdout.decode().strip() == "1":
            _pg_run(clients, server, f'DROP ROLE "{user}"', "postgres")


def command_cleanup(state_dir: Path, docker_bin: str = "docker",
                    keep_state: bool = False, remove_state: bool = True) -> dict:
    docker = Docker()
    docker.binary = docker_bin
    cred_path = credentials_path(state_dir)
    actions = []
    errors = []
    creds = None
    if cred_path.exists():
        creds = load_credentials(state_dir)
    if creds is not None:
        clients = LiveClients(docker, creds)
        try:
            _drop_mysql_lab(clients, creds)
            actions.append("dropped mysql lab objects")
        except Exception as error:  # noqa: BLE001
            message = f"mysql cleanup error: {sanitize(str(error))}"
            actions.append(message)
            errors.append(message)
        try:
            _drop_sqlserver_lab(clients, creds)
            actions.append("dropped sqlserver lab objects")
        except Exception as error:  # noqa: BLE001
            message = f"sqlserver cleanup error: {sanitize(str(error))}"
            actions.append(message)
            errors.append(message)
        try:
            _drop_pg_lab(clients, "A", PG_A_DATABASES,
                         ["pgAssign", "pgAssignMissing", "pgAssignDuplicate", "pgAssignInvalid",
                          "pgCollisionA", "pgAltAssign", "pgAltCenter", "pgAltSharedAssign",
                          "pgAltSharedCenter"], creds)
            actions.append("dropped postgres A lab objects")
        except Exception as error:  # noqa: BLE001
            message = f"postgres A cleanup error: {sanitize(str(error))}"
            actions.append(message)
            errors.append(message)
        try:
            _drop_pg_lab(clients, "B", PG_B_DATABASES,
                         ["pgCenter", "pgBudget", "pgCenterEmpty", "pgCollisionB"], creds)
            actions.append("dropped postgres B lab objects")
        except Exception as error:  # noqa: BLE001
            message = f"postgres B cleanup error: {sanitize(str(error))}"
            actions.append(message)
            errors.append(message)
    # Owned second PostgreSQL container and volume.
    label = "{{index .Config.Labels \"mad.lab.owner\"}}"
    owner = docker.inspect("container", LAB_PG_CONTAINER, label)
    if owner == LAB_OWNER:
        proc = docker.run(["rm", "-f", LAB_PG_CONTAINER], check=False)
        if proc.returncode == 0:
            actions.append("removed owned lab PostgreSQL container")
        else:
            message = "could not remove owned lab PostgreSQL container: " + sanitize(
                proc.stderr.decode("utf-8", "replace")[:300])
            actions.append(message)
            errors.append(message)
    elif owner is not None:
        message = "refused to remove container not owned by the lab"
        actions.append(message)
        errors.append(message)
    vowner = docker.inspect("volume", LAB_PG_VOLUME,
                            "{{index .Labels \"mad.lab.owner\"}}")
    if vowner == LAB_OWNER:
        proc = docker.run(["volume", "rm", LAB_PG_VOLUME], check=False)
        if proc.returncode == 0:
            actions.append("removed owned lab PostgreSQL volume")
        else:
            message = "could not remove owned lab PostgreSQL volume: " + sanitize(
                proc.stderr.decode("utf-8", "replace")[:300])
            actions.append(message)
            errors.append(message)
    elif vowner is not None:
        message = "refused to remove volume not owned by the lab"
        actions.append(message)
        errors.append(message)
    if remove_state and not keep_state:
        if errors:
            actions.append("kept local credentials state because cleanup did not complete")
        elif cred_path.exists():
            cred_path.unlink()
            actions.append("removed local credentials state")
    return {"ok": not errors, "actions": actions, "errors": errors}


# ------------------------------------------------------------------ status ---

def command_status(state_dir: Path, docker_bin: str = "docker") -> dict:
    docker = Docker()
    docker.binary = docker_bin
    cred_path = credentials_path(state_dir)
    status = {"statePresent": cred_path.exists()}
    if cred_path.exists():
        creds = load_credentials(state_dir)
        status["scale"] = creds.get("scale")
        status["postgresBPort"] = creds.get("postgresB", {}).get("port")
    label = "{{index .Config.Labels \"mad.lab.owner\"}}"
    status["labPostgresContainer"] = {
        "exists": docker.inspect("container", LAB_PG_CONTAINER, "{{.Id}}") is not None,
        "owner": docker.inspect("container", LAB_PG_CONTAINER, label),
        "status": docker.inspect("container", LAB_PG_CONTAINER, "{{.State.Status}}"),
    }
    status["labPostgresVolume"] = {
        "exists": docker.inspect("volume", LAB_PG_VOLUME, "{{.Name}}") is not None,
        "owner": docker.inspect("volume", LAB_PG_VOLUME, label),
    }
    for name in ("mad-mysql", "mad-mssql", "mad-postgres"):
        status[name] = docker.inspect("container", name, "{{.State.Status}}")
    return status


def command_credentials(state_dir: Path, show_secrets: bool = False) -> dict:
    credentials = load_credentials(state_dir)
    targets = build_targets(credentials, credentials.get("scale"))
    output = {}
    for name, target in targets.items():
        item = {
            "driver": target["driver"],
            "host": target["host"],
            "port": target["port"],
            "database": target["database"],
            "table": target["table"],
            "username": target["username"],
        }
        if show_secrets:
            item["password"] = target["password"]
        output[name] = item
    return {"scale": credentials.get("scale"), "targets": output,
            "secretsShown": bool(show_secrets)}


# -------------------------------------------------------------------- main ---

def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Payroll lab live infrastructure")
    parser.add_argument("command", choices=["up", "seed", "verify", "cleanup", "status", "credentials"])
    parser.add_argument("--state", default=str(default_state()))
    parser.add_argument("--scale", choices=sorted(recipe.SCALES), default=None)
    parser.add_argument("--docker", default=os.environ.get("MAD_PAYROLL_DOCKER", "docker"))
    parser.add_argument("--skip-generate", action="store_true")
    parser.add_argument("--show-secrets", action="store_true")
    parser.add_argument("--keep-state", action="store_true")
    args = parser.parse_args(argv)
    state_dir = Path(args.state).resolve()
    try:
        if args.command == "up":
            result = command_up(state_dir, docker_bin=args.docker)
        elif args.command == "seed":
            if not args.scale:
                raise LabError("seed needs --scale small|large")
            result = seed(state_dir, args.scale, docker_bin=args.docker,
                          skip_generate=args.skip_generate)
        elif args.command == "verify":
            credentials = load_credentials(state_dir)
            scale = args.scale or credentials.get("scale")
            if not scale:
                raise LabError("verify needs --scale or a seeded state")
            result = verify(state_dir, scale, docker_bin=args.docker)
        elif args.command == "cleanup":
            result = command_cleanup(state_dir, docker_bin=args.docker,
                                     keep_state=args.keep_state)
        elif args.command == "status":
            result = command_status(state_dir, docker_bin=args.docker)
        else:
            result = command_credentials(state_dir, show_secrets=args.show_secrets)
        print(json.dumps(result, indent="\t", sort_keys=True))
        if isinstance(result, dict) and result.get("ok") is False:
            return 1
        return 0
    except LabError as error:
        print(f"error: {sanitize(str(error))}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
