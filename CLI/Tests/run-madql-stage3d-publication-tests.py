#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage 3D publication, generation-pin and failure-behaviour process tests.

Uses saved direct-join, compound (language version 2) and parameterized MADQL
plans over portable SQLite fixtures.  Every refresh/result/export call is a
separate CLI process; separate generations carry distinguishable source data
or parameter bindings and are checked for exact results, document/definition
identity, pruning, rollback, limit boundaries, timeout, cancellation and
destination preservation.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import re
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PASS = 0
FAIL = 0
RESULTS: list[dict] = []


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    ok = bool(condition)
    RESULTS.append({"name": name, "ok": ok, "detail": str(detail)[:1000]})
    if ok:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {detail}")


def run(mad: Path, args: list[str], cwd: Path, env: dict | None = None, timeout: int = 120) -> subprocess.CompletedProcess:
    full_env = dict(os.environ)
    full_env["MAD_CLI_MESSAGES"] = str(Path(__file__).resolve().parents[2] / "CLI" / "Resources" / "Messages.json")
    if env:
        full_env.update(env)
    return subprocess.run([str(mad), *args], cwd=str(cwd), capture_output=True, text=True,
                          env=full_env, timeout=timeout)


def run_json(mad: Path, args: list[str], cwd: Path, env: dict | None = None,
             expect_exit: int | None = 0) -> tuple[subprocess.CompletedProcess, dict]:
    proc = run(mad, args, cwd, env=env)
    try:
        payload = json.loads(proc.stdout)
    except Exception:
        payload = {"__raw__": proc.stdout[:1000], "__stderr__": proc.stderr[:1000]}
    if expect_exit is not None:
        check(f"{args[0]} {' '.join(args[1:3])} exit={expect_exit}", proc.returncode == expect_exit,
              f"exit {proc.returncode}: {proc.stdout[:300]} {proc.stderr[:300]}")
    return proc, payload


def valid_generation(value: object) -> bool:
    return (isinstance(value, str)
            and bool(re.fullmatch(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}",
                                  value.strip())))


def safe_read_bytes(path: Path, label: str) -> bytes:
    try:
        return path.read_bytes()
    except Exception as exc:
        check(f"{label} readable", False, f"{type(exc).__name__}: {exc}")
        return b""


def safe_read_text(path: Path, label: str) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except Exception as exc:
        check(f"{label} readable", False, f"{type(exc).__name__}: {exc}")
        return ""


def json_or_fail(proc: subprocess.CompletedProcess, label: str) -> dict:
    try:
        payload = json.loads(proc.stdout)
        if isinstance(payload, dict):
            return payload
    except Exception:
        pass
    check(f"{label} returns a JSON object", False,
          f"rc={proc.returncode} out={proc.stdout[:300]} err={proc.stderr[:200]}")
    return {}


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def rows(payload: dict) -> list[tuple]:
    return [tuple(r) for r in payload.get("rows") or []]


def inspect_state(mad: Path, doc: Path, work: Path) -> dict:
    _, payload = run_json(mad, ["inspect", str(doc), "--json"], work)
    document = payload.get("document") or {}
    queries = document.get("queries") or []
    root = next((q for q in queries if q.get("isRoot")), queries[0] if queries else {})
    return {
        "queryId": root.get("id"),
        "queryName": root.get("name"),
        "outputs": root.get("outputKeys"),
        "endpoints": [(q.get("name"), (q.get("endpoint") or {}).get("file"),
                       q.get("endpointSHA256")) for q in queries],
        "document": document,
        "raw": payload,
    }


def definition_digest(mad: Path, doc: Path, work: Path) -> str:
    emitted = work / f"{doc.name}.definition.madql"
    run_json(mad, ["madql", "emit", str(doc), "--out", str(emitted), "--json"], work)
    return sha256(emitted) if emitted.exists() else ""


def make_doc(mad: Path, work: Path, program: Path, bindings: Path, name: str) -> Path:
    doc = work / name
    run_json(mad, ["madql", "save", str(program), "--bindings", str(bindings), "--live",
                   "--out", str(doc), "--json"], work)
    return doc


def sentinel_export_verdict(rc: int, payload: dict, dest: Path, sentinel: bytes,
                            original: bytes | None) -> tuple[bool, str, bytes | None]:
    after = dest.read_bytes() if dest.exists() else None
    if rc == 0:
        if payload.get("ok") is not True or after is None:
            return False, "success without output", after
        if original is not None and after != original:
            return False, "retained export bytes differ from reviewed original", after
        if original is None and not after:
            return False, "unexpected empty success", after
        return True, "retained exact bytes", after
    code = (payload.get("error") or {}).get("code")
    if code != "E_GENERATION":
        return False, f"refusal code {code!r} != E_GENERATION", after
    if after != sentinel:
        return False, "refused export changed or removed destination", after
    if payload.get("rows") or payload.get("columns"):
        return False, "refused export returned data", after
    return True, "refused E_GENERATION preserving sentinel", after


