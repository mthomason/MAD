# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Opt-in payroll performance and resource baselines.

Measures the all-SQLite flagship workloads at employee/posting scales from
1,000 rows through 300,024 employees / 500,000 postings (with an optional
1,000,000 posting stretch).  Each scale compares the composed flagship report,
an ordinary single-query report over the same postings input, result
inspection (first/middle/last pages), full CSV and PDF exports, and standalone
MADQL nested-SELECT and WITH programs on the same SQLite fixtures.  Reports
record a top-level `provenance` object (mode, status, mismatch/deviations,
repository/executable/embedded identities, build-recorded MAD framework
digests and per-framework paths/SHA-256/mtimes), source revision, binary
SHA-256 and `mad version --json`, build configuration, hardware/platform, row
counts, cold/warm wall time, peak RSS (`/usr/bin/time -l` on macOS, `-v` on
Linux), temporary storage, output hashes and correctness checks.

Provenance policy:
    --provenance strict (default) refuses mismatched, dirty, mismatched-embedded
        or stale/missing-framework-evidence builds before benchmarking, exits
        non-zero, and writes no report file.
    --provenance dev (or --allow-dirty-build) permits intentionally benchmarking
        uncommitted work, labels the report `development-build` (or
        `provenance-mismatch` if identities disagree), sets releaseEligible
        false and prints the mismatch/deviation banner prominently.

Usage:
    python3 TestDatabase/payroll/lib/payroll_bench.py run --scale 1k
    python3 TestDatabase/payroll/lib/payroll_bench.py run --scale 1k \
        --provenance dev --expected-commit "$(git rev-parse HEAD)"
    python3 TestDatabase/payroll/lib/payroll_bench.py madql --scale large \
        --madql-budget-mode both
    python3 TestDatabase/payroll/lib/payroll_bench.py selfcheck
    python3 TestDatabase/payroll/lib/payroll_bench.py selftest

Large fixtures are generated under the lab state directory and are never
committed.  Large scales remain opt-in via --scale.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import platform
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import payroll_generate as generate  # noqa: E402
import payroll_live as live  # noqa: E402
import payroll_provenance as provenance_check  # noqa: E402
import payroll_recipe as recipe  # noqa: E402
import payroll_samples as samples  # noqa: E402

BENCH_SCALES = {
    "1k": {"employees": 1000, "postings": 1000, "source": "small"},
    "10k": {"employees": 10000, "postings": 10000},
    "100k": {"employees": 100000, "postings": 100000},
    "large": {"employees": 300024, "postings": 500000},
    "1m": {"employees": 300024, "postings": 1000000},
}

EXPLICIT_MADQL_BUDGETS = {
    "timeoutMs": 600000,
    "maxRows": 2000000,
    "maxBytes": 1024 * 1024 * 1024,
    "maxTempBytes": 2 * 1024 * 1024 * 1024,
}
MADQL_PROGRAMS = {
    "nested": "flagship-nested.madql",
    "with": "flagship-with.madql",
    "direct": "flagship-direct.madql",
}
BENCH_REPORT_LEGACY_KEYS = [
    "ok", "requested", "machine", "scales", "verifiedAt",
]
BENCH_SCALE_LEGACY_KEYS = [
    "scale", "employees", "postings", "fixture", "coldRefresh", "cache",
    "warmRefresh", "stages", "firstPageRead", "lastPageRead", "csvExport",
    "pdfExport", "elapsedSeconds", "cleanup",
]


class BenchError(RuntimeError):
    pass


def _cli_env() -> dict:
    env = os.environ.copy()
    env.setdefault("MAD_CLI_MESSAGES", str(live.repo_root() / "CLI" / "Resources" / "Messages.json"))
    return env


def _hash_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def _directory_usage(directory: Path) -> tuple[int, int, list[str]]:
    total = 0
    files = 0
    names = []
    if not directory.exists():
        return 0, 0, names
    for root, _dirs, filenames in os.walk(directory):
        for name in filenames:
            path = Path(root) / name
            try:
                stat = path.stat()
            except OSError:
                continue
            total += stat.st_size
            files += 1
            names.append(str(path.relative_to(directory)))
    return total, files, sorted(names)


def _system_temp_usage(root: Path, baseline: set[str]) -> tuple[int, int, list[str]]:
    total = 0
    files = 0
    entries = []
    if not root.exists():
        return 0, 0, entries
    try:
        children = list(root.iterdir())
    except OSError:
        return 0, 0, entries
    for child in children:
        if child.name in baseline or not child.name.startswith("mad"):
            continue
        if child.is_dir():
            size, count, names = _directory_usage(child)
            total += size
            files += count
            entries.append(child.name)
        else:
            try:
                size = child.stat().st_size
            except OSError:
                continue
            total += size
            files += 1
            entries.append(child.name)
    return total, files, sorted(entries)


