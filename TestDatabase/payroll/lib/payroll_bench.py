# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Opt-in payroll performance and resource baselines.

Measures the all-SQLite flagship report at employee/posting scales from 1,000
rows through 300,024 employees / 500,000 postings (with an optional 1,000,000
posting stretch) and records cold/warm refresh, stage breakdown, peak RSS,
cache/temp disk, pagination, CSV and PDF timings.  Large fixtures are generated
under the lab state directory and are never committed.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import payroll_generate as generate  # noqa: E402
import payroll_live as live  # noqa: E402
import payroll_recipe as recipe  # noqa: E402
import payroll_samples as samples  # noqa: E402

BENCH_SCALES = {
    "1k": {"employees": 1000, "postings": 1000, "source": "small"},
    "10k": {"employees": 10000, "postings": 10000},
    "100k": {"employees": 100000, "postings": 100000},
    "large": {"employees": 300024, "postings": 500000},
    "1m": {"employees": 300024, "postings": 1000000},
}


class BenchError(RuntimeError):
    pass


def _cli_env() -> dict:
    env = os.environ.copy()
    env.setdefault("MAD_CLI_MESSAGES", str(live.repo_root() / "CLI" / "Resources" / "Messages.json"))
    return env


def _time_command(command: list[str], env: dict | None = None, timeout: float = 600):
    time_binary = "/usr/bin/time"
    if os.path.exists(time_binary) and platform.system() == "Darwin":
        wrapper = [time_binary, "-l"] + command
    elif os.path.exists(time_binary) and platform.system() == "Linux":
        wrapper = [time_binary, "-v"] + command
    else:
        # No GNU/BSD time available: keep wall-clock timing and report RSS as
        # unavailable rather than failing the whole benchmark.
        wrapper = command
    started = time.time()
    try:
        proc = subprocess.run(wrapper, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, env=env, timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        return {"timedOut": True, "timeoutSeconds": timeout, "wallSeconds": round(time.time() - started, 3)}
    wall = time.time() - started
    real = None
    rss = None
    for line in proc.stderr.splitlines():
        match = re.search(r"([\d.]+)\s+real\b", line)
        if match:
            real = float(match.group(1))
        match = re.search(r"(\d+)\s+maximum resident set size", line)
        if match:
            rss = int(match.group(1))
        match = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", line)
        if match:
            rss = int(match.group(1)) * 1024
    return {
        "exitCode": proc.returncode,
        "wallSeconds": round(wall, 3),
        "timeRealSeconds": real,
        "peakRssBytes": rss,
        "stdout": proc.stdout,
        "stderr": live.sanitize(proc.stderr),
    }


def _run_cli_json(cli: str, args: list[str], timeout: float = 600):
    result = _time_command([cli] + args, env=_cli_env(), timeout=timeout)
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


def _machine_info(cli: str, docker: str) -> dict:
    info = {
        "platform": platform.platform(),
        "machine": platform.machine(),
        "processor": platform.processor(),
        "python": platform.python_version(),
        "cpuCount": os.cpu_count(),
        "gitCommit": subprocess.run(["git", "-C", str(live.repo_root()), "rev-parse", "HEAD"],
                                    capture_output=True, text=True).stdout.strip(),
        "gitBranch": subprocess.run(["git", "-C", str(live.repo_root()), "rev-parse", "--abbrev-ref", "HEAD"],
                                    capture_output=True, text=True).stdout.strip(),
    }
    try:
        sw = subprocess.run(["sw_vers"], capture_output=True, text=True)
        info["os"] = {line.split(":")[0].strip(): line.split(":", 1)[1].strip()
                      for line in sw.stdout.splitlines() if ":" in line}
    except Exception:  # noqa: BLE001
        pass
    version = _run_cli_json(cli, ["version", "--json"])
    info["madVersion"] = (version.get("json") or {})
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


def _benchmark_scale(name: str, cfg: dict, state_dir: Path, cli: str, docker: str,
                     pdf_max_rows: int) -> dict:
    start = time.time()
    harness = live.repo_root() / "TestDatabase" / "payroll" / "build" / "mad-payroll-lab-harness"
    fixture_base, fixture_info = _fixture_for_scale(state_dir, name, cfg, docker)
    doc_template = _build_doc(state_dir, name, fixture_base, docker)
    run_root = state_dir / "bench" / "runs" / f"{name}-{os.getpid()}"
    run_dir = run_root / "doc"
    doc = _copy_doc_dir(doc_template.parent, run_dir)
    result = {
        "scale": name, "employees": cfg["employees"], "postings": cfg["postings"],
        "fixture": fixture_info,
    }
    try:
        # Cold refresh: fresh document cache at a new document path.
        cold = _run_cli_json(cli, ["refresh", str(doc), "--json"], timeout=600)
        result["coldRefresh"] = {k: cold.get(k) for k in
                                 ("exitCode", "wallSeconds", "peakRssBytes", "timedOut")}
        result["coldRefresh"]["cliElapsed"] = ((cold.get("json") or {}).get("attempt") or {}).get("elapsed")
        result["coldRefresh"]["success"] = (cold.get("json") or {}).get("ok") is True
        result["coldRefresh"]["rowCount"] = ((cold.get("json") or {}).get("available") or {}).get("rowCount")
        cache_after = _cache_stats(doc, cli)
        result["cache"] = {k: cache_after.get(k) for k in ("bytes", "files", "leftoverScratch")}
        # Warm refresh on the same document/cache.
        warm = _run_cli_json(cli, ["refresh", str(doc), "--json"], timeout=600)
        result["warmRefresh"] = {k: warm.get(k) for k in
                                 ("exitCode", "wallSeconds", "peakRssBytes", "timedOut")}
        result["warmRefresh"]["cliElapsed"] = ((warm.get("json") or {}).get("attempt") or {}).get("elapsed")
        result["warmRefresh"]["success"] = (warm.get("json") or {}).get("ok") is True
        # Stage breakdown in the native harness (SQLite direct, no identity query).
        stage_work = run_root / "stages"
        stage_work.mkdir(parents=True, exist_ok=True)
        result["stages"] = _stage_breakdown(harness, doc, stage_work)
        # Pagination/read stages.
        page_first = _run_cli_json(cli, ["result", str(doc), "--limit", "100", "--offset", "0",
                                         "--format", "json"])
        result["firstPageRead"] = {"wallSeconds": page_first.get("wallSeconds"),
                                   "peakRssBytes": page_first.get("peakRssBytes"),
                                   "rowCount": (page_first.get("json") or {}).get("rowCount")}
        offset = max(0, cfg["postings"] - 100)
        page_last = _run_cli_json(cli, ["result", str(doc), "--limit", "100", "--offset", str(offset),
                                        "--format", "json"])
        result["lastPageRead"] = {"offset": offset, "wallSeconds": page_last.get("wallSeconds"),
                                  "peakRssBytes": page_last.get("peakRssBytes")}
        # CSV export (whole result).
        csv_path = run_root / "result.csv"
        csv_run = _run_cli_json(cli, ["export", str(doc), "--format", "csv", "--cached",
                                      "--out", str(csv_path)], timeout=600)
        csv_info = {"exitCode": csv_run.get("exitCode"), "wallSeconds": csv_run.get("wallSeconds"),
                    "peakRssBytes": csv_run.get("peakRssBytes"),
                    "bytes": csv_path.stat().st_size if csv_path.exists() else 0}
        if csv_path.exists() and result["postings"] <= 120000:
            with open(csv_path, "rb") as handle:
                csv_info["lines"] = sum(1 for _ in handle)
        result["csvExport"] = csv_info
        # PDF export — bounded by declared row cap; skipped rows are recorded, not hidden.
        if cfg["postings"] <= pdf_max_rows:
            pdf_path = run_root / "report.pdf"
            pdf_run = _run_cli_json(cli, ["export", str(doc), "--format", "pdf", "--cached",
                                          "--out", str(pdf_path)], timeout=600)
            pdf_info = {"exitCode": pdf_run.get("exitCode"), "wallSeconds": pdf_run.get("wallSeconds"),
                        "peakRssBytes": pdf_run.get("peakRssBytes"),
                        "timedOut": pdf_run.get("timedOut", False),
                        "bytes": pdf_path.stat().st_size if pdf_path.exists() else 0}
            if pdf_path.exists():
                data = pdf_path.read_bytes()
                pdf_info["pages"] = len(re.findall(rb"/Type\s*/Page\b", data))
            result["pdfExport"] = pdf_info
        else:
            result["pdfExport"] = {
                "skipped": True,
                "reason": f"row count {cfg['postings']} exceeds --pdf-max-rows {pdf_max_rows}",
            }
        result["elapsedSeconds"] = round(time.time() - start, 3)
    finally:
        # Remove the per-run document cache directory and temp tree; record what
        # was removed so cleanup behavior is visible.
        cache_dir = cache_after.get("directory") if 'cache_after' in locals() else None
        removed = False
        if cache_dir:
            shutil.rmtree(cache_dir, ignore_errors=True)
            removed = not Path(cache_dir).exists()
        shutil.rmtree(run_root, ignore_errors=True)
        result["cleanup"] = {"runDirectoryRemoved": not run_root.exists(),
                             "documentCacheRemoved": removed}
    return result


def run_bench(state_dir: Path, requested: str, cli: str, docker: str,
              pdf_max_rows: int) -> dict:
    if not cli:
        cli = str(live.repo_root() / "Mac" / "build" / "mad-cli" / "mad")
    if requested == "all":
        names = ["1k", "10k", "100k", "large"]
    elif requested == "all+1m":
        names = ["1k", "10k", "100k", "large", "1m"]
    elif requested == "small":
        names = ["1k"]
    elif requested in BENCH_SCALES:
        names = [requested]
    else:
        raise BenchError(f"unknown bench scale {requested!r} (use 1k, 10k, 100k, large, 1m, all, all+1m)")
    machine = _machine_info(cli, docker)
    results = {}
    for name in names:
        print(f"[bench] {name}: generating/measuring…", flush=True)
        results[name] = _benchmark_scale(name, BENCH_SCALES[name], state_dir, cli, docker, pdf_max_rows)
        cold = results[name]["coldRefresh"]
        print(f"[bench] {name}: cold {cold.get('wallSeconds')}s rss {cold.get('peakRssBytes')} "
              f"rows {cold.get('rowCount')}", flush=True)
    report = {
        "ok": all(entry.get("coldRefresh", {}).get("success") for entry in results.values()),
        "requested": requested,
        "machine": machine,
        "scales": results,
        "verifiedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }
    return report


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Payroll lab performance baselines")
    parser.add_argument("command", choices=["run"])
    parser.add_argument("--state", default=str(live.default_state()))
    parser.add_argument("--scale", default="small",
                        help="1k, 10k, 100k, large, 1m, all, all+1m (default small=1k)")
    parser.add_argument("--docker", default="docker")
    parser.add_argument("--cli", default=str(live.repo_root() / "Mac" / "build" / "mad-cli" / "mad"))
    parser.add_argument("--pdf-max-rows", type=int, default=100000)
    args = parser.parse_args(argv)
    state_dir = Path(args.state).resolve()
    try:
        report = run_bench(state_dir, args.scale, args.cli, args.docker, args.pdf_max_rows)
    except BenchError as error:
        print(f"error: {live.sanitize(str(error))}", file=sys.stderr)
        return 1
    output = state_dir / f"bench-report-{args.scale.replace('+', '-')}.json"
    output.write_text(json.dumps(report, indent="\t") + "\n", encoding="utf-8")
    summary = {"ok": report["ok"], "requested": report["requested"], "report": str(output),
               "scales": {name: {"employees": entry["employees"], "postings": entry["postings"],
                                 "coldSeconds": entry.get("coldRefresh", {}).get("wallSeconds"),
                                 "peakRssBytes": entry.get("coldRefresh", {}).get("peakRssBytes"),
                                 "pdf": ("skipped" if entry.get("pdfExport", {}).get("skipped")
                                         else entry.get("pdfExport", {}).get("wallSeconds"))}
                          for name, entry in report["scales"].items()}}
    print(json.dumps(summary, indent="\t"))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
