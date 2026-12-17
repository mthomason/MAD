#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Serve parameter identity checks for revision-5 MADQL documents.

Verifies that a session preview (dirty definition + parameters) refuses a
node-result or in-memory export carrying different parameters, and that a
reviewed manifest retained across a later on-disk publication verifies the
effective request values before serving rows.
"""

from __future__ import annotations

import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile


class Client:
    def __init__(self, mad: str):
        self.proc = subprocess.Popen(
            [mad, "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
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


def make_document(mad: str, work: str, name: str) -> str:
    db = os.path.join(work, f"{name}.sqlite3")
    connection = sqlite3.connect(db)
    connection.executescript(
        "CREATE TABLE items(id INTEGER PRIMARY KEY, amount NUMERIC(10,2));"
        "INSERT INTO items VALUES (1,'10.00'),(2,'20.00'),(3,'30.00');")
    connection.commit()
    connection.close()
    bindings = os.path.join(work, f"{name}-bindings.json")
    with open(bindings, "w", encoding="utf-8") as handle:
        json.dump({"sales": {"driver": "sqlite3", "file": db}}, handle)
    program = os.path.join(work, f"{name}.madql")
    with open(program, "w", encoding="utf-8") as handle:
        handle.write("PARAMETER minimum INTEGER;\n"
                     "SELECT r.id AS id, r.amount AS amount FROM sales.items AS r "
                     "WHERE r.id >= :minimum ORDER BY r.id ASC;\n")
    schema = os.path.join(work, f"{name}-schema.json")
    document = os.path.join(work, f"{name}.mad")

    def run(*args):
        result = subprocess.run([mad] + list(args), capture_output=True, text=True)
        if result.returncode != 0:
            raise AssertionError(f"{args}: {result.returncode} {result.stdout} {result.stderr}")
        return result

    run("sources", "capture", "--bindings", bindings, "--source", "sales", "--out", schema, "--json")
    run("madql", "save", program, "--bindings", bindings, "--snapshot", schema, "--out", document, "--json")
    run("refresh", document, "--param", "minimum=1", "--json")
    return document


def session_preview_check(mad: str, work: str) -> None:
    document = make_document(mad, work, "preview")
    client = Client(mad)
    try:
        handle = client.request("open", {"path": document})["result"]["handle"]
        layout = client.request("layout-model", {"handle": handle})["result"]
        detail = next(section["id"] for section in layout["sections"] if section.get("title") == "Report Detail")
        height = next(section["height"] for section in layout["sections"] if section.get("title") == "Report Detail")
        assert client.request("set-section", {"handle": handle, "section": detail, "height": height + 10}).get("ok") is True
        preview = client.request("refresh", {"handle": handle, "params": {"minimum": 1}})
        assert preview.get("ok") is True and preview["result"].get("published") is False, preview
        generation = preview["result"]["generation"]
        bad = client.request("node-result", {"handle": handle, "params": {"minimum": 2}})
        assert bad.get("ok") is False, bad
        good = client.request("node-result", {"handle": handle, "params": {"minimum": 1}})
        assert good.get("ok") is True and good["result"]["rowCount"] == 3, good
        bad_export = client.request("export", {"handle": handle, "format": "csv",
                                               "generation": generation, "params": {"minimum": 2}})
        assert bad_export.get("ok") is False, bad_export
        good_export = client.request("export", {"handle": handle, "format": "csv",
                                                "generation": generation, "params": {"minimum": 1}})
        assert good_export.get("ok") is True, good_export
    finally:
        client.close()


def reviewed_manifest_check(mad: str, work: str) -> None:
    document = make_document(mad, work, "reviewed")
    client = Client(mad)
    try:
        handle = client.request("open", {"path": document})["result"]["handle"]
        first = client.request("node-result", {"handle": handle, "params": {"minimum": 1}})
        assert first.get("ok") is True and first["result"]["rowCount"] == 3, first
        refreshed = subprocess.run([mad, "refresh", document, "--param", "minimum=2", "--json"],
                                   capture_output=True, text=True)
        assert refreshed.returncode == 0, (refreshed.stdout, refreshed.stderr)
        bad = client.request("node-result", {"handle": handle, "params": {"minimum": 3}})
        assert bad.get("ok") is False, bad
        # The newly published disk binding must not be adopted while this session
        # still holds the previously reviewed rows: asking for minimum=2 after the
        # external refresh has to fail closed rather than return the old rows under
        # the new binding.
        disk_binding = client.request("node-result", {"handle": handle, "params": {"minimum": 2}})
        assert disk_binding.get("ok") is False and (disk_binding.get("error") or {}).get("code") == 4, disk_binding
        reviewed = client.request("node-result", {"handle": handle, "params": {"minimum": 1}})
        assert reviewed.get("ok") is True and reviewed["result"]["rowCount"] == 3, reviewed
    finally:
        client.close()


def main(argv=None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) != 1:
        print("usage: serve-parameter-identity.py path-to-mad", file=sys.stderr)
        return 2
    mad = os.path.abspath(args[0])
    work = tempfile.mkdtemp(prefix="mad-serve-param-")
    try:
        session_preview_check(mad, work)
        reviewed_manifest_check(mad, work)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print("SERVEPARAM passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