def _time_command(command: list[str], env: dict | None = None, timeout: float = 600,
                  monitor_temp: bool = False):
    time_binary = "/usr/bin/time"
    if os.path.exists(time_binary) and platform.system() == "Darwin":
        wrapper = [time_binary, "-l"] + command
    elif os.path.exists(time_binary) and platform.system() == "Linux":
        wrapper = [time_binary, "-v"] + command
    else:
        # No GNU/BSD time available: keep wall-clock timing and report RSS as
        # unavailable rather than failing the whole benchmark.
        wrapper = command
    run_env = dict(env or os.environ)
    temp_root = None
    monitor_thread = None
    stop_monitor = threading.Event()
    peak = {"bytes": 0, "files": 0}
    isolated_peak = {"bytes": 0, "files": 0}
    system_peak = {"bytes": 0, "files": 0}
    system_temp_root = Path(tempfile.gettempdir())
    system_temp_baseline: set[str] = set()
    observed_names: set[str] = set()
    if monitor_temp:
        temp_root = Path(tempfile.mkdtemp(prefix="mad-bench-tmp-"))
        os.chmod(temp_root, 0o700)
        run_env["TMPDIR"] = str(temp_root)
        run_env.setdefault("TMP", str(temp_root))
        run_env.setdefault("TEMP", str(temp_root))
        try:
            system_temp_baseline = {entry.name for entry in system_temp_root.iterdir()}
        except OSError:
            system_temp_baseline = set()

        def poll():
            while not stop_monitor.is_set():
                total, files, _names = _directory_usage(temp_root)
                sys_total, sys_files, sys_names = _system_temp_usage(
                    system_temp_root, system_temp_baseline)
                observed_names.update(sys_names)
                if total > isolated_peak["bytes"]:
                    isolated_peak["bytes"] = total
                if files > isolated_peak["files"]:
                    isolated_peak["files"] = files
                if sys_total > system_peak["bytes"]:
                    system_peak["bytes"] = sys_total
                if sys_files > system_peak["files"]:
                    system_peak["files"] = sys_files
                combined = total + sys_total
                combined_files = files + sys_files
                if combined > peak["bytes"]:
                    peak["bytes"] = combined
                if combined_files > peak["files"]:
                    peak["files"] = combined_files
                stop_monitor.wait(0.002)

        monitor_thread = threading.Thread(target=poll, daemon=True)
        monitor_thread.start()
    started = time.time()
    timed_out = False
    exit_code = None
    stdout = ""
    stderr = ""
    try:
        proc = subprocess.run(wrapper, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, env=run_env, timeout=timeout)
        exit_code = proc.returncode
        stdout = proc.stdout
        stderr = proc.stderr
    except subprocess.TimeoutExpired as exc:
        timed_out = True
        stdout = exc.stdout.decode("utf-8", "replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        stderr = exc.stderr.decode("utf-8", "replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
    finally:
        wall = time.time() - started
        if monitor_thread is not None:
            stop_monitor.set()
            monitor_thread.join(timeout=2)
    real = None
    rss = None
    user_seconds = None
    sys_seconds = None
    for line in (stderr or "").splitlines():
        match = re.search(r"([\d.]+)\s+real\b", line)
        if match:
            real = float(match.group(1))
        match = re.search(r"(\d+)\s+maximum resident set size", line)
        if match:
            rss = int(match.group(1))
        match = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", line)
        if match:
            rss = int(match.group(1)) * 1024
        match = re.search(r"([\d.]+)\s+user\b", line)
        if match and user_seconds is None:
            user_seconds = float(match.group(1))
        match = re.search(r"([\d.]+)\s+sys\b", line)
        if match and sys_seconds is None:
            sys_seconds = float(match.group(1))
        match = re.search(r"User time \(seconds\):\s*([\d.]+)", line)
        if match:
            user_seconds = float(match.group(1))
        match = re.search(r"System time \(seconds\):\s*([\d.]+)", line)
        if match:
            sys_seconds = float(match.group(1))
    result = {
        "exitCode": exit_code,
        "wallSeconds": round(wall, 3),
        "timeRealSeconds": real,
        "peakRssBytes": rss,
        "stdout": stdout,
        "stderr": live.sanitize(stderr),
    }
    if user_seconds is not None:
        result["userSeconds"] = user_seconds
    if sys_seconds is not None:
        result["sysSeconds"] = sys_seconds
    if timed_out:
        result.update({"timedOut": True, "timeoutSeconds": timeout})
    if temp_root is not None:
        leftover_bytes, leftover_files, leftover_names = _directory_usage(temp_root)
        sys_left_bytes, sys_left_files, sys_left_names = _system_temp_usage(
            system_temp_root, system_temp_baseline)
        all_left_names = sorted(set(leftover_names) | set(sys_left_names))
        result["temporaryStorage"] = {
            "peakBytes": peak["bytes"],
            "peakFiles": peak["files"],
            "leftoverBytes": leftover_bytes + sys_left_bytes,
            "leftoverFiles": leftover_files + sys_left_files,
            "leftoverEntries": all_left_names[:50],
            "isolatedTempRoot": {
                "peakBytes": isolated_peak["bytes"],
                "peakFiles": isolated_peak["files"],
                "leftoverBytes": leftover_bytes,
                "leftoverFiles": leftover_files,
                "leftoverEntries": leftover_names[:50],
            },
            "systemTempObservation": {
                "peakBytes": system_peak["bytes"],
                "peakFiles": system_peak["files"],
                "observedNewEntries": sorted(observed_names)[:50],
                "leftoverBytes": sys_left_bytes,
                "leftoverFiles": sys_left_files,
                "leftoverEntries": sys_left_names[:50],
                "attribution": ("shared system temp; on macOS NSTemporaryDirectory ignores "
                                "TMPDIR and newly observed mad* entries may include concurrent "
                                "processes"),
            },
            "scope": "isolated TMPDIR + newly created mad* entries in system temp directory",
            "cleaned": leftover_files == 0 and leftover_bytes == 0,
        }
        shutil.rmtree(temp_root, ignore_errors=True)
    return result


def _run_cli_json(cli: str, args: list[str], timeout: float = 600,
                  monitor_temp: bool = False, extra_env: dict | None = None):
    env = _cli_env()
    if extra_env:
        env.update(extra_env)
    result = _time_command([cli] + args, env=env, timeout=timeout,
                           monitor_temp=monitor_temp)
    parsed = None
    try:
        parsed = json.loads(result.get("stdout") or "")
    except Exception:  # noqa: BLE001
        pass
    result["json"] = parsed
    return result


def _cache_stats(doc: Path, cli: str) -> dict:
    inspect = _run_cli_json(cli, ["inspect", str(doc), "--json"])
    cache_path = ((inspect.get("json") or {}).get("cache") or {}).get("path")
    if not cache_path:
        return {"path": None, "bytes": 0, "files": 0}
    directory = Path(cache_path).parent
    total = 0
    files = 0
    leftovers = []
    if directory.exists():
        for entry in directory.rglob("*"):
            if entry.is_file():
                files += 1
                total += entry.stat().st_size
                if "composer" in entry.name or entry.name.endswith(".tmp"):
                    leftovers.append(entry.name)
    return {"bytes": total, "files": files, "leftoverScratch": leftovers,
            "directory": str(directory)}


def _hardware_info() -> dict:
    info = {
        "system": platform.system(),
        "release": platform.release(),
        "version": platform.version(),
        "architecture": platform.machine(),
        "processor": platform.processor(),
        "cpuCount": os.cpu_count(),
    }
    if platform.system() == "Darwin":
        for key, field in (("hw.model", "model"), ("machdep.cpu.brand_string", "cpuBrand"),
                           ("hw.memsize", "memoryBytes"), ("hw.ncpu", "logicalCpuCount")):
            try:
                value = subprocess.run(["sysctl", "-n", key], capture_output=True,
                                       text=True, timeout=5).stdout.strip()
                info[field] = int(value) if field in ("memoryBytes", "logicalCpuCount") else value
            except Exception:  # noqa: BLE001
                pass
    elif platform.system() == "Linux":
        try:
            with open("/proc/cpuinfo", "r", encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    if line.lower().startswith("model name"):
                        info["cpuBrand"] = line.split(":", 1)[1].strip()
                        break
            with open("/proc/meminfo", "r", encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    if line.startswith("MemTotal:"):
                        info["memoryBytes"] = int(line.split()[1]) * 1024
                        break
        except Exception:  # noqa: BLE001
            pass
    return info


def _collect_bench_provenance(repo: Path, cli: str, mode: str,
                              expected_commit: str | None,
                              configuration_hint: str | None) -> dict:
    return provenance_check.collect_provenance(
        repo, cli, mode=mode, expected_commit=expected_commit,
        configuration_hint=configuration_hint, env=_cli_env())


def _print_provenance(provenance: dict, phase: str) -> None:
    print(provenance_check.format_provenance_banner(provenance, phase), flush=True)


def _enforce_provenance(provenance: dict, stage: str = "pre-run") -> None:
    try:
        provenance_check.enforce_provenance(provenance, stage=stage)
    except provenance_check.ProvenanceError as error:
        raise BenchError(str(error)) from error


def _machine_info(cli: str, docker: str, provenance: dict | None = None,
                  configuration_hint: str | None = None) -> dict:
    repo = live.repo_root()
    if provenance is None:
        provenance = _collect_bench_provenance(repo, cli, "dev", None, configuration_hint)
    version_json = ((provenance.get("embedded") or {}).get("versionJson") or {})
    repo_state = provenance.get("repository") or {}
    executable = provenance.get("executable") or {}
    embedded = provenance.get("embedded") or {}
    build_info = embedded.get("buildInfo")
    build_info_path = embedded.get("buildInfoPath") if embedded.get("buildInfoExists") else None
    binary = {
        "path": executable.get("path"),
        "resolvedPath": executable.get("resolvedPath"),
        "exists": executable.get("exists"),
        "sha256": executable.get("sha256"),
        "bytes": executable.get("bytes"),
        "mtimeEpoch": executable.get("mtimeEpoch"),
        "mtimeIso": executable.get("mtimeIso"),
        "fileType": executable.get("fileType"),
        "versionJson": version_json,
        "buildInfoPath": build_info_path,
        "buildInfo": build_info,
    }
    info = {
        "platform": platform.platform(),
        "machine": platform.machine(),
        "processor": platform.processor(),
        "python": platform.python_version(),
        "cpuCount": os.cpu_count(),
        "gitCommit": repo_state.get("commit"),
        "gitBranch": repo_state.get("branch"),
        "sourceRevision": {
            "repositoryCommit": repo_state.get("commit"),
            "repositoryBranch": repo_state.get("branch"),
            "repositoryDescribe": repo_state.get("describe"),
            "repositoryDirty": repo_state.get("dirty"),
            "repositoryDirtyEntryCount": repo_state.get("dirtyEntryCount"),
            "binarySourceCommit": version_json.get("sourceCommit"),
            "binarySourceDirty": version_json.get("sourceDirty"),
            "engineVersion": version_json.get("engineVersion"),
            "engineRevision": version_json.get("engineRevision"),
            "expectedCommit": provenance.get("expectedCommit"),
            "embeddedCommit": embedded.get("sourceCommit"),
            "embeddedDirty": embedded.get("sourceDirty"),
            "provenanceStatus": provenance.get("status"),
        },
        "hardware": _hardware_info(),
        "binary": binary,
        "frameworks": (provenance.get("frameworks") or {}).get("frameworks"),
        "frameworkDirectory": (provenance.get("frameworks") or {}).get("directory"),
    }
    try:
        sw = subprocess.run(["sw_vers"], capture_output=True, text=True)
        info["os"] = {line.split(":")[0].strip(): line.split(":", 1)[1].strip()
                      for line in sw.stdout.splitlines() if ":" in line}
    except Exception:  # noqa: BLE001
        pass
    info["madVersion"] = version_json
    build_configuration = provenance.get("buildConfiguration") or {}
    info["buildConfiguration"] = {
        "cliPath": binary.get("resolvedPath") or binary.get("path"),
        "buildInfoPath": build_info_path,
        "buildInfo": build_info,
        "binaryFileType": binary.get("fileType"),
        "platformTarget": info["hardware"].get("architecture"),
        "configurationHint": build_configuration.get(
            "configurationHint",
            os.environ.get("MAD_PAYROLL_BUILD_CONFIG", "Mac/build.sh --cli (-O2 release)")),
        "configurationHintSource": build_configuration.get("configurationHintSource"),
        "buildDate": build_configuration.get("buildDate"),
        "buildNumber": build_configuration.get("buildNumber"),
        "engineVersion": build_configuration.get("engineVersion"),
        "engineRevision": build_configuration.get("engineRevision"),
        "appVersion": build_configuration.get("appVersion"),
        "platformTargetRecorded": build_configuration.get("platformTarget"),
    }
    # Driver/server versions: read-only, no secrets in argv.
    def docker_text(args, env_extra=None):
        env = os.environ.copy()
        if env_extra:
            env.update(env_extra)
        try:
            proc = subprocess.run([docker] + args, capture_output=True, text=True, env=env, timeout=15)
            return live.sanitize((proc.stdout or proc.stderr).strip().splitlines()[0] if
                                 (proc.stdout or proc.stderr).strip() else "")
        except Exception:  # noqa: BLE001
            return None
    info["docker"] = {
        "mysql": docker_text(["inspect", "--format", "{{.Config.Image}}", "mad-mysql"]),
        "postgres": docker_text(["inspect", "--format", "{{.Config.Image}}", "mad-postgres"]),
        "postgresB": docker_text(["inspect", "--format", "{{.Config.Image}}", "mad-payroll-pg-b"]),
        "sqlserver": docker_text(["inspect", "--format", "{{.Config.Image}}", "mad-mssql"]),
    }
    return info


def _ensure_full_employees(state_dir: Path, docker: str):
    return recipe.full_employees(state_dir, docker_bin=docker)


def _fixture_for_scale(state_dir: Path, name: str, cfg: dict, docker: str) -> tuple[Path, dict]:
    fixture_dir = state_dir / "bench" / "fixtures" / name
    marker = fixture_dir / "fixture.json"
    if marker.exists():
        data = json.loads(marker.read_text(encoding="utf-8"))
        if data.get("employees") == cfg["employees"] and data.get("postings") == cfg["postings"]:
            return fixture_dir / "base", data
    employees = recipe.small_employees() if cfg.get("source") == "small" else None
    if employees is None:
        full = _ensure_full_employees(state_dir, docker)
        employees = full[:cfg["employees"]]
    scale_key = f"bench-{name}"
    recipe.SCALES[scale_key] = {"postings": cfg["postings"], "employees": cfg["employees"]}
    base_dir = fixture_dir / "base"
    base_dir.mkdir(parents=True, exist_ok=True)
    started = time.time()
    counts = {}
    counts["postings"] = generate.write_postings(base_dir / "postings.sqlite3", scale_key, employees, "base")
    emp_count, period_count = generate.write_employees(base_dir / "employees.sqlite3", scale_key, employees, "base")
    counts["employees"] = emp_count
    counts["periods"] = period_count
    counts["assignments"] = generate.write_assignments(base_dir / "assignments.sqlite3", scale_key, employees, "base")
    center_count, budget_count = generate.write_centers(base_dir / "centers.sqlite3", scale_key, employees, "base")
    counts["centers"] = center_count
    counts["budgets"] = budget_count
    info = {
        "scale": name, "employees": cfg["employees"], "postings": cfg["postings"],
        "counts": counts, "fixtureSeconds": round(time.time() - started, 3),
        "bytes": {f.name: f.stat().st_size for f in base_dir.iterdir() if f.is_file()},
    }
    marker.write_text(json.dumps(info, indent="\t") + "\n", encoding="utf-8")
    return base_dir, info


def _build_doc(state_dir: Path, name: str, fixture_base: Path, docker: str) -> Path:
    tool = live.repo_root() / "TestDatabase" / "payroll" / "build" / "mad-payroll-sample-maker"
    if not tool.exists():
        raise BenchError("sample maker missing; run TestDatabase/payroll/build-tools.sh maker")
    doc_dir = state_dir / "bench" / "docs" / name
    doc_dir.mkdir(parents=True, exist_ok=True)
    config_path = state_dir / "bench" / "docs" / f"config-{name}.json"
    sources = {}
    for key, target in (("postings", "payroll-postings.sqlite3"),
                        ("employees", "payroll-employees.sqlite3"),
                        ("assignments", "payroll-assignments.sqlite3"),
                        ("centers", "payroll-centers.sqlite3")):
        source = fixture_base / f"{key}.sqlite3"
        target_path = doc_dir / target
        if not target_path.exists() or target_path.stat().st_mtime < source.stat().st_mtime:
            shutil.copyfile(source, target_path)
        sources[key] = {"driver": "sqlite3", "file": str(target_path.resolve())}
    sources["periods"] = {"driver": "sqlite3", "file": sources["employees"]["file"]}
    sources["budgets"] = {"driver": "sqlite3", "file": sources["centers"]["file"]}
    config = {"mode": "sqlite", "scale": name, "variant": "base", "sources": sources}
    config_path.parent.mkdir(parents=True, exist_ok=True)
    config_path.write_text(json.dumps(config, indent="\t") + "\n", encoding="utf-8")
    os.chmod(config_path, 0o600)
    doc = doc_dir / "Payroll Allocation by Region.mad"
    if not doc.exists():
        proc = subprocess.run([str(tool), str(doc_dir), str(config_path), "flagship", "base"],
                              capture_output=True, text=True)
        if proc.returncode != 0:
            raise BenchError("sample maker failed for bench scale: "
                             + live.sanitize(proc.stderr or proc.stdout)[:400])
    config_path.unlink(missing_ok=True)
    return doc


def _copy_doc_dir(source_dir: Path, destination: Path) -> Path:
    destination.mkdir(parents=True, exist_ok=True)
    for entry in source_dir.iterdir():
        if not entry.is_file():
            continue
        target = destination / entry.name
        if entry.suffix in (".sqlite3",):
            if not target.exists():
                os.link(entry, target)
        else:
            shutil.copyfile(entry, target)
    return destination / "Payroll Allocation by Region.mad"


def _build_ordinary_doc(state_dir: Path, name: str, fixture_base: Path, docker: str) -> Path:
    tool = live.repo_root() / "TestDatabase" / "payroll" / "build" / "mad-payroll-sample-maker"
    if not tool.exists():
        raise BenchError("sample maker missing; run TestDatabase/payroll/build-tools.sh maker")
    doc_dir = state_dir / "bench" / "docs" / name
    doc_dir.mkdir(parents=True, exist_ok=True)
    source = fixture_base / "postings.sqlite3"
    target_path = doc_dir / "payroll-postings.sqlite3"
    if not target_path.exists() or target_path.stat().st_mtime < source.stat().st_mtime:
        shutil.copyfile(source, target_path)
    doc = doc_dir / "Payroll Postings.mad"
    if doc.exists():
        return doc
    config_path = state_dir / "bench" / "docs" / f"config-ordinary-{name}.json"
    config = {
        "mode": "sqlite",
        "scale": name,
        "variant": "base",
        "source": {"driver": "sqlite3", "file": str(target_path.resolve())},
        "table": "PayrollPostings",
        "fields": ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount"],
        "outputName": "Payroll Postings.mad",
        "queryName": "PayrollPostings",
        "title": "Payroll Postings",
        "subtitle": "Ordinary single-query baseline",
    }
    config_path.parent.mkdir(parents=True, exist_ok=True)
    config_path.write_text(json.dumps(config, indent="\t") + "\n", encoding="utf-8")
    os.chmod(config_path, 0o600)
    try:
        proc = subprocess.run([str(tool), str(doc_dir), str(config_path), "single", "base"],
                              capture_output=True, text=True)
        if proc.returncode != 0 or not doc.exists():
            raise BenchError("sample maker failed for ordinary bench document: "
                             + live.sanitize(proc.stderr or proc.stdout)[:400])
    finally:
        config_path.unlink(missing_ok=True)
    return doc


def _fixture_expected(fixture_base: Path) -> dict:
    connection = sqlite3.connect(":memory:")
    try:
        for alias, filename in (("payroll", "postings.sqlite3"),
                                ("employees", "employees.sqlite3"),
                                ("assignments", "assignments.sqlite3"),
                                ("centers", "centers.sqlite3")):
            connection.execute(f"ATTACH DATABASE ? AS {alias}",
                               (str((fixture_base / filename).resolve()),))
        postings_rows, postings_cents = connection.execute(
            "SELECT COUNT(*), COALESCE(SUM(GrossCents), 0) FROM payroll.PayrollPostings"
        ).fetchone()
        composed_rows, composed_cents = connection.execute("""
SELECT COUNT(*), COALESCE(SUM(p.GrossCents), 0)
FROM payroll.PayrollPostings AS p
LEFT OUTER JOIN employees.EmployeeDirectory AS e ON p.EmployeeId = e.EmployeeId
LEFT OUTER JOIN assignments.EmployeeAssignment AS a ON e.EmployeeId = a.EmployeeId
LEFT OUTER JOIN centers.CostCenter AS c ON a.CostCenterId = c.CostCenterId
""").fetchone()
        return {
            "postingsRowCount": int(postings_rows),
            "postingsGrossCents": int(postings_cents),
            "composedRowCount": int(composed_rows),
            "composedGrossCents": int(composed_cents),
        }
    finally:
        connection.close()


def _normalize_csv_column(name: str) -> str:
    value = (name or "").strip()
    if "." in value:
        value = value.rsplit(".", 1)[-1]
    value = value.strip().strip('"').strip("'")
    return re.sub(r"[^a-z0-9]+", "", value.lower())


def _csv_file_stats(path: Path, gross_column: str = "GrossCents") -> dict:
    if not path.exists():
        raise BenchError(f"CSV output missing: {path}")
    digest = _hash_file(path)
    size = path.stat().st_size
    with open(path, "r", encoding="utf-8", newline="") as handle:
        reader = csv.reader(handle)
        try:
            header = next(reader)
        except StopIteration as error:
            raise BenchError(f"CSV output is empty: {path}") from error
        normalized = [_normalize_csv_column(item) for item in header]
        wanted = _normalize_csv_column(gross_column)
        index = next((i for i, item in enumerate(normalized) if item == wanted), None)
        if index is None:
            index = next((i for i, item in enumerate(normalized) if wanted in item), None)
        if index is None:
            raise BenchError(f"CSV {path.name} has no {gross_column} column: {header}")
        rows = 0
        gross = 0
        nulls = 0
        first_row = None
        last_row = None
        for row in reader:
            rows += 1
            if first_row is None:
                first_row = row
            last_row = row
            value = row[index] if index < len(row) else ""
            if value is None or value.strip() == "":
                nulls += 1
            else:
                try:
                    gross += int(value.strip())
                except ValueError as error:
                    raise BenchError(
                        f"CSV {path.name} row {rows} has non-integer {gross_column}: {value!r}") from error
    return {
        "bytes": size,
        "sha256": digest,
        "rowCount": rows,
        "grossCents": gross,
        "nullGrossValues": nulls,
        "grossColumn": header[index] if index < len(header) else None,
        "header": header,
        "firstRow": first_row,
        "lastRow": last_row,
    }


def _madql_bindings(fixture_base: Path, work_dir: Path) -> Path:
    work_dir.mkdir(parents=True, exist_ok=True)
    sources = {
        "payroll": {"driver": "sqlite3", "file": str((fixture_base / "postings.sqlite3").resolve())},
        "employees": {"driver": "sqlite3", "file": str((fixture_base / "employees.sqlite3").resolve())},
        "periods": {"driver": "sqlite3", "file": str((fixture_base / "employees.sqlite3").resolve())},
        "assignments": {"driver": "sqlite3", "file": str((fixture_base / "assignments.sqlite3").resolve())},
        "centers": {"driver": "sqlite3", "file": str((fixture_base / "centers.sqlite3").resolve())},
        "budgets": {"driver": "sqlite3", "file": str((fixture_base / "centers.sqlite3").resolve())},
    }
    path = work_dir / "bindings.json"
    path.write_text(json.dumps(sources, indent="\t", sort_keys=True) + "\n", encoding="utf-8")
    os.chmod(path, 0o600)
    return path


def _madql_budget_plans(args) -> list[dict]:
    explicit = dict(EXPLICIT_MADQL_BUDGETS)
    overridden = False
    for attr, key in (("madql_timeout_ms", "timeoutMs"), ("madql_max_rows", "maxRows"),
                      ("madql_max_bytes", "maxBytes"), ("madql_max_temp_bytes", "maxTempBytes")):
        value = getattr(args, attr, None)
        if value is not None:
            explicit[key] = int(value)
            overridden = True
    flags = [
        "--timeout-ms", str(explicit["timeoutMs"]),
        "--max-rows", str(explicit["maxRows"]),
        "--max-bytes", str(explicit["maxBytes"]),
        "--max-temp-bytes", str(explicit["maxTempBytes"]),
    ]
    mode = getattr(args, "madql_budget_mode", "default")
    if mode == "both":
        return [
            {"mode": "default", "explicitFlags": [], "budgets": None},
            {"mode": "explicit", "explicitFlags": flags, "budgets": explicit},
        ]
    if mode == "explicit" or overridden:
        return [{"mode": "explicit", "explicitFlags": flags, "budgets": explicit}]
    return [{"mode": "default", "explicitFlags": [], "budgets": None}]


def _madql_program_selection(value: str) -> list[str]:
    names = [item.strip().lower() for item in (value or "nested,with").split(",") if item.strip()]
    unknown = [name for name in names if name not in MADQL_PROGRAMS]
    if unknown:
        raise BenchError(f"unknown MADQL benchmark program(s): {', '.join(unknown)}")
    return names


def _correctness_record(label: str, expected_rows: int, expected_cents: int,
                        observed_rows, observed_cents, csv_stats: dict | None = None,
                        extra: dict | None = None) -> dict:
    row_ok = observed_rows is not None and int(observed_rows) == int(expected_rows)
    gross_ok = observed_cents is not None and int(observed_cents) == int(expected_cents)
    result = {
        "label": label,
        "expectedRowCount": int(expected_rows),
        "observedRowCount": observed_rows,
        "rowCountMatches": row_ok,
        "expectedGrossCents": int(expected_cents),
        "observedGrossCents": observed_cents,
        "grossCentsMatches": gross_ok,
    }
    if csv_stats is not None:
        result["csvRowCount"] = csv_stats.get("rowCount")
        result["csvGrossCents"] = csv_stats.get("grossCents")
        result["csvRowsMatch"] = csv_stats.get("rowCount") == expected_rows
        result["csvGrossMatches"] = csv_stats.get("grossCents") == expected_cents
        result["csvSha256"] = csv_stats.get("sha256")
        result["csvBytes"] = csv_stats.get("bytes")
    if extra:
        result.update(extra)
    result["ok"] = all(value for key, value in result.items()
                       if key.endswith("Matches") or key in
                       ("rowCountMatches", "grossCentsMatches", "csvRowsMatch", "csvGrossMatches"))
    return result


def _cli_error_lines(text: str) -> list[str]:
    markers = (
        "maximum resident set size", "average shared memory size",
        "average unshared data size", "average unshared stack size",
        "page reclaims", "page faults", "swaps", "block inputs", "block outputs",
        "messages sent", "messages received", "signals received",
        "voluntary context switches", "involuntary context switches",
        "instructions retired", "cycles elapsed", "peak memory footprint",
    )
    lines = []
    for line in live.sanitize(text or "").splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        if any(marker in stripped for marker in markers):
            continue
        if re.match(r"^[\d.]+\s+(real|user|sys)\b", stripped):
            continue
        lines.append(line)
    return lines


def _measure_madql_program(cli: str, program_key: str, bindings_path: Path,
                           out_csv: Path, plan: dict, expected: dict,
                           timeout_seconds: float) -> dict:
    program_name = MADQL_PROGRAMS[program_key]
    program_path = live.repo_root() / "TestDatabase" / "payroll" / "madql" / program_name
    out_csv.parent.mkdir(parents=True, exist_ok=True)
    out_csv.unlink(missing_ok=True)
    args = [
        "run", str(program_path), "--bindings", str(bindings_path),
        "--format", "csv", "--out", str(out_csv),
    ] + list(plan.get("explicitFlags") or [])
    result = {
        "program": program_name,
        "programKey": program_key,
        "budgetMode": plan["mode"],
        "explicitBudgetFlags": list(plan.get("explicitFlags") or []),
        "budgets": plan.get("budgets"),
        "command": [part.replace(str(live.repo_root()), "<repo>") for part in args],
    }
    timed = _time_command([cli] + args, env=_cli_env(), timeout=timeout_seconds,
                          monitor_temp=True)
    result.update({
        "exitCode": timed.get("exitCode"),
        "wallSeconds": timed.get("wallSeconds"),
        "timeRealSeconds": timed.get("timeRealSeconds"),
        "userSeconds": timed.get("userSeconds"),
        "sysSeconds": timed.get("sysSeconds"),
        "peakRssBytes": timed.get("peakRssBytes"),
        "timedOut": timed.get("timedOut", False),
        "temporaryStorage": timed.get("temporaryStorage"),
    })
    combined = ((timed.get("stdout") or "") + "\n" + (timed.get("stderr") or "")).lower()
    blocked_tokens = ("e_limit", "budget_exceeded", "maximum rows", "maximum bytes",
                      "temporary-storage", "temporary storage", "timed out", "timeout")
    if timed.get("exitCode") == 0 and out_csv.exists():
        stats = _csv_file_stats(out_csv)
        result.update({
            "status": "ok",
            "ok": True,
            "blocked": False,
            "rowCount": stats["rowCount"],
            "grossCents": stats["grossCents"],
            "csvBytes": stats["bytes"],
            "csvSha256": stats["sha256"],
            "csvHeader": stats["header"],
            "firstRow": stats["firstRow"],
            "lastRow": stats["lastRow"],
            "correctness": _correctness_record(
                f"madql.{program_key}", expected["composedRowCount"],
                expected["composedGrossCents"], stats["rowCount"], stats["grossCents"],
                stats),
        })
    else:
        blocked = bool(timed.get("timedOut")) or any(token in combined for token in blocked_tokens)
        error_lines = _cli_error_lines(
            (timed.get("stdout") or "") + "\n" + (timed.get("stderr") or ""))
        result.update({
            "status": "blocked" if blocked else "failed",
            "ok": False,
            "blocked": blocked,
            "errorSummary": error_lines[:12],
            "correctness": None,
        })
    return result


def _measure_madql_scale(state_dir: Path, scale_name: str, fixture_base: Path,
                         fixture_info: dict, run_root: Path, cli: str,
                         budget_plans: list[dict], program_keys: list[str],
                         expected: dict) -> dict:
    bindings_path = _madql_bindings(fixture_base, run_root)
    madql_root = run_root / "madql"
    madql_root.mkdir(parents=True, exist_ok=True)
    result = {
        "scale": scale_name,
        "employees": BENCH_SCALES[scale_name]["employees"],
        "postings": BENCH_SCALES[scale_name]["postings"],
        "fixture": fixture_info,
        "expected": expected,
        "cache": "none",
        "coldOnly": True,
        "cacheNote": ("Standalone MADQL does not publish a result cache; every measured "
                      "run executes cold from the bound sources."),
        "budgetPlans": [],
    }
    for plan in budget_plans:
        plan_entry = {
            "mode": plan["mode"],
            "explicitFlags": list(plan.get("explicitFlags") or []),
            "budgets": plan.get("budgets"),
            "programs": {},
        }
        timeout_seconds = 900.0
        if plan.get("budgets"):
            timeout_seconds = max(120.0, float(plan["budgets"]["timeoutMs"]) / 1000.0 + 60.0)
        for program_key in program_keys:
            out_csv = madql_root / f"{plan['mode']}-{program_key}.csv"
            outcome = _measure_madql_program(
                cli, program_key, bindings_path, out_csv, plan, expected, timeout_seconds)
            plan_entry["programs"][program_key] = outcome
        nested = plan_entry["programs"].get("nested")
        with_run = plan_entry["programs"].get("with")
        if nested is not None and with_run is not None:
            both_ok = nested.get("status") == "ok" and with_run.get("status") == "ok"
            plan_entry["nestedWithEquivalence"] = {
                "bothOk": both_ok,
                "csvSha256Equal": (nested.get("csvSha256") == with_run.get("csvSha256")
                                   if both_ok else None),
                "rowCountEqual": (nested.get("rowCount") == with_run.get("rowCount")
                                  if both_ok else None),
                "grossCentsEqual": (nested.get("grossCents") == with_run.get("grossCents")
                                    if both_ok else None),
            }
        result["budgetPlans"].append(plan_entry)
    return result


def _stage_breakdown(harness: Path, doc: Path, work: Path) -> dict:
    events_path = work / "events.jsonl"
    output_path = work / "output.json"
    scenario = {
        "runId": "bench-stages",
        "eventsPath": str(events_path),
        "outputPath": str(output_path),
        "watchdogSeconds": 600,
        "identity": False,
        "documents": {"doc": {"path": str(doc), "cacheDirectory": str(work / "cache")}},
        "operations": [{"alias": "bench", "documentAlias": "doc", "stats": False}],
    }
    scenario_path = work / "scenario.json"
    scenario_path.write_text(json.dumps(scenario, indent="\t") + "\n", encoding="utf-8")
    os.chmod(scenario_path, 0o600)
    proc = subprocess.run([str(harness), str(scenario_path)], capture_output=True, text=True, timeout=620)
    if proc.returncode != 0:
        raise BenchError("stage harness failed: " + live.sanitize(proc.stderr or proc.stdout)[:300])
    events = [json.loads(line) for line in events_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    leaves = {}
    leaf_order = []
    for event in events:
        alias = event.get("alias")
        if alias != "bench":
            continue
        if event.get("event") == "leaf-start":
            leaves[event["nodeName"]] = {"start": event["ts"]}
            leaf_order.append(event["nodeName"])
        elif event.get("event") == "leaf-end":
            entry = leaves.setdefault(event["nodeName"], {})
            entry["end"] = event["ts"]
            entry["rows"] = event.get("rows")
    end_event = next((e for e in events if e.get("event") == "operation-end" and e.get("alias") == "bench"), None)
    if end_event is None:
        raise BenchError("stage harness produced no operation-end")
    phases = []
    total_leaf = 0.0
    for name in leaf_order:
        entry = leaves.get(name, {})
        seconds = (entry.get("end", entry.get("start", 0)) - entry.get("start", 0))
        total_leaf += seconds
        phases.append({"node": name, "seconds": round(seconds, 4), "rows": entry.get("rows")})
    last_end = max((e.get("end", 0) for e in leaves.values()), default=0)
    return {
        "totalSeconds": round(end_event["ts"] - min(e.get("start", end_event["ts"]) for e in leaves.values()), 4),
        "leafPhases": phases,
        "leafTotalSeconds": round(total_leaf, 4),
        "composeAndPublishSeconds": round(end_event["ts"] - last_end, 4),
        "executedNodes": end_event.get("executedNodeNames"),
        "generation": (end_event.get("publicationAfter") or {}).get("generation"),
    }


def _page_read(cli: str, doc: Path, limit: int, offset: int, timeout: float = 300) -> dict:
    result = _run_cli_json(
        cli, ["result", str(doc), "--limit", str(limit), "--offset", str(offset),
              "--format", "json"], timeout=timeout, monitor_temp=True)
    parsed = result.get("json") or {}
    rows = parsed.get("rows")
    return {
        "offset": offset,
        "limit": limit,
        "exitCode": result.get("exitCode"),
        "wallSeconds": result.get("wallSeconds"),
        "timeRealSeconds": result.get("timeRealSeconds"),
        "peakRssBytes": result.get("peakRssBytes"),
        "timedOut": result.get("timedOut", False),
        "temporaryStorage": result.get("temporaryStorage"),
        "rowCount": parsed.get("rowCount"),
        "returned": parsed.get("returned"),
        "pageRows": len(rows) if isinstance(rows, list) else None,
        "columns": [column.get("key") for column in (parsed.get("columns") or [])],
    }


def _refresh_entry(timed: dict) -> dict:
    return {
        "exitCode": timed.get("exitCode"),
        "wallSeconds": timed.get("wallSeconds"),
        "timeRealSeconds": timed.get("timeRealSeconds"),
        "userSeconds": timed.get("userSeconds"),
        "sysSeconds": timed.get("sysSeconds"),
        "peakRssBytes": timed.get("peakRssBytes"),
        "timedOut": timed.get("timedOut"),
        "temporaryStorage": timed.get("temporaryStorage"),
        "cliElapsed": ((timed.get("json") or {}).get("attempt") or {}).get("elapsed"),
        "success": (timed.get("json") or {}).get("ok") is True,
        "rowCount": ((timed.get("json") or {}).get("available") or {}).get("rowCount"),
    }


def _benchmark_scale(name: str, cfg: dict, state_dir: Path, cli: str, docker: str,
                     pdf_max_rows: int, madql_budget_plans: list[dict] | None = None,
                     madql_program_keys: list[str] | None = None,
                     skip_madql: bool = False) -> dict:
    start = time.time()
    harness = live.repo_root() / "TestDatabase" / "payroll" / "build" / "mad-payroll-lab-harness"
    fixture_base, fixture_info = _fixture_for_scale(state_dir, name, cfg, docker)
    expected = _fixture_expected(fixture_base)
    doc_template = _build_doc(state_dir, name, fixture_base, docker)
    _build_ordinary_doc(state_dir, name, fixture_base, docker)
    run_root = state_dir / "bench" / "runs" / f"{name}-{os.getpid()}"
    run_dir = run_root / "doc"
    doc = _copy_doc_dir(doc_template.parent, run_dir)
    ordinary_doc = run_dir / "Payroll Postings.mad"
    result = {
        "scale": name,
        "employees": cfg["employees"],
        "postings": cfg["postings"],
        "fixture": fixture_info,
        "expected": expected,
    }
    cache_after: dict = {}
    ordinary_cache_after: dict = {}
    local_temp_root = run_root / "local-tmp"
    try:
        local_temp_root.mkdir(parents=True, exist_ok=True)
        # Cold/warm composed refresh: fresh document cache at a new document path.
        cold = _run_cli_json(cli, ["refresh", str(doc), "--json"], timeout=600,
                             monitor_temp=True)
        result["coldRefresh"] = _refresh_entry(cold)
        cache_after = _cache_stats(doc, cli)
        result["cache"] = {k: cache_after.get(k) for k in ("bytes", "files", "leftoverScratch")}
        warm = _run_cli_json(cli, ["refresh", str(doc), "--json"], timeout=600,
                             monitor_temp=True)
        result["warmRefresh"] = _refresh_entry(warm)
        # Stage breakdown in the native harness (SQLite direct, no identity query).
        stage_work = run_root / "stages"
        stage_work.mkdir(parents=True, exist_ok=True)
        result["stages"] = _stage_breakdown(harness, doc, stage_work)
        # Composed pagination/read stages.
        first_page = _page_read(cli, doc, 100, 0)
        last_offset = max(0, cfg["postings"] - 100)
        last_page = _page_read(cli, doc, 100, last_offset)
        result["firstPageRead"] = {
            "wallSeconds": first_page.get("wallSeconds"),
            "timeRealSeconds": first_page.get("timeRealSeconds"),
            "peakRssBytes": first_page.get("peakRssBytes"),
            "timedOut": first_page.get("timedOut", False),
            "temporaryStorage": first_page.get("temporaryStorage"),
            "rowCount": first_page.get("rowCount"),
            "returned": first_page.get("returned"),
            "pageRows": first_page.get("pageRows"),
            "offset": 0,
            "limit": 100,
        }
        result["lastPageRead"] = {
            "offset": last_offset,
            "limit": 100,
            "wallSeconds": last_page.get("wallSeconds"),
            "timeRealSeconds": last_page.get("timeRealSeconds"),
            "peakRssBytes": last_page.get("peakRssBytes"),
            "timedOut": last_page.get("timedOut", False),
            "temporaryStorage": last_page.get("temporaryStorage"),
            "rowCount": last_page.get("rowCount"),
            "returned": last_page.get("returned"),
            "pageRows": last_page.get("pageRows"),
        }
        result["resultInspection"] = {
            "firstPage": first_page,
            "lastPage": last_page,
            "middlePage": _page_read(cli, doc, 100, max(0, cfg["postings"] // 2)),
        }
        # Full CSV export of the composed result.
        csv_path = run_root / "result.csv"
        csv_run = _run_cli_json(cli, ["export", str(doc), "--format", "csv", "--cached",
                                      "--out", str(csv_path)], timeout=600, monitor_temp=True)
        csv_info = {
            "exitCode": csv_run.get("exitCode"),
            "wallSeconds": csv_run.get("wallSeconds"),
            "timeRealSeconds": csv_run.get("timeRealSeconds"),
            "peakRssBytes": csv_run.get("peakRssBytes"),
            "timedOut": csv_run.get("timedOut", False),
            "temporaryStorage": csv_run.get("temporaryStorage"),
            "bytes": csv_path.stat().st_size if csv_path.exists() else 0,
        }
        composed_csv_stats = None
        if csv_path.exists() and result["postings"] <= 120000:
            with open(csv_path, "rb") as handle:
                csv_info["lines"] = sum(1 for _ in handle)
        if csv_path.exists() and csv_info.get("exitCode") == 0:
            try:
                composed_csv_stats = _csv_file_stats(csv_path)
                csv_info.update({
                    "rowCount": composed_csv_stats["rowCount"],
                    "grossCents": composed_csv_stats["grossCents"],
                    "sha256": composed_csv_stats["sha256"],
                    "grossColumn": composed_csv_stats["grossColumn"],
                    "firstRow": composed_csv_stats["firstRow"],
                    "lastRow": composed_csv_stats["lastRow"],
                })
            except BenchError as error:
                csv_info["statsError"] = live.sanitize(str(error))
        result["csvExport"] = csv_info
        # PDF export — bounded by declared row cap; skipped rows are recorded, not hidden.
        if cfg["postings"] <= pdf_max_rows:
            pdf_path = run_root / "report.pdf"
            pdf_run = _run_cli_json(cli, ["export", str(doc), "--format", "pdf", "--cached",
                                          "--out", str(pdf_path)], timeout=600, monitor_temp=True)
            pdf_info = {
                "exitCode": pdf_run.get("exitCode"),
                "wallSeconds": pdf_run.get("wallSeconds"),
                "timeRealSeconds": pdf_run.get("timeRealSeconds"),
                "peakRssBytes": pdf_run.get("peakRssBytes"),
                "temporaryStorage": pdf_run.get("temporaryStorage"),
                "timedOut": pdf_run.get("timedOut", False),
                "bytes": pdf_path.stat().st_size if pdf_path.exists() else 0,
            }
            if pdf_path.exists():
                data = pdf_path.read_bytes()
                pdf_info["pages"] = len(re.findall(rb"/Type\s*/Page\b", data))
                pdf_info["sha256"] = _hash_file(pdf_path)
            result["pdfExport"] = pdf_info
        else:
            result["pdfExport"] = {
                "skipped": True,
                "reason": f"row count {cfg['postings']} exceeds --pdf-max-rows {pdf_max_rows}",
            }

        # Ordinary single-query report over the same postings input.
        ordinary_cold = _run_cli_json(cli, ["refresh", str(ordinary_doc), "--json"],
                                      timeout=600, monitor_temp=True)
        ordinary_cold_entry = _refresh_entry(ordinary_cold)
        ordinary_cache_after = _cache_stats(ordinary_doc, cli)
        ordinary_warm = _run_cli_json(cli, ["refresh", str(ordinary_doc), "--json"],
                                      timeout=600, monitor_temp=True)
        ordinary_warm_entry = _refresh_entry(ordinary_warm)
        ordinary_first = _page_read(cli, ordinary_doc, 100, 0)
        ordinary_last = _page_read(cli, ordinary_doc, 100, max(0, cfg["postings"] - 100))
        ordinary_csv_path = run_root / "ordinary.csv"
        ordinary_csv = _run_cli_json(
            cli, ["export", str(ordinary_doc), "--format", "csv", "--cached",
                  "--out", str(ordinary_csv_path)], timeout=600, monitor_temp=True)
        ordinary_csv_entry = {
            "exitCode": ordinary_csv.get("exitCode"),
            "wallSeconds": ordinary_csv.get("wallSeconds"),
            "timeRealSeconds": ordinary_csv.get("timeRealSeconds"),
            "peakRssBytes": ordinary_csv.get("peakRssBytes"),
            "timedOut": ordinary_csv.get("timedOut", False),
            "temporaryStorage": ordinary_csv.get("temporaryStorage"),
            "bytes": ordinary_csv_path.stat().st_size if ordinary_csv_path.exists() else 0,
        }
        ordinary_csv_stats = None
        if ordinary_csv_path.exists() and ordinary_csv_entry.get("exitCode") == 0:
            try:
                ordinary_csv_stats = _csv_file_stats(ordinary_csv_path)
                ordinary_csv_entry.update({
                    "rowCount": ordinary_csv_stats["rowCount"],
                    "grossCents": ordinary_csv_stats["grossCents"],
                    "sha256": ordinary_csv_stats["sha256"],
                    "grossColumn": ordinary_csv_stats["grossColumn"],
                    "firstRow": ordinary_csv_stats["firstRow"],
                    "lastRow": ordinary_csv_stats["lastRow"],
                })
            except BenchError as error:
                ordinary_csv_entry["statsError"] = live.sanitize(str(error))
        result["ordinaryReport"] = {
            "document": ordinary_doc.name,
            "coldRefresh": ordinary_cold_entry,
            "cache": {k: ordinary_cache_after.get(k) for k in ("bytes", "files", "leftoverScratch")},
            "warmRefresh": ordinary_warm_entry,
            "firstPageRead": ordinary_first,
            "lastPageRead": ordinary_last,
            "csvExport": ordinary_csv_entry,
        }

        composed_correctness = _correctness_record(
            "composed", expected["composedRowCount"], expected["composedGrossCents"],
            result["coldRefresh"].get("rowCount"), composed_csv_stats.get("grossCents")
            if composed_csv_stats else None, composed_csv_stats)
        ordinary_correctness = _correctness_record(
            "ordinary", expected["postingsRowCount"], expected["postingsGrossCents"],
            ordinary_cold_entry.get("rowCount"), ordinary_csv_stats.get("grossCents")
            if ordinary_csv_stats else None, ordinary_csv_stats)
        result["ordinaryReport"]["correctness"] = ordinary_correctness
        result["correctness"] = {
            "composed": composed_correctness,
            "ordinary": ordinary_correctness,
            "resultInspection": {
                "firstPageRows": first_page.get("pageRows") == min(100, expected["composedRowCount"]),
                "lastPageRows": last_page.get("pageRows") == min(100, expected["composedRowCount"]),
                "ordinaryFirstPageRows": ordinary_first.get("pageRows") == min(100, expected["postingsRowCount"]),
                "ordinaryLastPageRows": ordinary_last.get("pageRows") == min(100, expected["postingsRowCount"]),
            },
        }

        # Standalone MADQL benchmarks on the same all-SQLite fixtures.
        if skip_madql or not madql_budget_plans:
            result["madql"] = {"skipped": True,
                               "reason": "--skip-madql or no MADQL programs requested"}
        else:
            programs = madql_program_keys or ["nested", "with"]
            madql_block = _measure_madql_scale(
                state_dir, name, fixture_base, fixture_info, run_root, cli,
                madql_budget_plans, programs, expected)
            result["madql"] = madql_block
            madql_correctness = {}
            for plan in madql_block.get("budgetPlans", []):
                for key, outcome in plan.get("programs", {}).items():
                    if outcome.get("status") == "ok" and outcome.get("correctness") is not None:
                        madql_correctness[f"{plan['mode']}.{key}"] = outcome["correctness"]
            result["correctness"]["madql"] = madql_correctness
        result["equivalence"] = {
            "ordinaryVsComposedRowCount": (
                ordinary_cold_entry.get("rowCount") == result["coldRefresh"].get("rowCount")),
            "ordinaryVsComposedGrossCents": (
                ordinary_correctness.get("observedGrossCents")
                == composed_correctness.get("observedGrossCents")),
        }
        result["elapsedSeconds"] = round(time.time() - start, 3)
    finally:
        # Remove per-run caches and temp trees; record what was removed so cleanup is visible.
        cache_dir = cache_after.get("directory") if cache_after else None
        ordinary_cache_dir = ordinary_cache_after.get("directory") if ordinary_cache_after else None
        removed = False
        if cache_dir:
            shutil.rmtree(cache_dir, ignore_errors=True)
            removed = not Path(cache_dir).exists()
        ordinary_removed = False
        if ordinary_cache_dir:
            shutil.rmtree(ordinary_cache_dir, ignore_errors=True)
            ordinary_removed = not Path(ordinary_cache_dir).exists()
        shutil.rmtree(run_root, ignore_errors=True)
        result["cleanup"] = {
            "runDirectoryRemoved": not run_root.exists(),
            "documentCacheRemoved": removed,
            "ordinaryDocumentCacheRemoved": ordinary_removed,
        }
    return result


def _scale_names(requested: str) -> list[str]:
    if requested == "all":
        return ["1k", "10k", "100k", "large"]
    if requested == "all+1m":
        return ["1k", "10k", "100k", "large", "1m"]
    if requested == "small":
        return ["1k"]
    if requested in BENCH_SCALES:
        return [requested]
    raise BenchError(f"unknown bench scale {requested!r} (use 1k, 10k, 100k, large, 1m, all, all+1m)")


def _madql_ok(entry: dict) -> bool:
    if entry.get("status") == "failed":
        return False
    if entry.get("status") == "ok":
        correctness = entry.get("correctness")
        return bool(correctness and correctness.get("ok"))
    return True


def _refresh_ok(entry: object) -> bool:
    return isinstance(entry, dict) and entry.get("success") is True \
        and not entry.get("timedOut") and entry.get("exitCode") in (0, None)


def _scale_result_ok(entry: dict) -> bool:
    if not isinstance(entry, dict):
        return False
    if not _refresh_ok(entry.get("coldRefresh")):
        return False
    if not _refresh_ok(entry.get("warmRefresh")):
        return False
    ordinary = entry.get("ordinaryReport") or {}
    if not isinstance(ordinary, dict):
        return False
    if not _refresh_ok(ordinary.get("coldRefresh")):
        return False
    if not _refresh_ok(ordinary.get("warmRefresh")):
        return False
    pdf = entry.get("pdfExport") or {}
    if not isinstance(pdf, dict):
        return False
    if not pdf.get("skipped"):
        if pdf.get("exitCode") != 0 or pdf.get("timedOut"):
            return False
        if int(pdf.get("bytes") or 0) <= 0:
            return False
    correctness = entry.get("correctness") or {}
    for key in ("composed", "ordinary"):
        item = correctness.get(key)
        if not isinstance(item, dict) or not item.get("ok"):
            return False
    inspection = correctness.get("resultInspection") or {}
    if inspection and not all(bool(value) for value in inspection.values()):
        return False
    for plan in (entry.get("madql") or {}).get("budgetPlans", []):
        for outcome in (plan.get("programs") or {}).values():
            if not _madql_ok(outcome):
                return False
        equivalence = plan.get("nestedWithEquivalence") or {}
        if equivalence.get("bothOk") and equivalence.get("csvSha256Equal") is False:
            return False
    return True


def _attach_report_identity(report: dict, machine: dict,
                            provenance: dict | None = None) -> None:
    report["sourceRevision"] = machine.get("sourceRevision")
    report["binaryIdentity"] = machine.get("binary")
    report["buildConfiguration"] = machine.get("buildConfiguration")
    report["hardware"] = machine.get("hardware")
    report["frameworkIdentities"] = machine.get("frameworks")
    report["provenance"] = provenance
    report["provenanceStatus"] = (provenance or {}).get("status")
    report["releaseEligible"] = bool((provenance or {}).get("releaseEligible"))
    report["developmentBuild"] = bool((provenance or {}).get("developmentBuild", True))
    report["operations"] = ["composedReport", "ordinaryReport", "resultInspection",
                            "fullDataExports", "standaloneMadqlNested", "standaloneMadqlWith"]
    report["benchmarkContractVersion"] = 1


def _finalize_run_provenance(pre: dict, repo: Path, cli: str, mode: str,
                             expected_commit: str | None,
                             configuration_hint: str | None) -> dict:
    post = _collect_bench_provenance(repo, cli, mode, expected_commit, configuration_hint)
    pre = provenance_check.apply_post_run(pre, post)
    _print_provenance(pre, "post-run")
    _enforce_provenance(pre, stage="post-run")
    return pre


def run_bench(state_dir: Path, requested: str, cli: str, docker: str,
              pdf_max_rows: int, *, madql_budget_plans: list[dict] | None = None,
              madql_program_keys: list[str] | None = None,
              skip_madql: bool = False, provenance_mode: str = "strict",
              expected_commit: str | None = None,
              configuration_hint: str | None = None) -> dict:
    if not cli:
        cli = str(live.repo_root() / "Mac" / "build" / "mad-cli" / "mad")
    names = _scale_names(requested)
    repo = live.repo_root()
    pre = _collect_bench_provenance(repo, cli, provenance_mode, expected_commit,
                                    configuration_hint)
    _print_provenance(pre, "pre-run")
    _enforce_provenance(pre, stage="pre-run")
    machine = _machine_info(cli, docker, provenance=pre,
                            configuration_hint=configuration_hint)
    results = {}
    for name in names:
        print(f"[bench] {name}: generating/measuring…", flush=True)
        results[name] = _benchmark_scale(
            name, BENCH_SCALES[name], state_dir, cli, docker, pdf_max_rows,
            madql_budget_plans=madql_budget_plans,
            madql_program_keys=madql_program_keys,
            skip_madql=skip_madql)
        cold = results[name]["coldRefresh"]
        print(f"[bench] {name}: cold {cold.get('wallSeconds')}s rss {cold.get('peakRssBytes')} "
              f"rows {cold.get('rowCount')}", flush=True)
    pre = _finalize_run_provenance(pre, repo, cli, provenance_mode, expected_commit,
                                   configuration_hint)
    if isinstance(machine.get("sourceRevision"), dict):
        machine["sourceRevision"]["provenanceStatus"] = pre.get("status")
    report = {
        "ok": all(_scale_result_ok(entry) for entry in results.values()),
        "requested": requested,
        "machine": machine,
        "scales": results,
        "verifiedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }
    _attach_report_identity(report, machine, pre)
    return report


def run_madql_bench(state_dir: Path, requested: str, cli: str, docker: str,
                    budget_plans: list[dict], program_keys: list[str],
                    *, provenance_mode: str = "strict",
                    expected_commit: str | None = None,
                    configuration_hint: str | None = None) -> dict:
    if not cli:
        cli = str(live.repo_root() / "Mac" / "build" / "mad-cli" / "mad")
    names = _scale_names(requested)
    repo = live.repo_root()
    pre = _collect_bench_provenance(repo, cli, provenance_mode, expected_commit,
                                    configuration_hint)
    _print_provenance(pre, "pre-run")
    _enforce_provenance(pre, stage="pre-run")
    machine = _machine_info(cli, docker, provenance=pre,
                            configuration_hint=configuration_hint)
    results = {}
    for name in names:
        start = time.time()
        print(f"[bench:madql] {name}: preparing fixture and measuring…", flush=True)
        fixture_base, fixture_info = _fixture_for_scale(
            state_dir, name, BENCH_SCALES[name], docker)
        expected = _fixture_expected(fixture_base)
        run_root = state_dir / "bench" / "runs" / f"madql-{name}-{os.getpid()}"
        try:
            block = _measure_madql_scale(
                state_dir, name, fixture_base, fixture_info, run_root, cli,
                budget_plans, program_keys, expected)
        finally:
            shutil.rmtree(run_root, ignore_errors=True)
        entry = {
            "scale": name,
            "employees": BENCH_SCALES[name]["employees"],
            "postings": BENCH_SCALES[name]["postings"],
            "fixture": fixture_info,
            "expected": expected,
            "madql": block,
            "cleanup": {"runDirectoryRemoved": not run_root.exists()},
            "elapsedSeconds": round(time.time() - start, 3),
        }
        results[name] = entry
        for plan in block.get("budgetPlans", []):
            summary = {key: outcome.get("status")
                       for key, outcome in plan.get("programs", {}).items()}
            print(f"[bench:madql] {name} {plan['mode']}: {summary}", flush=True)
    def madql_scale_ok(entry: dict) -> bool:
        for plan in (entry.get("madql") or {}).get("budgetPlans", []):
            for outcome in (plan.get("programs") or {}).values():
                if not _madql_ok(outcome):
                    return False
            equivalence = plan.get("nestedWithEquivalence") or {}
            if equivalence.get("bothOk") and equivalence.get("csvSha256Equal") is False:
                return False
        return True
    pre = _finalize_run_provenance(pre, repo, cli, provenance_mode, expected_commit,
                                   configuration_hint)
    if isinstance(machine.get("sourceRevision"), dict):
        machine["sourceRevision"]["provenanceStatus"] = pre.get("status")
    report = {
        "ok": all(madql_scale_ok(entry) for entry in results.values()),
        "requested": requested,
        "machine": machine,
        "scales": results,
        "verifiedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }
    _attach_report_identity(report, machine, pre)
    report["operations"] = ["standaloneMadqlNested", "standaloneMadqlWith"]
    return report


def validate_bench_report_schema(report: dict, require_operations: bool = True,
                                require_scale_legacy: bool = True) -> None:
    for key in BENCH_REPORT_LEGACY_KEYS:
        if key not in report:
            raise BenchError(f"bench report missing legacy key {key}")
    if not isinstance(report.get("scales"), dict) or not report["scales"]:
        raise BenchError("bench report has no scales")
    for name, entry in report["scales"].items():
        if require_scale_legacy:
            for key in BENCH_SCALE_LEGACY_KEYS:
                if key not in entry:
                    raise BenchError(f"bench scale {name} missing legacy key {key}")
        else:
            for key in ("scale", "employees", "postings", "fixture", "madql", "cleanup"):
                if key not in entry:
                    raise BenchError(f"bench MADQL scale {name} missing key {key}")
        if not require_operations:
            continue
        for key in ("expected", "ordinaryReport", "resultInspection", "correctness", "madql"):
            if key not in entry:
                raise BenchError(f"bench scale {name} missing operation key {key}")
        machine = report.get("machine") or {}
        for key in ("binary", "sourceRevision", "hardware", "buildConfiguration"):
            if key not in machine:
                raise BenchError(f"bench machine missing identity key {key}")
        binary = machine.get("binary") or {}
        if not binary.get("sha256"):
            raise BenchError("bench binary identity lacks sha256")
        if not (machine.get("madVersion") or {}).get("sourceCommit"):
            raise BenchError("bench machine madVersion lacks sourceCommit")
    provenance = report.get("provenance")
    if not isinstance(provenance, dict):
        raise BenchError("bench report missing provenance object")
    if provenance.get("mode") not in provenance_check.PROVENANCE_MODES:
        raise BenchError("bench provenance mode invalid")
    if provenance.get("status") not in ("ok", "dev", "mismatch"):
        raise BenchError("bench provenance status invalid")
    if not isinstance(provenance.get("mismatches"), list) or \
            not isinstance(provenance.get("deviations"), list):
        raise BenchError("bench provenance mismatch/deviations lists malformed")
    if provenance.get("status") == "ok":
        if provenance.get("mode") != "strict" or provenance.get("releaseEligible") is not True:
            raise BenchError("bench provenance ok status must be strict and releaseEligible")
    elif provenance.get("releaseEligible") is not False:
        raise BenchError("bench provenance non-ok status must not be releaseEligible")
    if report.get("releaseEligible") != provenance.get("releaseEligible"):
        raise BenchError("bench report releaseEligible disagrees with provenance")
    if report.get("developmentBuild") != provenance.get("developmentBuild"):
        raise BenchError("bench report developmentBuild disagrees with provenance")
    if report.get("provenanceStatus") != provenance.get("status"):
        raise BenchError("bench report provenanceStatus disagrees with provenance")
    frameworks = (provenance.get("frameworks") or {}).get("frameworks")
    if not isinstance(frameworks, list):
        raise BenchError("bench provenance missing framework identities")
    if provenance.get("status") == "ok":
        if len(frameworks) != len(provenance_check.EXPECTED_FRAMEWORKS):
            raise BenchError("bench provenance ok status must record 12 framework identities")
        for entry in frameworks:
            if not entry.get("sha256") or entry.get("mtimeEpoch") is None or \
                    entry.get("digestMatches") is not True:
                raise BenchError(
                    f"bench provenance framework identity incomplete: {entry.get('name')}")


def run_bench_selfcheck(state_dir: Path, cli: str, docker: str) -> dict:
    if not Path(cli).exists():
        raise BenchError(f"CLI is not executable: {cli}")
    checks = []
    def check(name: str, condition: bool, detail: str = "") -> None:
        checks.append({"name": name, "ok": bool(condition), "detail": detail})
        if not condition:
            raise BenchError(f"selfcheck failed: {name}: {detail}")
    # Deterministic CSV stats and correctness helper checks.
    with tempfile.TemporaryDirectory(prefix="mad-bench-csv-") as directory:
        csv_path = Path(directory) / "sample.csv"
        csv_path.write_text("Id,GrossCents\n1,10\n2,20\n", encoding="utf-8")
        stats = _csv_file_stats(csv_path)
        check("csv.rowCount", stats["rowCount"] == 2, str(stats))
        check("csv.grossCents", stats["grossCents"] == 30, str(stats))
        check("csv.sha256", len(stats["sha256"]) == 64, str(stats))
        good = _correctness_record("selfcheck", 2, 30, 2, stats["grossCents"], stats)
        bad = _correctness_record("selfcheck-bad", 2, 31, 2, stats["grossCents"], stats)
        check("correctness.good", good["ok"] is True, str(good))
        check("correctness.bad", bad["ok"] is False, str(bad))
    temp_state = Path(tempfile.mkdtemp(prefix="mad-bench-selfcheck-"))
    try:
        plans = [{"mode": "default", "explicitFlags": [], "budgets": None}]
        report = run_bench(temp_state, "small", cli, docker, 0,
                           madql_budget_plans=plans,
                           madql_program_keys=["nested", "with"],
                           provenance_mode="dev")
        validate_bench_report_schema(report)
        check("report.schema", True, "legacy and operation keys present")
        provenance = report.get("provenance") or {}
        check("provenance.recorded",
              provenance.get("status") in ("ok", "dev", "mismatch")
              and bool(provenance.get("executable"))
              and isinstance((provenance.get("frameworks") or {}).get("frameworks"), list),
              str(provenance.get("status")))
        entry = report["scales"]["1k"]
        check("report.ok", report.get("ok") is True, str(report.get("ok")))
        check("scale.expectedRows", entry["expected"]["composedRowCount"] == 1000,
              str(entry["expected"]))
        check("scale.expectedGross", entry["expected"]["composedGrossCents"] == 299450090,
              str(entry["expected"]))
        check("composed.correctness", entry["correctness"]["composed"]["ok"] is True,
              str(entry["correctness"]["composed"]))
        check("ordinary.correctness", entry["correctness"]["ordinary"]["ok"] is True,
              str(entry["correctness"]["ordinary"]))
        check("composed.csvHash", len(entry["csvExport"].get("sha256") or "") == 64,
              str(entry["csvExport"].get("sha256")))
        check("ordinary.csvHash",
              len(entry["ordinaryReport"]["csvExport"].get("sha256") or "") == 64,
              str(entry["ordinaryReport"]["csvExport"].get("sha256")))
        check("equivalence.ordinaryComposed",
              entry["equivalence"]["ordinaryVsComposedRowCount"] is True
              and entry["equivalence"]["ordinaryVsComposedGrossCents"] is True,
              str(entry["equivalence"]))
        plan = entry["madql"]["budgetPlans"][0]
        nested = plan["programs"]["nested"]
        with_run = plan["programs"]["with"]
        check("madql.nested.ok", nested.get("status") == "ok", str(nested.get("status")))
        check("madql.with.ok", with_run.get("status") == "ok", str(with_run.get("status")))
        check("madql.nested.correctness", nested.get("correctness", {}).get("ok") is True,
              str(nested.get("correctness")))
        check("madql.with.correctness", with_run.get("correctness", {}).get("ok") is True,
              str(with_run.get("correctness")))
        equivalence = plan.get("nestedWithEquivalence") or {}
        check("madql.nestedWithHash", equivalence.get("csvSha256Equal") is True,
              str(equivalence))
        check("cleanup", entry["cleanup"].get("runDirectoryRemoved") is True
              and entry["cleanup"].get("documentCacheRemoved") is True
              and entry["cleanup"].get("ordinaryDocumentCacheRemoved") is True,
              str(entry["cleanup"]))
        temp_storage = (entry.get("coldRefresh") or {}).get("temporaryStorage") or {}
        isolated = temp_storage.get("isolatedTempRoot") or {}
        check("temporaryStorage.clean",
              temp_storage.get("cleaned") is True
              and isolated.get("leftoverFiles") == 0
              and isolated.get("leftoverBytes") == 0,
              str(temp_storage))
        return {"ok": True, "checks": checks, "report": report}
    finally:
        shutil.rmtree(temp_state, ignore_errors=True)


def run_selftest() -> int:
    import unittest
    loader = unittest.TestLoader()
    suite = loader.loadTestsFromName("test_payroll_bench_provenance")
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    return 0 if result.wasSuccessful() else 1


def _provenance_summary(provenance: dict | None) -> dict:
    provenance = provenance or {}
    return {
        "mode": provenance.get("mode"),
        "status": provenance.get("status"),
        "label": provenance.get("label"),
        "releaseEligible": bool(provenance.get("releaseEligible")),
        "developmentBuild": bool(provenance.get("developmentBuild", True)),
        "reasons": list(provenance.get("reasons") or []),
    }


def _report_output_path(state_dir: Path, command: str, requested: str,
                        explicit_out: str | None) -> Path:
    if explicit_out:
        return Path(explicit_out).resolve()
    tag = requested.replace("+", "-")
    prefix = "bench-report" if command == "run" else "bench-madql-report"
    return state_dir / f"{prefix}-{tag}.json"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Payroll lab performance baselines")
    parser.add_argument("command", choices=["run", "madql", "selfcheck", "selftest"])
    parser.add_argument("--state", default=str(live.default_state()))
    parser.add_argument("--scale", default="small",
                        help="1k, 10k, 100k, large, 1m, all, all+1m (default small=1k)")
    parser.add_argument("--docker", default="docker")
    parser.add_argument("--cli", default=str(live.repo_root() / "Mac" / "build" / "mad-cli" / "mad"))
    parser.add_argument("--provenance", choices=list(provenance_check.PROVENANCE_MODES),
                        default=None,
                        help="provenance policy: strict (default) refuses dirty/mismatched/"
                             "stale-framework builds before running and writes no report; "
                             "dev benchmarks uncommitted work labelled development-build")
    parser.add_argument("--allow-dirty-build", action="store_true",
                        help="alias for --provenance dev")
    parser.add_argument("--expected-commit", default=None,
                        help="expected repository commit (default: repository HEAD)")
    parser.add_argument("--build-config", default=None,
                        help="build configuration description recorded in provenance "
                             "(default: $MAD_PAYROLL_BUILD_CONFIG or "
                             "'Mac/build.sh --cli (-O2 release)')")
    parser.add_argument("--pdf-max-rows", type=int, default=100000)
    parser.add_argument("--madql-budget-mode", choices=["default", "explicit", "both"],
                        default="default",
                        help="standalone MADQL budget profile (default product defaults; "
                             "explicit uses the flags/defaults below; both runs each)")
    parser.add_argument("--madql-timeout-ms", type=int, default=None)
    parser.add_argument("--madql-max-rows", type=int, default=None)
    parser.add_argument("--madql-max-bytes", type=int, default=None)
    parser.add_argument("--madql-max-temp-bytes", type=int, default=None)
    parser.add_argument("--madql-programs", default="nested,with",
                        help="comma-separated MADQL benchmark programs: nested,with,direct")
    parser.add_argument("--skip-madql", action="store_true",
                        help="run only document/export/read baselines")
    parser.add_argument("--out", default=None,
                        help="override the report output path")
    args = parser.parse_args(argv)
    if args.allow_dirty_build and args.provenance == "strict":
        parser.error("--allow-dirty-build cannot be combined with --provenance strict")
    provenance_mode = "dev" if args.allow_dirty_build else (args.provenance or "strict")
    state_dir = Path(args.state).resolve()
    try:
        if args.command == "selftest":
            return run_selftest()
        if args.command == "selfcheck":
            result = run_bench_selfcheck(state_dir, args.cli, args.docker)
            print(json.dumps({"ok": result["ok"], "checks": result["checks"],
                              "provenance": _provenance_summary(
                                  result["report"].get("provenance"))}, indent="\t"))
            return 0
        budget_plans = _madql_budget_plans(args)
        program_keys = _madql_program_selection(args.madql_programs)
        if args.command == "run":
            report = run_bench(
                state_dir, args.scale, args.cli, args.docker, args.pdf_max_rows,
                madql_budget_plans=budget_plans, madql_program_keys=program_keys,
                skip_madql=args.skip_madql,
                provenance_mode=provenance_mode,
                expected_commit=args.expected_commit,
                configuration_hint=args.build_config)
            validate_bench_report_schema(report)
        else:
            report = run_madql_bench(
                state_dir, args.scale, args.cli, args.docker,
                budget_plans, program_keys,
                provenance_mode=provenance_mode,
                expected_commit=args.expected_commit,
                configuration_hint=args.build_config)
            validate_bench_report_schema(report, require_operations=False, require_scale_legacy=False)
    except BenchError as error:
        print(f"error: {live.sanitize(str(error))}", file=sys.stderr)
        return 1
    output = _report_output_path(state_dir, args.command, args.scale, args.out)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent="\t") + "\n", encoding="utf-8")
    if args.command == "run":
        summary = {"ok": report["ok"], "requested": report["requested"], "report": str(output),
                   "provenance": _provenance_summary(report.get("provenance")),
                   "scales": {name: {"employees": entry["employees"],
                                     "postings": entry["postings"],
                                     "coldSeconds": entry.get("coldRefresh", {}).get("wallSeconds"),
                                     "peakRssBytes": entry.get("coldRefresh", {}).get("peakRssBytes"),
                                     "pdf": ("skipped" if entry.get("pdfExport", {}).get("skipped")
                                             else entry.get("pdfExport", {}).get("wallSeconds")),
                                     "composedCsvSha256": entry.get("csvExport", {}).get("sha256"),
                                     "ordinaryColdSeconds": entry.get("ordinaryReport", {}).get("coldRefresh", {}).get("wallSeconds"),
                                     "madql": {plan["mode"]: {key: outcome.get("status")
                                                              for key, outcome in plan.get("programs", {}).items()}
                                               for plan in (entry.get("madql") or {}).get("budgetPlans", [])}}
                              for name, entry in report["scales"].items()}}
    else:
        summary = {"ok": report["ok"], "requested": report["requested"], "report": str(output),
                   "provenance": _provenance_summary(report.get("provenance")),
                   "scales": {name: {
                       "employees": entry["employees"], "postings": entry["postings"],
                       "madql": {plan["mode"]: {
                           key: {"status": outcome.get("status"),
                                 "wallSeconds": outcome.get("wallSeconds"),
                                 "peakRssBytes": outcome.get("peakRssBytes"),
                                 "tempPeakBytes": (outcome.get("temporaryStorage") or {}).get("peakBytes"),
                                 "sha256": outcome.get("csvSha256")}
                           for key, outcome in plan.get("programs", {}).items()}
                           for plan in entry["madql"].get("budgetPlans", [])}}
                       for name, entry in report["scales"].items()}}
    print(json.dumps(summary, indent="\t"))
    provenance_status = (report.get("provenance") or {}).get("status")
    return 0 if report["ok"] and provenance_status != "mismatch" else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