def serve_hold_check(mad: Path, doc: Path, work: Path) -> None:
    class Client:
        def __init__(self):
            self.proc = subprocess.Popen([str(mad), "serve"], cwd=str(work),
                                         stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                         stderr=subprocess.PIPE, text=True, bufsize=1)
            self.next_id = 0
        def request(self, method: str, params=None):
            self.next_id += 1
            self.proc.stdin.write(json.dumps({"id": self.next_id, "method": method, "params": params or {}}) + "\n")
            self.proc.stdin.flush()
            line = self.proc.stdout.readline()
            if not line:
                raise AssertionError(self.proc.stderr.read())
            return json.loads(line)
        def close(self):
            try:
                self.request("shutdown")
                self.proc.wait(timeout=10)
            except Exception:
                self.proc.kill()

    # doc is currently published for minimumInvoice=101 (A).
    client = Client()
    try:
        opened = client.request("open", {"path": str(doc)})
        check("serve reviewed handle opens parameterized plan", opened.get("ok") is True, opened)
        handle = opened["result"]["handle"]
        reviewed = client.request("node-result", {"handle": handle, "params": {"minimumInvoice": 101}})
        check("serve reviewed A result has seven exact rows",
              reviewed.get("ok") is True and reviewed["result"].get("rowCount") == 7, reviewed)
        reviewed_gen = reviewed["result"].get("generation")
        reviewed_export = client.request("export", {"handle": handle, "format": "csv",
                                                    "generation": reviewed_gen,
                                                    "params": {"minimumInvoice": 101}})
        reviewed_data = (reviewed_export.get("result") or {}).get("data")
        check("serve reviewed A export returns reviewed CSV bytes",
              reviewed_export.get("ok") is True and isinstance(reviewed_data, str)
              and "Again" in reviewed_data and "Beta" not in reviewed_data, reviewed_export)
        proc_b = run(mad, ["refresh", str(doc), "--param", "minimumInvoice=102", "--json"], work)
        payload_b = json.loads(proc_b.stdout) if proc_b.returncode == 0 else {}
        check("serve external process publishes parameter B binding",
              proc_b.returncode == 0 and payload_b.get("published") is True
              and valid_generation((payload_b.get("available") or {}).get("generation")), proc_b.stdout[:300])
        held_a = client.request("node-result", {"handle": handle, "params": {"minimumInvoice": 101}})
        check("serve held reviewed A remains exact after external B publication",
              held_a.get("ok") is True and held_a["result"].get("rowCount") == 7
              and held_a["result"].get("generation") == reviewed["result"].get("generation"), held_a)
        wrong_binding = client.request("node-result", {"handle": handle, "params": {"minimumInvoice": 102}})
        wb_err = wrong_binding.get("error") or {}
        check("serve held handle refuses different parameter binding",
              wrong_binding.get("ok") is False and wb_err.get("code") == 4
              and "parameter values" in str(wb_err.get("message", "")), wrong_binding)
        proc_c = run(mad, ["refresh", str(doc), "--param", "minimumInvoice=104", "--json"], work)
        payload_c = json.loads(proc_c.stdout) if proc_c.returncode == 0 else {}
        check("serve external process publishes parameter C binding",
              proc_c.returncode == 0 and payload_c.get("published") is True
              and valid_generation((payload_c.get("available") or {}).get("generation")), proc_c.stdout[:300])
        held_a2 = client.request("node-result", {"handle": handle, "params": {"minimumInvoice": 101}})
        check("serve held reviewed A remains exact after external C publication",
              held_a2.get("ok") is True and held_a2["result"].get("rowCount") == 7
              and held_a2["result"].get("generation") == reviewed["result"].get("generation"), held_a2)
        wrong_c = client.request("node-result", {"handle": handle, "params": {"minimumInvoice": 104}})
        wc_err = wrong_c.get("error") or {}
        check("serve held handle never substitutes C for A",
              wrong_c.get("ok") is False and wc_err.get("code") == 4
              and "parameter values" in str(wc_err.get("message", "")), wrong_c)
        held_export = client.request("export", {"handle": handle, "format": "csv",
                                                "generation": reviewed_gen,
                                                "params": {"minimumInvoice": 101}})
        check("serve held handle exports reviewed A exactly after B and C publications",
              held_export.get("ok") is True and (held_export.get("result") or {}).get("data") == reviewed_data, held_export)
        bad_export = client.request("export", {"handle": handle, "format": "csv",
                                               "generation": reviewed_gen,
                                               "params": {"minimumInvoice": 102}})
        be_err = bad_export.get("error") or {}
        check("serve held handle refuses export with different parameter binding",
              bad_export.get("ok") is False and be_err.get("code") == 4
              and "parameter values" in str(be_err.get("message", "")), bad_export)
    finally:
        client.close()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mad", required=True)
    ap.add_argument("--report")
    args = ap.parse_args()
    mad = Path(args.mad).resolve()
    work = Path(tempfile.mkdtemp(prefix="mad-stage3d-pub-"))
    evidence: dict = {"boundaries": {}, "timeout": {}, "cancel": {}, "checks": RESULTS}
    try:
        sales = work / "sales.sqlite"
        web = work / "web.sqlite"
        north = work / "north.sqlite"
        south = work / "south.sqlite"
        con = sqlite3.connect(str(sales))
        con.executescript("""
CREATE TABLE InvoiceHeader(InvoiceId INTEGER PRIMARY KEY, CustomerId INTEGER);
CREATE TABLE InvoiceRows(InvoiceId INTEGER, LineNo INTEGER, Product TEXT, AmountCents INTEGER, PRIMARY KEY(InvoiceId, LineNo));
INSERT INTO InvoiceHeader VALUES (101,1),(102,2),(103,3),(104,4);
INSERT INTO InvoiceRows VALUES (101,1,'Pen',1000),(101,2,'Pad',500),(102,1,'Ink',2500),(103,1,'Clip',700),(104,1,'Box',300);
""")
        con.commit(); con.close()
        con = sqlite3.connect(str(web))
        con.executescript("""
CREATE TABLE Customer(CustomerId INTEGER PRIMARY KEY, Email TEXT);
CREATE TABLE Reviews(ReviewId INTEGER PRIMARY KEY, CustomerId INTEGER, Review TEXT);
INSERT INTO Customer VALUES (1,'one@example.test'),(2,'two@example.test'),(4,'four@example.test');
INSERT INTO Reviews VALUES (11,1,'Good'),(12,1,'Again'),(41,4,'Good');
""")
        con.commit(); con.close()
        con = sqlite3.connect(str(north))
        con.executescript("CREATE TABLE Invoices(InvoiceId INTEGER, AmountCents INTEGER); INSERT INTO Invoices VALUES (1,1000),(2,2000),(3,NULL);")
        con.commit(); con.close()
        con = sqlite3.connect(str(south))
        con.executescript("CREATE TABLE Invoices(InvoiceId INTEGER, AmountCents INTEGER); INSERT INTO Invoices VALUES (1,1000),(4,500),(3,NULL);")
        con.commit(); con.close()
        bind_direct = work / "bind-direct.json"
        bind_direct.write_text(json.dumps({
            "sales": {"driver": "sqlite3", "file": str(sales)},
            "web": {"driver": "sqlite3", "file": str(web)}}, indent="\t") + "\n")
        bind_compound = work / "bind-compound.json"
        bind_compound.write_text(json.dumps({
            "north": {"driver": "sqlite3", "file": str(north)},
            "south": {"driver": "sqlite3", "file": str(south)}}, indent="\t") + "\n")
        direct_program = work / "direct.madql"
        direct_program.write_text("""SELECT
    h.InvoiceId AS InvoiceId,
    r.LineNo AS LineNo,
    r.Product AS Product,
    r.AmountCents AS AmountCents,
    c.Email AS Email,
    v.ReviewId AS ReviewId,
    v.Review AS Review
FROM sales.InvoiceHeader AS h
INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId
LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId
LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId
ORDER BY h.InvoiceId, r.LineNo, v.ReviewId;
""")
        compound_program = work / "compound.madql"
        compound_program.write_text("""SELECT InvoiceId AS InvoiceId, AmountCents AS AmountCents FROM north.Invoices
UNION
SELECT InvoiceId AS InvoiceId, AmountCents AS AmountCents FROM south.Invoices
ORDER BY InvoiceId;
""")
        param_program = work / "param.madql"
        param_program.write_text("""PARAMETER minimumInvoice INTEGER;
SELECT
    h.InvoiceId AS InvoiceId,
    r.LineNo AS LineNo,
    r.Product AS Product,
    c.Email AS Email,
    v.Review AS Review
FROM sales.InvoiceHeader AS h
INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId
LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId
LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId
WHERE h.InvoiceId >= :minimumInvoice
ORDER BY h.InvoiceId, r.LineNo, v.ReviewId;
""")
        def direct_rows(review12: str) -> list[tuple]:
            return [(101, 1, "Pen", 1000, "one@example.test", 11, "Good"),
                    (101, 1, "Pen", 1000, "one@example.test", 12, review12),
                    (101, 2, "Pad", 500, "one@example.test", 11, "Good"),
                    (101, 2, "Pad", 500, "one@example.test", 12, review12),
                    (102, 1, "Ink", 2500, "two@example.test", None, None),
                    (103, 1, "Clip", 700, None, None, None),
                    (104, 1, "Box", 300, "four@example.test", 41, "Good")]
        def set_review(value: str) -> None:
            c = sqlite3.connect(str(web))
            c.execute("UPDATE Reviews SET Review=? WHERE ReviewId=12", (value,))
            c.commit(); c.close()
        def set_compound(south4: int, north2: int) -> None:
            c = sqlite3.connect(str(south)); c.execute("UPDATE Invoices SET AmountCents=? WHERE InvoiceId=4", (south4,)); c.commit(); c.close()
            c = sqlite3.connect(str(north)); c.execute("UPDATE Invoices SET AmountCents=? WHERE InvoiceId=2", (north2,)); c.commit(); c.close()
        def compound_rows() -> list[tuple]:
            c = sqlite3.connect(str(south)); s4 = c.execute("SELECT AmountCents FROM Invoices WHERE InvoiceId=4").fetchone()[0]; c.close()
            c = sqlite3.connect(str(north)); n2 = c.execute("SELECT AmountCents FROM Invoices WHERE InvoiceId=2").fetchone()[0]; c.close()
            return [(1, 1000), (2, n2), (3, None), (4, s4)]

        # ---------------- direct saved plan ----------------
        direct_doc = make_doc(mad, work, direct_program, bind_direct, "direct.mad")
        direct_doc_bytes = direct_doc.read_bytes()
        direct_def_hash = definition_digest(mad, direct_doc, work)
        direct_inspect = inspect_state(mad, direct_doc, work)
        check("direct plan saves, emits and validates",
              bool(direct_def_hash) and run(mad, ["validate", str(direct_doc), "--json"], work).returncode == 0,
              direct_inspect["raw"].get("ok"))
        check("negative control: generation validator rejects missing/empty or malformed tokens",
              not any(valid_generation(v) for v in (None, "", "  ", 0, "None", "short", "not-a-uuid-1234"))
              and valid_generation("05A48C1E-F468-46C3-A133-593D9B070302"))
        _, rA = run_json(mad, ["refresh", str(direct_doc), "--json"], work)
        gA = (rA.get("available") or {}).get("generation")
        check("direct refresh A publishes valid generation", rA.get("ok") is True and rA.get("published") is True and valid_generation(gA), rA)
        _, resA = run_json(mad, ["result", str(direct_doc), "--generation", gA, "--json"], work)
        check("direct result A exact rows/node/generation",
              rows(resA) == direct_rows("Again") and resA.get("generation") == gA
              and resA.get("query") == direct_inspect["queryId"], resA)
        _, qres = run_json(mad, ["result", str(direct_doc), "--generation", gA, "--query", str(direct_inspect["queryId"]), "--json"], work)
        check("direct node selection by saved query id matches A",
              rows(qres) == direct_rows("Again") and qres.get("query") == direct_inspect["queryId"], qres)
        _, badq = run_json(mad, ["result", str(direct_doc), "--generation", gA, "--query", "9999", "--json"], work, expect_exit=None)
        check("direct wrong node id refused E_REFERENCE",
              badq.get("ok") is False and (badq.get("error") or {}).get("code") == "E_REFERENCE", badq)
        pinned_a = work / "direct-A.csv"
        run_json(mad, ["export", str(direct_doc), "--format", "csv", "--generation", gA, "--deterministic", "--out", str(pinned_a), "--json"], work)
        pinned_a_bytes = safe_read_bytes(pinned_a, "direct pinned A export")
        check("direct pinned A CSV nonempty exact snapshot", b"Again" in pinned_a_bytes and b"Updated" not in pinned_a_bytes, pinned_a_bytes[:120])

        set_review("Beta")
        _, rB = run_json(mad, ["refresh", str(direct_doc), "--json"], work)
        gB = (rB.get("available") or {}).get("generation")
        check("direct refresh B publishes distinct valid generation",
              rB.get("ok") is True and rB.get("published") is True and valid_generation(gB) and gB != gA, rB)
        _, resB = run_json(mad, ["result", str(direct_doc), "--generation", gB, "--json"], work)
        check("direct result B exact rows and no A substitution",
              rows(resB) == direct_rows("Beta") and resB.get("generation") == gB, resB)
        check("direct refresh B keeps document bytes, definition and bindings unchanged",
              direct_doc.read_bytes() == direct_doc_bytes and definition_digest(mad, direct_doc, work) == direct_def_hash
              and inspect_state(mad, direct_doc, work)["endpoints"] == direct_inspect["endpoints"])
        dest = work / "pinned-A-after-B.csv"
        sentinel = b"PINNED-SENTINEL-AFTER-B\n"
        dest.write_bytes(sentinel)
        p_pin = run(mad, ["export", str(direct_doc), "--format", "csv", "--generation", gA,
                          "--deterministic", "--out", str(dest), "--json"], work)
        try: pay = json.loads(p_pin.stdout)
        except Exception: pay = {}
        ok, why, after = sentinel_export_verdict(p_pin.returncode, pay, dest, sentinel, pinned_a_bytes)
        check("direct pinned A after B exact export or E_GENERATION refusal with sentinel preserved", ok, f"{why} rc={p_pin.returncode}")
        wrong_token = "00000000-0000-4000-8000-000000000000"
        dest2 = work / "wrong-token.csv"; dest2.write_bytes(sentinel)
        p_wrong = run(mad, ["export", str(direct_doc), "--format", "csv", "--generation", wrong_token,
                            "--deterministic", "--out", str(dest2), "--json"], work)
        try: payw = json.loads(p_wrong.stdout)
        except Exception: payw = {}
        okw = (p_wrong.returncode != 0 and (payw.get("error") or {}).get("code") == "E_GENERATION"
               and dest2.read_bytes() == sentinel and not payw.get("rows") and not payw.get("columns"))
        check("direct wrong/expired generation token refused E_GENERATION preserving sentinel", okw,
              f"rc={p_wrong.returncode} {payw.get('error')}")

        set_review("Gamma")
        _, rC = run_json(mad, ["refresh", str(direct_doc), "--json"], work)
        gC = (rC.get("available") or {}).get("generation")
        check("direct refresh C publishes third distinct valid generation",
              rC.get("ok") is True and rC.get("published") is True and valid_generation(gC) and len({gA, gB, gC}) == 3, rC)
        _, resC = run_json(mad, ["result", str(direct_doc), "--generation", gC, "--json"], work)
        check("direct result C exact rows and no A/B substitution",
              rows(resC) == direct_rows("Gamma") and resC.get("generation") == gC, resC)
        for label, old_gen, old_rows in (("A", gA, direct_rows("Again")), ("B", gB, direct_rows("Beta"))):
            d = work / f"pinned-{label}-after-C.csv"; d.write_bytes(sentinel)
            p = run(mad, ["export", str(direct_doc), "--format", "csv", "--generation", old_gen,
                          "--deterministic", "--out", str(d), "--json"], work)
            try: pj = json.loads(p.stdout)
            except Exception: pj = {}
            orig = pinned_a_bytes if label == "A" else None
            ok, why, after = sentinel_export_verdict(p.returncode, pj, d, sentinel, orig)
            if label == "B" and p.returncode == 0 and ok:
                check(f"direct pinned {label} after C retained snapshot contains Beta only",
                      b"Beta" in (after or b"") and b"Gamma" not in (after or b"") and b"Again" not in (after or b""), why)
            else:
                check(f"direct pinned {label} after C exact retained A bytes or E_GENERATION refusal", ok, f"{why} rc={p.returncode}")
        # pruning bounded + foreign preserved
        cache = inspect_state(mad, direct_doc, work)["raw"].get("cache", {}).get("path")
        cache_dir = Path(cache).parent if cache else None
        if cache_dir and cache_dir.is_dir():
            foreign = cache_dir / "foreign-notes.maddb"; foreign.write_text("keep\n")
            for _ in range(3):
                run_json(mad, ["refresh", str(direct_doc), "--json"], work)
            gen_re = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")
            gen_files = [p for p in cache_dir.iterdir() if p.is_file()
                         and p.suffix in (".maddb", ".mdcache") and gen_re.match(p.stem)]
            check("direct pruning keeps generation cache bounded and foreign entry intact",
                  len([p for p in gen_files if p.suffix == ".maddb"]) <= 2
                  and len(gen_files) <= 4 and foreign.read_text() == "keep\n", [p.name for p in gen_files])
            foreign.unlink(missing_ok=True)
        p_inspect, inspect_payload = run_json(mad, ["inspect", str(direct_doc), "--json"], work, expect_exit=None)
        gLatest = (inspect_payload.get("cache") or {}).get("generation")
        check("direct current generation readable after pruning", valid_generation(gLatest), gLatest)

        # failed refresh rollback and retry
        state_before_fail = direct_doc.read_bytes()
        res_before_fail = run(mad, ["result", str(direct_doc), "--json"], work)
        gen_before_fail = json.loads(res_before_fail.stdout).get("generation") if res_before_fail.returncode == 0 else None
        fail_envs = [("MAD_CLI_TEST_FAIL_REFRESH", "injected refresh"), ("MAD_CLI_TEST_FAIL_RECEIPT", "receipt rollback"),
                     ("MAD_CLI_TEST_FAIL_RETAINED_MAP", "retained-map rollback")]
        for env_name, label in fail_envs:
            p_fail, pf = run_json(mad, ["refresh", str(direct_doc), "--json"], work, env={env_name: "1"}, expect_exit=None)
            still = run(mad, ["result", str(direct_doc), "--json"], work)
            check(f"direct failed refresh ({label}) reports failure, preserves document bytes and prior generation",
                  p_fail.returncode != 0 and pf.get("ok") is False and pf.get("published") is False
                  and direct_doc.read_bytes() == state_before_fail
                  and still.returncode == 0 and still.stdout == res_before_fail.stdout
                  and valid_generation(gen_before_fail), f"rc={p_fail.returncode} {pf.get('error')}")
        p_retry, pr = run_json(mad, ["refresh", str(direct_doc), "--json"], work)
        gRetry = (pr.get("available") or {}).get("generation")
        check("direct retry publishes a new valid generation with exact rows",
              p_retry.returncode == 0 and pr.get("published") is True and valid_generation(gRetry)
              and gRetry != gen_before_fail, pr)
        _, resRetry = run_json(mad, ["result", str(direct_doc), "--generation", gRetry, "--json"], work)
        check("direct retry result exact Gamma rows", rows(resRetry) == direct_rows("Gamma") and resRetry.get("generation") == gRetry, resRetry)

        # destination failure on pinned export
        dest_fail = work / "direct-fail-export.csv"; dest_fail.write_bytes(sentinel)
        doc_before_export_fail = direct_doc.read_bytes()
        p_efail = run(mad, ["export", str(direct_doc), "--format", "csv", "--generation", gRetry,
                            "--deterministic", "--out", str(dest_fail), "--json"], work,
                      env={"MAD_CLI_TEST_FAIL_EXPORT": "1"})
        try: pef = json.loads(p_efail.stdout)
        except Exception: pef = {}
        staging = [p.name for p in work.iterdir() if p.name.startswith(".mad-export-")]
        check("direct destination failure preserves sentinel, leaves no staging and document unchanged",
              p_efail.returncode != 0 and (pef.get("error") or {}).get("code") == "E_OUTPUT"
              and dest_fail.read_bytes() == sentinel and not staging
              and direct_doc.read_bytes() == doc_before_export_fail,
              f"rc={p_efail.returncode} staging={staging}")

        # ---------------- compound language-v2 saved plan ----------------
        compound_doc = make_doc(mad, work, compound_program, bind_compound, "compound.mad")
        compound_doc_bytes = compound_doc.read_bytes()
        compound_emit = work / "compound.emitted.madql"
        run_json(mad, ["madql", "emit", str(compound_doc), "--out", str(compound_emit), "--json"], work)
        compound_def_hash = sha256(compound_emit) if compound_emit.exists() else ""
        compound_inspect = inspect_state(mad, compound_doc, work)
        check("compound plan emits UNION and validates",
              "UNION" in safe_read_text(compound_emit, "compound emit")
              and bool(compound_def_hash)
              and run(mad, ["validate", str(compound_doc), "--json"], work).returncode == 0)
        _, cA = run_json(mad, ["refresh", str(compound_doc), "--json"], work)
        cgA = (cA.get("available") or {}).get("generation")
        _, cresA = run_json(mad, ["result", str(compound_doc), "--generation", cgA, "--json"], work)
        check("compound refresh/result A exact", cA.get("published") is True and valid_generation(cgA)
              and rows(cresA) == compound_rows() and cresA.get("query") == compound_inspect["queryId"], cresA)
        cpinned = work / "compound-A.csv"
        run_json(mad, ["export", str(compound_doc), "--format", "csv", "--generation", cgA,
                       "--deterministic", "--out", str(cpinned), "--json"], work)
        cpinned_bytes = safe_read_bytes(cpinned, "compound pinned A export")
        set_compound(600, 2000)
        _, cB = run_json(mad, ["refresh", str(compound_doc), "--json"], work)
        cgB = (cB.get("available") or {}).get("generation")
        _, cresB = run_json(mad, ["result", str(compound_doc), "--generation", cgB, "--json"], work)
        check("compound refresh B distinct generation exact rows",
              cB.get("published") is True and valid_generation(cgB) and cgB != cgA
              and rows(cresB) == compound_rows() and compound_doc.read_bytes() == compound_doc_bytes
              and definition_digest(mad, compound_doc, work) == compound_def_hash, cresB)
        set_compound(700, 2500)
        _, cC = run_json(mad, ["refresh", str(compound_doc), "--json"], work)
        cgC = (cC.get("available") or {}).get("generation")
        _, cresC = run_json(mad, ["result", str(compound_doc), "--generation", cgC, "--json"], work)
        check("compound refresh C third distinct generation exact rows",
              cC.get("published") is True and valid_generation(cgC) and len({cgA, cgB, cgC}) == 3
              and rows(cresC) == compound_rows()
              and inspect_state(mad, compound_doc, work)["endpoints"] == compound_inspect["endpoints"], cresC)
        cdes = work / "compound-pinned-A-after-C.csv"; cdes.write_bytes(sentinel)
        pcp = run(mad, ["export", str(compound_doc), "--format", "csv", "--generation", cgA,
                        "--deterministic", "--out", str(cdes), "--json"], work)
        try: pcpj = json.loads(pcp.stdout)
        except Exception: pcpj = {}
        cok, cwhy, cafter = sentinel_export_verdict(pcp.returncode, pcpj, cdes, sentinel, cpinned_bytes)
        check("compound pinned A after C exact retained bytes or E_GENERATION sentinel preserved", cok, f"{cwhy} rc={pcp.returncode}")
        # compound failure rollback and retry
        c_before_fail = compound_doc.read_bytes()
        c_res_before = run(mad, ["result", str(compound_doc), "--json"], work)
        cfail, cpf = run_json(mad, ["refresh", str(compound_doc), "--json"], work,
                              env={"MAD_CLI_TEST_FAIL_RECEIPT": "1"}, expect_exit=None)
        cstill = run(mad, ["result", str(compound_doc), "--json"], work)
        check("compound failed refresh preserves document bytes and prior exact result",
              cfail.returncode != 0 and cpf.get("published") is False
              and compound_doc.read_bytes() == c_before_fail and cstill.stdout == c_res_before.stdout
              and rows(cresC) == compound_rows(), cpf)
        cretry, crp = run_json(mad, ["refresh", str(compound_doc), "--json"], work)
        cgR = (crp.get("available") or {}).get("generation")
        _, cresR = run_json(mad, ["result", str(compound_doc), "--generation", cgR, "--json"], work)
        check("compound retry publishes new generation with exact rows",
              cretry.returncode == 0 and crp.get("published") is True and valid_generation(cgR)
              and cgR != cgC and rows(cresR) == compound_rows(), crp)
        # fresh process result after retry
        fresh = run(mad, ["result", str(compound_doc), "--json"], work)
        fresh_payload = json_or_fail(fresh, "compound fresh result") if fresh.returncode == 0 else {}
        check("compound fresh process reads current exact generation",
              fresh.returncode == 0 and fresh_payload.get("generation") == cgR
              and rows(fresh_payload) == compound_rows(), fresh_payload.get("generation"))

        # ---------------- parameterized saved plan ----------------
        set_review("Again")
        param_doc = make_doc(mad, work, param_program, bind_direct, "param.mad")
        param_doc_bytes = param_doc.read_bytes()
        param_def_hash = definition_digest(mad, param_doc, work)
        param_inspect = inspect_state(mad, param_doc, work)
        def param_rows(minimum: int) -> list[tuple]:
            return [(101, 1, "Pen", "one@example.test", "Good"), (101, 1, "Pen", "one@example.test", "Again"),
                    (101, 2, "Pad", "one@example.test", "Good"), (101, 2, "Pad", "one@example.test", "Again"),
                    (102, 1, "Ink", "two@example.test", None), (103, 1, "Clip", None, None),
                    (104, 1, "Box", "four@example.test", "Good")] if minimum <= 101 else (
                    [(102, 1, "Ink", "two@example.test", None), (103, 1, "Clip", None, None), (104, 1, "Box", "four@example.test", "Good")]
                    if minimum <= 102 else [(104, 1, "Box", "four@example.test", "Good")])
        _, pA = run_json(mad, ["refresh", str(param_doc), "--param", "minimumInvoice=101", "--json"], work)
        pgA = (pA.get("available") or {}).get("generation")
        check("parameterized refresh A publishes valid generation", pA.get("published") is True and valid_generation(pgA), pA)
        _, presA = run_json(mad, ["result", str(param_doc), "--param", "minimumInvoice=101", "--generation", pgA, "--json"], work)
        check("parameterized result A exact rows, node, generation",
              rows(presA) == param_rows(101) and presA.get("generation") == pgA
              and presA.get("query") == param_inspect["queryId"], presA)
        ppinned = work / "param-A.csv"
        run_json(mad, ["export", str(param_doc), "--format", "csv", "--param", "minimumInvoice=101",
                       "--generation", pgA, "--deterministic", "--out", str(ppinned), "--json"], work)
        ppinned_bytes = safe_read_bytes(ppinned, "parameterized pinned A export")
        # wrong binding on A
        pdest = work / "param-wrong-binding.csv"; pdest.write_bytes(sentinel)
        pwrong = run(mad, ["export", str(param_doc), "--format", "csv", "--param", "minimumInvoice=102",
                           "--generation", pgA, "--deterministic", "--out", str(pdest), "--json"], work)
        try: pwrongj = json.loads(pwrong.stdout)
        except Exception: pwrongj = {}
        wok = (pwrong.returncode != 0 and (pwrongj.get("error") or {}).get("code") == "E_GENERATION"
               and pdest.read_bytes() == sentinel and not pwrongj.get("rows") and not pwrongj.get("columns"))
        check("parameter wrong binding refused E_GENERATION preserving sentinel", wok,
              f"rc={pwrong.returncode} {pwrongj.get('error')}")
        _, pB = run_json(mad, ["refresh", str(param_doc), "--param", "minimumInvoice=102", "--json"], work)
        pgB = (pB.get("available") or {}).get("generation")
        _, presB = run_json(mad, ["result", str(param_doc), "--param", "minimumInvoice=102", "--generation", pgB, "--json"], work)
        check("parameterized refresh B distinct generation and exact rows",
              pB.get("published") is True and valid_generation(pgB) and pgB != pgA
              and rows(presB) == param_rows(102) and param_doc.read_bytes() == param_doc_bytes
              and definition_digest(mad, param_doc, work) == param_def_hash, presB)
        # old pin A after B must not substitute B
        adest = work / "param-A-after-B.csv"; adest.write_bytes(sentinel)
        pa = run(mad, ["export", str(param_doc), "--format", "csv", "--param", "minimumInvoice=101",
                       "--generation", pgA, "--deterministic", "--out", str(adest), "--json"], work)
        try: paj = json.loads(pa.stdout)
        except Exception: paj = {}
        aok, awhy, _ = sentinel_export_verdict(pa.returncode, paj, adest, sentinel, ppinned_bytes)
        check("parameter pinned A after B exact A bytes or E_GENERATION no B substitution", aok, f"{awhy} rc={pa.returncode}")
        # wrong binding with B generation
        bdest = work / "param-B-wrong-binding.csv"; bdest.write_bytes(sentinel)
        pb = run(mad, ["export", str(param_doc), "--format", "csv", "--param", "minimumInvoice=101",
                       "--generation", pgB, "--deterministic", "--out", str(bdest), "--json"], work)
        try: pbj = json.loads(pb.stdout)
        except Exception: pbj = {}
        bok = (pb.returncode != 0 and (pbj.get("error") or {}).get("code") == "E_GENERATION"
               and bdest.read_bytes() == sentinel and not pbj.get("rows") and not pbj.get("columns"))
        check("parameter wrong binding on B refused no substitution", bok,
              f"rc={pb.returncode} {pbj.get('error')}")
        _, pC = run_json(mad, ["refresh", str(param_doc), "--param", "minimumInvoice=104", "--json"], work)
        pgC = (pC.get("available") or {}).get("generation")
        _, presC = run_json(mad, ["result", str(param_doc), "--param", "minimumInvoice=104", "--generation", pgC, "--json"], work)
        check("parameterized refresh C third distinct generation one row",
              pC.get("published") is True and valid_generation(pgC) and len({pgA, pgB, pgC}) == 3
              and rows(presC) == param_rows(104), presC)
        fresh_p = run(mad, ["result", str(param_doc), "--param", "minimumInvoice=104", "--json"], work)
        fresh_payload = json_or_fail(fresh_p, "parameterized fresh result") if fresh_p.returncode == 0 else {}
        check("parameterized fresh process reads C exact",
              fresh_p.returncode == 0 and fresh_payload.get("generation") == pgC
              and rows(fresh_payload) == param_rows(104), fresh_payload)
        # serve held reviewed A while separate processes publish B and C
        _, resetA = run_json(mad, ["refresh", str(param_doc), "--param", "minimumInvoice=101", "--json"], work)
        reset_gen = (resetA.get("available") or {}).get("generation")
        check("parameterized reset A generation valid", resetA.get("published") is True and valid_generation(reset_gen), resetA)
        serve_hold_check(mad, param_doc, work)

        # Negative control: pinned export verdict rejects substitution/refusal sentinel loss.
        neg_rc = run(mad, ["result", str(param_doc), "--param", "minimumInvoice=104", "--generation", "00000000-0000-4000-8000-000000000000", "--json"], work)
        neg_payload = json.loads(neg_rc.stdout) if neg_rc.stdout.strip().startswith("{") else {}
        neg_sent = b"SENTINEL-NEG\n"
        neg_dest = work / "verdict-neg.csv"; neg_dest.write_bytes(neg_sent)
        # run an export expected to refuse and verify helper rejects a corrupted destination
        neg_exp = run(mad, ["export", str(param_doc), "--format", "csv", "--param", "minimumInvoice=104",
                            "--generation", "00000000-0000-4000-8000-000000000000", "--out", str(neg_dest), "--json"], work)
        try: neg_ep = json.loads(neg_exp.stdout)
        except Exception: neg_ep = {}
        neg_ok, _, _ = sentinel_export_verdict(neg_exp.returncode, neg_ep, neg_dest, neg_sent, None)
        neg_dest.write_bytes(b"SUBSTITUTED")
        neg_fail_ok, _, _ = sentinel_export_verdict(neg_exp.returncode, neg_ep, neg_dest, neg_sent, None)
        check("negative control: sentinel verdict accepts refusal and rejects substituted/lost sentinel",
              neg_ok and not neg_fail_ok and not neg_payload.get("rows") and neg_exp.returncode != 0)

        # ---------------- public limit boundaries ----------------
        budget_doc = make_doc(mad, work, direct_program, bind_direct, "budget.mad")
        # baseline data currently has review Beta and compound mutations; restore review Again for deterministic boundaries
        set_review("Again")
        b_bytes = safe_read_bytes(budget_doc, "budget document before boundaries")
        expected_budget_rows = direct_rows("Again")
        # Exact boundary constants are fixed by this deterministic 7-row fixture:
        # value bytes sum to 562 (the 7 rows' projected values and NULL markers);
        # temporary workspace passes at 49152 bytes (12 SQLite pages at 4096) and
        # refuses one byte lower.  Each refusal must keep the prior published
        # generation readable and the document/archive bytes unchanged.
        byte_limit = 562
        temp_limit = 49152

        def boundary_case(label: str, flag: str, at_value: int, prior_gen_check):
            at_proc, at_payload = run_json(
                mad, ["refresh", str(budget_doc), flag, str(at_value), "--json"], work, expect_exit=None)
            at_gen = (at_payload.get("available") or {}).get("generation")
            under_proc, under_payload = run_json(
                mad, ["refresh", str(budget_doc), flag, str(at_value - 1), "--json"], work, expect_exit=None)
            under_gen = (under_payload.get("available") or {}).get("generation")
            # Read the prior generation by token after the refusal.
            _, pinned = run_json(
                mad, ["result", str(budget_doc), "--generation", at_gen, "--json"], work, expect_exit=None)
            ok = (
                at_proc.returncode == 0 and at_payload.get("ok") is True
                and at_payload.get("published") is True and valid_generation(at_gen)
                and (prior_gen_check is None or at_gen != prior_gen_check)
                and under_proc.returncode != 0 and under_payload.get("ok") is False
                and under_payload.get("published") is False
                and (under_payload.get("error") or {}).get("code") == "E_LIMIT"
                and under_gen == at_gen
                and safe_read_bytes(budget_doc, "budget document after " + label) == b_bytes
                and pinned.get("generation") == at_gen
                and rows(pinned) == expected_budget_rows
            )
            check(f"public {label} limit at exact boundary {at_value} passes and one under refuses E_LIMIT preserving prior",
                  ok,
                  f"at={at_proc.returncode} under={under_proc.returncode} "
                  f"prior={at_gen} underGen={under_gen} err={under_payload.get('error')}")
            return at_gen, under_payload

        gen_row, br_fail_payload = boundary_case("row", "--max-rows", 7, None)
        gen_bytes, bb_under_payload = boundary_case("byte", "--max-bytes", byte_limit, gen_row)
        gen_temp, tb_under_payload = boundary_case("temporary", "--max-temp-bytes", temp_limit, gen_bytes)
        evidence["boundaries"] = {"rows": 7, "bytes": byte_limit, "temporaryBytes": temp_limit,
                                  "generations": [gen_row, gen_bytes, gen_temp],
                                  "rowUnderCode": (br_fail_payload.get("error") or {}).get("code"),
                                  "byteUnderCode": (bb_under_payload.get("error") or {}).get("code"),
                                  "tempUnderCode": (tb_under_payload.get("error") or {}).get("code")}

        # ---------------- timeout, SIGINT cancellation ----------------
        slow_db = work / "slow.sqlite"
        c = sqlite3.connect(str(slow_db))
        c.execute("CREATE TABLE t(id INTEGER PRIMARY KEY, pad TEXT)")
        c.executemany("INSERT INTO t VALUES (?,?)", [(i, "x" * 20) for i in range(1, 2001)])
        c.commit(); c.close()
        slow_bind = work / "slow-bindings.json"
        slow_bind.write_text(json.dumps({"s": {"driver": "sqlite3", "file": str(slow_db)}}, indent="\t") + "\n")
        slow_prog = work / "slow.madql"
        slow_prog.write_text("SELECT a.id AS left_id, b.id AS right_id FROM s.t AS a INNER JOIN s.t AS b ON a.id <= b.id;\n")
        t_proc, t_payload = run_json(mad, ["run", str(slow_prog), "--bindings", str(slow_bind), "--timeout-ms", "1", "--json"], work, expect_exit=None)
        check("timeout returns E_TIMEOUT with no rows/data",
              t_proc.returncode != 0 and t_payload.get("ok") is False
              and (t_payload.get("error") or {}).get("code") == "E_TIMEOUT"
              and not t_payload.get("rows"), f"rc={t_proc.returncode} {t_proc.stdout[:250]}")
        evidence["timeout"] = {"rc": t_proc.returncode, "code": (t_payload.get("error") or {}).get("code")}
        cpj = {}
        cproc = None
        if sys.platform == "win32":
            evidence["cancel"] = {"skipped": "POSIX SIGINT cancellation is not available on Windows"}
            print("skip SIGINT cancellation: POSIX-only cooperative signal path")
        else:
            trace = work / "cancel-trace.tsv"
            env = dict(os.environ)
            env["MAD_CLI_MESSAGES"] = str(Path(__file__).resolve().parents[2] / "CLI" / "Resources" / "Messages.json")
            env["MAD_CLI_TEST_TRACE"] = str(trace)
            cproc = subprocess.Popen([str(mad), "run", str(slow_prog), "--bindings", str(slow_bind), "--json"],
                                     cwd=str(work), env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            ready = False
            deadline = time.monotonic() + 15.0
            while time.monotonic() < deadline:
                if trace.exists() and "run-execute\t" in trace.read_text(encoding="utf-8", errors="replace"):
                    ready = True
                    break
                if cproc.poll() is not None:
                    break
                time.sleep(0.005)
            if not ready:
                if cproc.poll() is None:
                    cproc.kill()
                cout, cerr = cproc.communicate(timeout=10)
                check("SIGINT cancellation returns E_CANCELLED without rows/data", False,
                      f"run-execute ready marker missing: rc={cproc.returncode} out={cout[:200]} err={cerr[:150]}")
                cpj = {}
            elif cproc.poll() is not None:
                cout, cerr = cproc.communicate(timeout=10)
                check("SIGINT cancellation returns E_CANCELLED without rows/data", False,
                      f"process finished before SIGINT: rc={cproc.returncode} out={cout[:200]} err={cerr[:150]}")
                cpj = {}
            else:
                cproc.send_signal(signal.SIGINT)
                cout, cerr = cproc.communicate(timeout=30)
                try: cpj = json.loads(cout)
                except Exception: cpj = {}
                check("SIGINT cancellation returns E_CANCELLED without rows/data",
                      cproc.returncode == 130 and cpj.get("ok") is False
                      and (cpj.get("error") or {}).get("code") == "E_CANCELLED" and not cpj.get("rows"),
                      f"rc={cproc.returncode} out={cout[:250]} err={cerr[:150]}")
        if sys.platform != "win32":
            evidence["cancel"] = {"rc": cproc.returncode, "code": (cpj.get("error") or {}).get("code")}

        evidence["checks"] = RESULTS
        return 0 if FAIL == 0 else 1
    except Exception as exc:
        check("suite completed without unexpected exception", False, f"{type(exc).__name__}: {exc}")
        return 1
    finally:
        shutil.rmtree(work, ignore_errors=True)
        evidence["checks"] = RESULTS
        if args.report:
            Path(args.report).write_text(json.dumps(evidence, indent=2) + "\n")
        print(f"\nSTAGE3DPUB {PASS} passed, {FAIL} failed")


if __name__ == "__main__":
    raise SystemExit(main())
