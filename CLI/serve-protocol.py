#!/usr/bin/env python3
#  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  serve-protocol.py -- drive `mad serve`'s newline-delimited JSON protocol end to
#  end, asserting the query-scoped contract in
#  docs/project/design/MAD_COMPOSITION_NODE_VIEW.md §3.3-3.4b and §0.
#
#  It spawns `mad serve`, converts the London fixture to a composition (one composing
#  root over one leaf), then walks the scoped methods: describe, layout-model and the
#  nine mutations, query-model, node-result, and export with `query`, before and after
#  a refresh, plus the error answers (unknown query, SQL editing on a composed node,
#  and a non-root json-report).  It also builds a two-source SQLite composition and
#  refreshes it with one `sourceCredentials` entry per leaf, then breaks one source and
#  asserts the source-scoped error.
#
#  Runs on Linux (where `mad` is on PATH, inside the runtime image) and on macOS
#  (where the simulator binary is spawned through `xcrun simctl spawn booted`).
#
#  Exit 0 when every check passes, 1 otherwise.
#

import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading


def file_digest(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def repo_root():
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def resolve_mad():
    """Returns (argv, env) that spawn `mad serve` on this platform."""
    binary = os.environ.get("MAD_BIN")
    if binary:
        return [binary, "serve"], dict(os.environ)

    if shutil.which("mad"):
        return ["mad", "serve"], dict(os.environ)

    # macOS: the simulator binary, spawned the same way CLI/build.sh --run does.
    simulator = os.path.join(repo_root(), "CLI", "build", "mad")
    if os.path.exists(simulator) and shutil.which("xcrun"):
        env = dict(os.environ)
        env["SIMCTL_CHILD_MAD_HOST_CWD"] = repo_root()
        return ["xcrun", "simctl", "spawn", "booted", simulator, "serve"], env

    sys.stderr.write("FAIL could not locate `mad` (set MAD_BIN, or put `mad` on PATH)\n")
    sys.exit(1)


def resolve_fixture():
    fixtures = os.environ.get("MAD_FIXTURES")
    if fixtures:
        return os.path.join(fixtures, "London.portable.mad")
    return os.path.join(repo_root(), "CLI", "Fixtures", "London.portable.mad")


class ServeClient:
    def __init__(self, argv, env):
        self.proc = subprocess.Popen(
            argv,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            text=True,
            bufsize=1,
        )
        self.next_id = 0
        # Drain stderr on a thread.  `mad serve` logs there (GNUstep on Linux can
        # write a lot), and an unread 64 KB pipe would fill, blocking the child on
        # write(2) while this side waits on stdout -- a deadlock, not a slow test.
        self.stderr_lines = []
        self.stderr_reader = threading.Thread(target=self._drain_stderr, daemon=True)
        self.stderr_reader.start()

    def _drain_stderr(self):
        try:
            for line in self.proc.stderr:
                self.stderr_lines.append(line)
                if len(self.stderr_lines) > 500:
                    del self.stderr_lines[:250]
        except Exception:
            pass

    def _stderr_text(self):
        self.stderr_reader.join(timeout=2)
        return "".join(self.stderr_lines)

    def request(self, method, params=None):
        self.next_id += 1
        payload = {"id": self.next_id, "method": method, "params": params or {}}
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError("mad serve exited early: " + self._stderr_text().strip())
        return json.loads(line)

    def close(self):
        try:
            self.request("shutdown")
        except Exception:
            pass
        try:
            self.proc.stdin.close()
        except Exception:
            pass
        try:
            self.proc.wait(timeout=30)
        finally:
            self.stderr_reader.join(timeout=2)


def main():
    argv, env = resolve_mad()
    fixture = resolve_fixture()

    passed = 0
    failed = 0

    def check(condition, name):
        nonlocal passed, failed
        if condition:
            passed += 1
            print("PASS " + name)
        else:
            failed += 1
            print("FAIL " + name)

    def ok(response):
        return response.get("ok") is True

    def result(response):
        return response.get("result", {})

    def error_message(response):
        error = response.get("error", {})
        return error.get("message", "")

    workdir = tempfile.mkdtemp(prefix="mad-serve-")
    # Recovery sessions are durable application storage.  Point them at this run's
    # temporary directory so the test never reads or writes the user's real
    # recovery store.
    env = dict(env)
    env["MAD_RECOVERY_DIR"] = os.path.join(workdir, "recovery")
    # The trace records every source open and secret acquisition the engine
    # performs.  The promotion checks below use it to prove a Save did no source
    # read: Windows refuses to rename a SQLite file the server still holds open,
    # so the older rename-away proof cannot be used there.
    trace_path = os.path.join(workdir, "test-trace.log")
    env["MAD_CLI_TEST_TRACE"] = trace_path

    def trace_size():
        return os.path.getsize(trace_path) if os.path.exists(trace_path) else 0

    def trace_events_since(offset):
        if not os.path.exists(trace_path):
            return []
        with open(trace_path, "rb") as handle:
            handle.seek(offset)
            return handle.read().decode("utf-8", "replace").splitlines()

    def run_mad(arguments):
        """Run one one-shot command with the same binary the server uses."""
        command = list(argv[:-1]) + list(arguments)
        return subprocess.run(command, env=env, cwd=workdir,
                              capture_output=True, text=True)

    client = ServeClient(argv, env)
    try:
        # --- engine-info advertises the node-scoped members -------------------------
        info = client.request("engine-info")
        capabilities = result(info).get("capabilities", [])
        check(ok(info), "engine-info answers")
        check("node-result" in capabilities, "engine-info advertises node-result")
        check(all(method in capabilities for method in
                  ("recovery-list", "recovery-checkpoint", "recovery-recover",
                   "recovery-adopt", "recovery-discard", "recovery-close")),
              "engine-info advertises the recovery lifecycle")

        # --- open the fixture -------------------------------------------------------
        # A serve refresh saves the definition it publishes, so the session works on
        # a copy and the checked-in fixture stays untouched.
        composition_path = os.path.join(workdir, "composition.mad")
        shutil.copy(fixture, composition_path)
        opened = client.request("open", {"path": composition_path})
        check(ok(opened), "open London fixture")
        handle = result(opened).get("handle")
        check(isinstance(handle, int), "open returns a numeric handle")

        # Selecting the paper size a saved report already uses is not an edit.
        layout_clean = result(client.request("layout-model", {"handle": handle}))
        current_paper = layout_clean.get("paperSize", 0)
        before_paper = result(client.request("document-info", {"handle": handle})).get("dirty")
        check(before_paper is False, "a freshly opened saved report is clean")
        paper_set = client.request("set-paper-size", {"handle": handle, "paperSize": current_paper})
        check(ok(paper_set), "setting the current paper size succeeds")
        after_paper = result(client.request("document-info", {"handle": handle})).get("dirty")
        check(after_paper is False, "setting the current paper size leaves the report clean")
        if current_paper == 0:
            letter = client.request("set-paper-size", {"handle": handle, "paperSize": 2})
            check(ok(letter), "choosing US Letter for an unset paper succeeds")
            after_letter = result(client.request("document-info", {"handle": handle})).get("dirty")
            check(after_letter is False,
                  "choosing US Letter for an unset paper leaves the report clean")

        # A clean session publishes normally, and another session opening the
        # same file reads that generation.
        clean_refresh = client.request("refresh", {"handle": handle})
        check(ok(clean_refresh) and result(clean_refresh).get("published") is True,
              "clean serve refresh publishes a generation")
        published_reader = client.request("open", {"path": composition_path})
        check(ok(published_reader), "a second session opens the published copy")
        published_rows = client.request("node-result",
                                        {"handle": result(published_reader).get("handle")})
        check(ok(published_rows) and result(published_rows).get("rowCount") == 76,
              "the published generation is visible to another session")

        # An export over the open document would destroy the publication source.
        same_path_export = client.request("export", {"handle": handle, "format": "csv",
                                                     "path": composition_path})
        check(not ok(same_path_export) and "input document" in error_message(same_path_export),
              "serve export refuses the open document as its destination")
        missing_pin_same_path = client.request("export", {
            "handle": handle, "format": "csv", "path": composition_path,
            "generation": "99999999-0000-0000-0000-000000000000"})
        check(not ok(missing_pin_same_path) and
              "input document" in error_message(missing_pin_same_path),
              "serve export validates the destination before installing a generation")
        pdf_inline = client.request("export", {"handle": handle, "format": "pdf"})
        check(not ok(pdf_inline) and "path" in error_message(pdf_inline).lower()
              and not result(pdf_inline).get("data"),
              "serve export refuses to capture a PDF inline")
        pdf_target = os.path.join(workdir, "serve-export.pdf")
        with open(pdf_target, "wb") as pdf_out:
            pdf_out.write(b"previous pdf bytes")
        pdf_export = client.request("export", {"handle": handle, "format": "pdf",
                                               "path": pdf_target})
        check(ok(pdf_export), "serve export writes a PDF to an explicit path")
        with open(pdf_target, "rb") as pdf_in:
            pdf_bytes = pdf_in.read()
        check(pdf_bytes.startswith(b"%PDF-") and b"previous pdf bytes" not in pdf_bytes,
              "the PDF destination contains a complete PDF")
        check(not any(name.startswith(".mad-export-") for name in os.listdir(workdir)),
              "no export staging file remains after a PDF export")
        with open(pdf_target, "wb") as pdf_out:
            pdf_out.write(b"previous pdf bytes")
        pdf_refused = client.request("export", {
            "handle": handle, "format": "pdf", "path": pdf_target,
            "generation": "99999999-0000-0000-0000-000000000000"})
        with open(pdf_target, "rb") as pdf_in:
            pdf_preserved = pdf_in.read()
        check(not ok(pdf_refused) and pdf_preserved == b"previous pdf bytes",
              "a refused PDF export preserves the existing destination")

        # --- convert to a composition: one composing root over one leaf -------------
        before = client.request("document-info", {"handle": handle})
        check(ok(before) and result(before).get("composed") == False, "document-info: not composed before convert")
        check(len(result(before).get("queries", [])) == 1, "document-info: one query before convert")

        # --- an ordinary (non-composed) report keeps its document layout ------------
        # The document's own five structural sections are its layout.  A no-`query`
        # call must not materialize per-query sections or treat the single query as a
        # node: the report root is the document's default query when it has no root.
        standard_path = os.path.join(workdir, "standard.mad")
        shutil.copy(fixture, standard_path)
        standard_open = client.request("open", {"path": standard_path})
        check(ok(standard_open), "standard report: open a writable copy")
        standard_handle = result(standard_open).get("handle")
        standard_original = file_digest(standard_path)

        standard_layout = client.request("layout-model", {"handle": standard_handle})
        check(ok(standard_layout), "standard report: layout-model answers")
        standard_sections = result(standard_layout).get("sections", [])
        standard_elements = result(standard_layout).get("elements", [])
        check(len(standard_sections) >= 5 and len(standard_elements) > 0,
              "standard report: layout-model returns the document's sections and elements")

        again = result(client.request("layout-model", {"handle": standard_handle}))
        check([s["id"] for s in standard_sections] == [s["id"] for s in again.get("sections", [])],
              "standard report: layout-model is stable (no new sections per call)")

        standard_detail = None
        original_detail_height = 0
        for section in standard_sections:
            if section.get("title") == "Report Detail":
                standard_detail = section.get("id")
                original_detail_height = section.get("height", 0)
        check(standard_detail is not None, "standard report: has a document detail section")

        element_count = len(standard_elements)
        standard_add = client.request("add-element", {"handle": standard_handle,
                                                       "section": standard_detail,
                                                       "kind": "data-field"})
        check(ok(standard_add) and len(result(standard_add).get("elements", [])) == element_count + 1,
              "standard report: add-element edits the document detail")

        standard_set = client.request("set-section", {"handle": standard_handle,
                                                       "section": standard_detail,
                                                       "height": 120})
        detail_height = None
        for section in result(standard_set).get("sections", []):
            if section.get("id") == standard_detail:
                detail_height = section.get("height")
        check(ok(standard_set) and abs((detail_height or 0) - 120) < 0.5,
              "standard report: set-section edits the document detail")

        standard_refresh = client.request("refresh", {"handle": standard_handle})
        check(ok(standard_refresh), "standard report: refresh")
        standard_rows = result(standard_refresh).get("rowCount", 0)
        check(result(standard_refresh).get("published") == False,
              "standard report: a dirty refresh stays unpublished")
        check(file_digest(standard_path) == standard_original,
              "standard report: refresh leaves the saved document unchanged")

        # The session result is readable here, but it is not the saved
        # definition's publication: another session opening the file sees none.
        other_open = client.request("open", {"path": standard_path})
        check(ok(other_open), "standard report: a second session opens the same file")
        other_result = client.request("node-result", {"handle": result(other_open).get("handle")})
        other_rows = result(other_result).get("rowCount", 0) if ok(other_result) else 0
        check(not ok(other_result) or other_rows == 0,
              "standard report: a session preview is not another session's published result")

        standard_node = client.request("node-result", {"handle": standard_handle})
        check(ok(standard_node) and result(standard_node).get("rowCount") == standard_rows,
              "standard report: node-result (no query) reads the root result")

        for standard_format in ("json", "csv", "text", "html"):
            exported = client.request("export", {"handle": standard_handle, "format": standard_format})
            check(ok(exported) and len(result(exported).get("data", "")) > 0,
                  "standard report: export %s (no query) answers" % standard_format)
        standard_report = client.request("export", {"handle": standard_handle, "format": "json-report"})
        check(ok(standard_report), "standard report: json-report (no query) answers")

        # Save and reopen: the document's own section ids survive (no spurious
        # per-query sections).  The Apple CLI's `write` re-opens the source because
        # its session document is a UIDocument, so only Linux's headless session
        # carries the in-memory edit into the saved copy.
        saved_path = os.path.join(workdir, "standard-saved.mad")
        wrote = client.request("write", {"handle": standard_handle, "out": saved_path})
        check(ok(wrote), "standard report: write")
        reopened = client.request("open", {"path": saved_path})
        check(ok(reopened), "standard report: reopen the saved copy")
        reopened_layout = result(client.request("layout-model", {"handle": result(reopened).get("handle")}))
        check([s["id"] for s in reopened_layout.get("sections", [])] == [s["id"] for s in standard_sections],
              "standard report: save/reopen keeps the document's own section ids")
        # Linux and Windows run the headless document, whose session edits are in the
        # store that `write` serializes; macOS's UIDocument re-opens its source.
        # A native macOS build has no UIDocument; it runs MADHeadlessDocument just
        # as Linux and Windows do.  Only the Simulator route uses MADocument.
        headless_session = (not sys.platform.startswith("darwin")) or bool(os.environ.get("MAD_BIN"))
        expected_elements = element_count + 1 if headless_session else element_count
        check(len(reopened_layout.get("elements", [])) == expected_elements,
              "standard report: save/reopen keeps the document layout")
        reopened_detail = next((s for s in reopened_layout.get("sections", []) if s.get("id") == standard_detail), {})
        expected_height = 120 if headless_session else original_detail_height
        check(abs((reopened_detail.get("height") or 0) - expected_height) < 0.5,
              "standard report: save/reopen keeps the document detail height")
        check(file_digest(standard_path) == standard_original,
              "standard report: Save As preserves the original document")

        # Save in place is an explicit persistence operation.  The session's
        # working definition is written, and the original publication is not
        # silently promoted from a preview computed before the later edit.
        in_place_edit = client.request("set-section", {"handle": standard_handle,
                                                        "section": standard_detail,
                                                        "height": 140})
        check(ok(in_place_edit), "standard report: edit before Save")
        in_place = client.request("write", {"handle": standard_handle, "out": standard_path})
        check(ok(in_place), "standard report: Save writes the source path")
        check(file_digest(standard_path) != standard_original,
              "standard report: Save persists the working definition")
        reopened_again = client.request("open", {"path": standard_path})
        check(ok(reopened_again), "standard report: reopen after Save")
        again_layout = result(client.request("layout-model",
                                             {"handle": result(reopened_again).get("handle")}))
        again_detail = next((s for s in again_layout.get("sections", [])
                             if s.get("id") == standard_detail), {})
        check(abs((again_detail.get("height") or 0) - 140) < 0.5,
              "standard report: Save persisted the edit")

        # A file another process changed after open is not overwritten.
        conflict_path = os.path.join(workdir, "conflict.mad")
        shutil.copy(fixture, conflict_path)
        conflict_open = client.request("open", {"path": conflict_path})
        check(ok(conflict_open), "conflict: open a copy")
        conflict_handle = result(conflict_open).get("handle")
        with open(conflict_path, "ab") as conflict_file:
            conflict_file.write(b"\0")
        conflict_write = client.request("write", {"handle": conflict_handle, "out": conflict_path})
        check(not ok(conflict_write) and "changed on disk" in error_message(conflict_write),
              "conflict: Save refuses an externally changed document")

        # A Save through a hard link names the same file, so it cannot bypass the
        # conflict check.
        link_source = os.path.join(workdir, "link-source.mad")
        link_path = os.path.join(workdir, "link-save.mad")
        shutil.copy(fixture, link_source)
        os.link(link_source, link_path)
        link_open = client.request("open", {"path": link_source})
        link_handle = result(link_open).get("handle")
        with open(link_source, "ab") as link_file:
            link_file.write(b"\0")
        link_write = client.request("write", {"handle": link_handle, "out": link_path})
        check(not ok(link_write) and "changed on disk" in error_message(link_write),
              "conflict: a save through a hard link is refused")

        # A Save to a source that disappeared cannot answer "unchanged".
        gone_path = os.path.join(workdir, "gone.mad")
        shutil.copy(fixture, gone_path)
        gone_open = client.request("open", {"path": gone_path})
        gone_handle = result(gone_open).get("handle")
        os.remove(gone_path)
        gone_write = client.request("write", {"handle": gone_handle, "out": gone_path})
        check(not ok(gone_write) and "disappeared" in error_message(gone_write),
              "conflict: a vanished source is refused, not a no-op")

        # `rows` caps this refresh only: the saved generation is untouched, the
        # preview is not another session's result, and the next refresh is whole.
        preview_path = os.path.join(workdir, "preview.mad")
        shutil.copy(fixture, preview_path)
        preview_open = client.request("open", {"path": preview_path})
        preview_handle = result(preview_open).get("handle")
        full_refresh = client.request("refresh", {"handle": preview_handle})
        full_rows = result(full_refresh).get("rowCount", 0)
        check(ok(full_refresh) and result(full_refresh).get("published") is True,
              "rows: a clean refresh publishes")
        rows_preview = client.request("refresh", {"handle": preview_handle, "rows": 3})
        check(ok(rows_preview) and result(rows_preview).get("rowCount") == 3
              and result(rows_preview).get("published") is False,
              "rows: a capped refresh is a preview")
        preview_reader = client.request("open", {"path": preview_path})
        preview_rows = client.request("node-result",
                                      {"handle": result(preview_reader).get("handle")})
        check(ok(preview_rows) and result(preview_rows).get("rowCount") == full_rows,
              "rows: a capped preview is not another session's result")
        after_rows = client.request("refresh", {"handle": preview_handle})
        check(ok(after_rows) and result(after_rows).get("rowCount") == full_rows
              and result(after_rows).get("published") is True,
              "rows: the cap does not persist past its refresh")

        # An explicit transport policy is session-only, so its refresh is a preview.
        transport_path = os.path.join(workdir, "transport.mad")
        shutil.copy(fixture, transport_path)
        transport_open = client.request("open", {"path": transport_path, "transport": "prefer"})
        check(ok(transport_open), "transport: open with a session policy")
        transport_refresh = client.request("refresh",
                                           {"handle": result(transport_open).get("handle")})
        check(ok(transport_refresh) and result(transport_refresh).get("published") is False,
              "transport: a policy refresh stays a preview")

        # A definition-changing Save makes the served result stale; a refresh
        # restores a result that matches the saved definition.
        stale_path = os.path.join(workdir, "stale.mad")
        shutil.copy(fixture, stale_path)
        stale_open = client.request("open", {"path": stale_path})
        stale_handle = result(stale_open).get("handle")
        stale_first = client.request("refresh", {"handle": stale_handle})
        check(ok(stale_first) and result(stale_first).get("published") is True,
              "stale: publish before the edit")
        stale_layout = result(client.request("layout-model", {"handle": stale_handle}))
        stale_detail = next(s["id"] for s in stale_layout["sections"]
                            if s.get("title") == "Report Detail")
        stale_edit = client.request("set-section", {"handle": stale_handle,
                                                    "section": stale_detail, "height": 222})
        check(ok(stale_edit), "stale: edit the working definition")
        stale_save = client.request("write", {"handle": stale_handle, "out": stale_path})
        check(ok(stale_save), "stale: save the edited definition")
        stale_info = client.request("document-info", {"handle": stale_handle})
        check(result(stale_info).get("resultStale") is True,
              "stale: document-info reports the stale result")
        stale_read = client.request("node-result", {"handle": stale_handle})
        check(not ok(stale_read) and "refresh" in error_message(stale_read),
              "stale: a read refuses the old generation")
        stale_again = client.request("refresh", {"handle": stale_handle})
        check(ok(stale_again) and result(stale_again).get("published") is True,
              "stale: a refresh restores the result")

        # An unsaved edit after a refresh makes the result stale immediately,
        # even before any Save.  A refresh then previews the edited definition;
        # a later edit makes that preview stale in turn.
        unsaved_path = os.path.join(workdir, "unsaved-stale.mad")
        shutil.copy(fixture, unsaved_path)
        unsaved_open = client.request("open", {"path": unsaved_path})
        check(ok(unsaved_open), "unsaved stale: open a copy")
        unsaved_handle = result(unsaved_open).get("handle")
        unsaved_refresh = client.request("refresh", {"handle": unsaved_handle})
        check(ok(unsaved_refresh) and result(unsaved_refresh).get("published") is True,
              "unsaved stale: publish before the edit")
        unsaved_describe = result(client.request("describe", {"handle": unsaved_handle}))
        unsaved_model = result(client.request("query-model", {"handle": unsaved_handle}))
        used_query_tables = {t.get("name") for t in unsaved_model.get("tables", [])}
        unused_schema_tables = [t.get("name") for t in unsaved_describe.get("tables", [])
                                if t.get("name") not in used_query_tables]
        check(len(unused_schema_tables) >= 2,
              "unsaved stale: the fixture has spare schema tables for query edits")
        unsaved_edit = client.request("add-table", {"handle": unsaved_handle,
                                                     "table": unused_schema_tables[0]})
        check(ok(unsaved_edit), "unsaved stale: edit the query definition without saving")
        unsaved_info = result(client.request("document-info", {"handle": unsaved_handle}))
        check(unsaved_info.get("resultStale") is True and unsaved_info.get("dirty") is True,
              "unsaved stale: document-info reports the edited result stale")
        unsaved_read = client.request("node-result", {"handle": unsaved_handle})
        check(not ok(unsaved_read) and "refresh" in error_message(unsaved_read).lower(),
              "unsaved stale: a read refuses the edited result")
        unsaved_export = client.request("export", {"handle": unsaved_handle, "format": "csv"})
        check(not ok(unsaved_export) and not result(unsaved_export).get("data"),
              "unsaved stale: an export refuses the edited result")
        unsaved_preview = client.request("refresh", {"handle": unsaved_handle})
        check(ok(unsaved_preview) and result(unsaved_preview).get("published") is False,
              "unsaved stale: a refresh previews the edited definition")
        unsaved_preview_rows = client.request("node-result", {"handle": unsaved_handle})
        check(ok(unsaved_preview_rows) and result(unsaved_preview_rows).get("rowCount", 0) > 0,
              "unsaved stale: the fresh preview is readable")
        unsaved_edit2 = client.request("add-table", {"handle": unsaved_handle,
                                                      "table": unused_schema_tables[1]})
        check(ok(unsaved_edit2), "unsaved stale: edit the query again after the preview")
        unsaved_info2 = result(client.request("document-info", {"handle": unsaved_handle}))
        check(unsaved_info2.get("resultStale") is True,
              "unsaved stale: the preview is stale after a later edit")
        unsaved_save = client.request("write", {"handle": unsaved_handle,
                                                "out": unsaved_path})
        check(ok(unsaved_save), "unsaved stale: Save writes the edited definition")
        saved_info = result(client.request("document-info", {"handle": unsaved_handle}))
        check(saved_info.get("resultStale") is True,
              "unsaved stale: Save invalidates the old preview")
        saved_read = client.request("node-result", {"handle": unsaved_handle})
        check(not ok(saved_read) and "refresh" in error_message(saved_read).lower(),
              "unsaved stale: a read refuses the invalidated session preview")
        saved_export = client.request("export", {"handle": unsaved_handle, "format": "csv"})
        check(not ok(saved_export) and not result(saved_export).get("data"),
              "unsaved stale: an export refuses the invalidated session preview")

        # An edit made before the session has loaded its saved publication must
        # not be adopted as the loaded rows' definition identity.
        preload_path = os.path.join(workdir, "preload-stale.mad")
        shutil.copy(fixture, preload_path)
        preload_seed = ServeClient(argv, env)
        try:
            seed_open = preload_seed.request("open", {"path": preload_path})
            seed_handle = result(seed_open).get("handle")
            seed_refresh = preload_seed.request("refresh", {"handle": seed_handle})
            check(ok(seed_open) and ok(seed_refresh) and result(seed_refresh).get("published") is True,
                  "preload stale: seed a published cache")
        finally:
            preload_seed.close()
        preload_client = ServeClient(argv, env)
        try:
            preload_open = preload_client.request("open", {"path": preload_path})
            preload_handle = result(preload_open).get("handle")
            preload_describe = result(preload_client.request("describe", {"handle": preload_handle}))
            preload_model = result(preload_client.request("query-model", {"handle": preload_handle}))
            preload_used = {t.get("name") for t in preload_model.get("tables", [])}
            preload_spare = [t.get("name") for t in preload_describe.get("tables", [])
                             if t.get("name") not in preload_used]
            check(ok(preload_open) and len(preload_spare) >= 1,
                  "preload stale: a freshly opened session still has a spare table")
            preload_edit = preload_client.request("add-table", {"handle": preload_handle,
                                                                 "table": preload_spare[0]})
            preload_info = result(preload_client.request("document-info", {"handle": preload_handle}))
            preload_read = preload_client.request("node-result", {"handle": preload_handle})
            preload_export = preload_client.request("export", {"handle": preload_handle, "format": "csv"})
            check(ok(preload_edit) and preload_info.get("resultStale") is True,
                  "preload stale: an edit before the first publication load is stale")
            check(not ok(preload_read) and "refresh" in error_message(preload_read).lower(),
                  "preload stale: the unloaded publication is refused for the edited definition")
            check(not ok(preload_export) and not result(preload_export).get("data"),
                  "preload stale: an export refuses the edited unloaded publication")
        finally:
            preload_client.close()

        # Removing the source document makes a served result stale instead of
        # being treated as an unchanged fingerprint.
        if os.name != "nt":
            missing_path = os.path.join(workdir, "missing-source.mad")
            shutil.copy(fixture, missing_path)
            missing_client = ServeClient(argv, env)
            try:
                missing_open = missing_client.request("open", {"path": missing_path})
                missing_handle = result(missing_open).get("handle")
                missing_refresh = missing_client.request("refresh", {"handle": missing_handle})
                missing_before = result(missing_client.request("document-info", {"handle": missing_handle}))
                os.remove(missing_path)
                missing_after = result(missing_client.request("document-info", {"handle": missing_handle}))
                missing_read = missing_client.request("node-result", {"handle": missing_handle})
                check(ok(missing_open) and ok(missing_refresh) and missing_before.get("resultStale") is False
                      and missing_after.get("resultStale") is True,
                      "missing source: deleting the document makes the result stale")
                check(not ok(missing_read) and "changed" in error_message(missing_read).lower(),
                      "missing source: a read refuses a result whose document is gone")
            finally:
                missing_client.close()

        # Save As moves the session to the file it wrote: a later refresh publishes
        # under the new path, not the original one.
        as_path = os.path.join(workdir, "standard-copy.mad")
        as_original = file_digest(standard_path)
        save_as = client.request("write", {"handle": standard_handle, "out": as_path})
        check(ok(save_as), "save as: write the copy")
        check(file_digest(standard_path) == as_original,
              "save as: the original document is unchanged")
        as_refresh = client.request("refresh", {"handle": standard_handle})
        check(ok(as_refresh) and result(as_refresh).get("published") is True,
              "save as: the session publishes under the new path")
        as_reader = client.request("open", {"path": as_path})
        as_rows = client.request("node-result", {"handle": result(as_reader).get("handle")})
        check(ok(as_rows) and result(as_rows).get("rowCount", 0) > 0,
              "save as: another session reads the new file's publication")

        # --- preview promotion on an explicit Save --------------------------------
        # v6: a complete preview of the working definition may become the saved
        # bytes' publication, but only when every identity is proven equal.  The
        # source is renamed away before the Save, so a promotion that queried it
        # would fail instead of passing by reading the database again.
        sales_db = os.path.join(workdir, "sales.sqlite3")
        sales_connection = sqlite3.connect(sales_db)
        sales_connection.executescript("""
            CREATE TABLE sales(id INTEGER PRIMARY KEY, label TEXT, amount NUMERIC(10,2));
            INSERT INTO sales VALUES (1, 'Café', 40.00), (2, NULL, 60.00), (3, '日本', 1234.50);
        """)
        sales_connection.commit()
        sales_connection.close()
        sales_bindings = os.path.join(workdir, "sales-bindings.json")
        with open(sales_bindings, "w", encoding="utf-8") as handle_out:
            json.dump({"sales": {"driver": "sqlite3", "file": sales_db}}, handle_out)
        sales_schema = os.path.join(workdir, "sales.schema.json")
        sales_program = os.path.join(workdir, "sales.madql")
        with open(sales_program, "w", encoding="utf-8") as handle_out:
            handle_out.write(
                "MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
                "  SELECT s.id, s.label, s.amount FROM sales AS s ORDER BY s.id ASC;\n"
                "ROOT sales;\n")
        sales_document = os.path.join(workdir, "sales.mad")
        captured = run_mad(["sources", "capture", "--bindings", sales_bindings,
                            "--source", "sales", "--out", sales_schema, "--json"])
        check(captured.returncode == 0, "promotion: capture the Sales schema")
        saved = run_mad(["madql", "save", sales_program, "--bindings", sales_bindings,
                         "--snapshot", sales_schema, "--out", sales_document, "--json"])
        check(saved.returncode == 0 and os.path.exists(sales_document),
              "promotion: save the Sales report")
        sales_open = client.request("open", {"path": sales_document})
        sales_handle = result(sales_open).get("handle") if ok(sales_open) else None
        check(ok(sales_open), "promotion: open the Sales report")
        sales_clean = client.request("refresh", {"handle": sales_handle})
        check(ok(sales_clean) and result(sales_clean).get("published") is True,
              "promotion: the first refresh publishes")
        sales_layout = result(client.request("layout-model", {"handle": sales_handle}))
        sales_detail = next(s["id"] for s in sales_layout.get("sections", [])
                            if s.get("title") == "Report Detail")
        client.request("set-section", {"handle": sales_handle,
                                       "section": sales_detail, "height": 155})
        sales_preview = client.request("refresh", {"handle": sales_handle})
        check(ok(sales_preview) and result(sales_preview).get("published") is False,
              "promotion: a dirty refresh is a preview")
        sales_info = result(client.request("document-info", {"handle": sales_handle}))
        check(sales_info.get("sessionResult") is True,
              "promotion: document-info reports the session result")
        trace_offset = trace_size()
        promoted_save = client.request("write", {"handle": sales_handle, "out": sales_document})
        promotion_events = trace_events_since(trace_offset)
        check(ok(promoted_save) and result(promoted_save).get("promoted") is True,
              "promotion: Save promotes the complete preview")
        check(not any(event.startswith("source-open\t") for event in promotion_events),
              "promotion: Save made no source read")
        check(not any(event.startswith("secret-acquire\t") for event in promotion_events),
              "promotion: Save acquired no secret")
        promoted_info = result(client.request("document-info", {"handle": sales_handle}))
        check(promoted_info.get("sessionResult") is False and
              promoted_info.get("resultStale") is False,
              "promotion: the session now reports the published generation")
        promoted_rows = client.request("node-result", {"handle": sales_handle})
        check(ok(promoted_rows) and result(promoted_rows).get("rowCount") == 3,
              "promotion: the promoted rows are readable")
        promoted_reader = client.request("open", {"path": sales_document})
        promoted_reader_rows = client.request("node-result",
                                             {"handle": result(promoted_reader).get("handle")})
        check(ok(promoted_reader_rows) and result(promoted_reader_rows).get("rowCount") == 3,
              "promotion: another session reads the saved publication")

        # Save As with an absolute source can promote; a relative source may not
        # because the destination directory changes where the source resolves.
        client.request("set-section", {"handle": sales_handle,
                                       "section": sales_detail, "height": 165})
        client.request("refresh", {"handle": sales_handle})
        sales_copy = os.path.join(workdir, "sales-copy.mad")
        trace_offset = trace_size()
        promoted_as = client.request("write", {"handle": sales_handle, "out": sales_copy})
        promotion_events = trace_events_since(trace_offset)
        check(ok(promoted_as) and result(promoted_as).get("promoted") is True,
              "promotion: Save As with an absolute source promotes")
        check(not any(event.startswith("source-open\t") for event in promotion_events),
              "promotion: Save As made no source read")
        sales_copy_reader = client.request("open", {"path": sales_copy})
        sales_copy_rows = client.request("node-result",
                                         {"handle": result(sales_copy_reader).get("handle")})
        check(ok(sales_copy_rows) and result(sales_copy_rows).get("rowCount") == 3,
              "promotion: the Save As publication is readable")

        relative_promote = os.path.join(workdir, "relative-promote.mad")
        relative_copy = os.path.join(workdir, "relative-promote-copy.mad")
        shutil.copy(fixture, relative_promote)
        relative_open = client.request("open", {"path": relative_promote})
        relative_handle = result(relative_open).get("handle")
        client.request("refresh", {"handle": relative_handle})
        relative_layout = result(client.request("layout-model", {"handle": relative_handle}))
        relative_detail = next(s["id"] for s in relative_layout.get("sections", [])
                               if s.get("title") == "Report Detail")
        client.request("set-section", {"handle": relative_handle,
                                       "section": relative_detail, "height": 170})
        client.request("refresh", {"handle": relative_handle})
        relative_save = client.request("write", {"handle": relative_handle, "out": relative_copy})
        check(ok(relative_save) and result(relative_save).get("promoted") is False,
              "promotion: a relative source is not promoted across directories")

        # A capped preview is never promoted, even when the definition is saved.
        capped_path = os.path.join(workdir, "capped-promote.mad")
        shutil.copy(fixture, capped_path)
        capped_open = client.request("open", {"path": capped_path})
        capped_handle = result(capped_open).get("handle")
        capped_layout = result(client.request("layout-model", {"handle": capped_handle}))
        capped_detail = next(s["id"] for s in capped_layout.get("sections", [])
                             if s.get("title") == "Report Detail")
        client.request("set-section", {"handle": capped_handle,
                                       "section": capped_detail, "height": 175})
        capped_preview = client.request("refresh", {"handle": capped_handle, "rows": 2})
        check(ok(capped_preview) and result(capped_preview).get("published") is False,
              "promotion: a capped refresh is a preview")
        capped_save = client.request("write", {"handle": capped_handle, "out": capped_path})
        check(ok(capped_save) and result(capped_save).get("promoted") is False,
              "promotion: a capped preview is never promoted")

        # A temporary transport override is session-only and never promoted.
        override_path = os.path.join(workdir, "override-promote.mad")
        shutil.copy(fixture, override_path)
        override_open = client.request("open", {"path": override_path, "transport": "prefer"})
        override_handle = result(override_open).get("handle")
        override_layout = result(client.request("layout-model", {"handle": override_handle}))
        override_detail = next(s["id"] for s in override_layout.get("sections", [])
                               if s.get("title") == "Report Detail")
        client.request("set-section", {"handle": override_handle,
                                       "section": override_detail, "height": 180})
        client.request("refresh", {"handle": override_handle})
        override_save = client.request("write", {"handle": override_handle, "out": override_path})
        check(ok(override_save) and result(override_save).get("promoted") is False,
              "promotion: a transport-overridden preview is never promoted")

        # --- the session's trusted transport policy cannot be weakened -----------
        policy_path = os.path.join(workdir, "policy.mad")
        shutil.copy(fixture, policy_path)
        policy_ca = os.path.join(workdir, "policy-ca.pem")
        other_ca = os.path.join(workdir, "other-ca.pem")
        with open(policy_ca, "w", encoding="utf-8") as handle_out:
            handle_out.write("test certificate authority one\n")
        with open(other_ca, "w", encoding="utf-8") as handle_out:
            handle_out.write("test certificate authority two\n")
        policy_open = client.request("open", {"path": policy_path, "transport": "verify-ca",
                                              "serverName": "trusted.example",
                                              "ca": policy_ca})
        policy_handle = result(policy_open).get("handle")
        weaker = client.request("refresh", {"handle": policy_handle, "transport": "prefer"})
        check(not ok(weaker) and "weaker" in error_message(weaker),
              "transport policy: a weaker refresh is refused")
        changed_name = client.request("refresh", {"handle": policy_handle,
                                                  "transport": "verify-ca",
                                                  "serverName": "other.example",
                                                  "ca": policy_ca})
        check(not ok(changed_name) and "server name" in error_message(changed_name),
              "transport policy: a changed server name is refused")
        equal = client.request("refresh", {"handle": policy_handle,
                                           "transport": "verify-ca",
                                           "serverName": "trusted.example",
                                           "ca": policy_ca})
        check(ok(equal), "transport policy: an equal refresh is accepted")
        stronger = client.request("refresh", {"handle": policy_handle,
                                              "transport": "verify-full",
                                              "serverName": "trusted.example",
                                              "ca": policy_ca})
        check(ok(stronger), "transport policy: a stronger refresh is accepted")
        omitted = client.request("refresh", {"handle": policy_handle})
        check(ok(omitted), "transport policy: an omitted request reuses the session policy")
        changed_ca = client.request("refresh", {"handle": policy_handle,
                                                "transport": "verify-full",
                                                "serverName": "trusted.example",
                                                "ca": other_ca})
        check(not ok(changed_ca) and "certificate authority" in error_message(changed_ca),
              "transport policy: changed trust material is refused")

        # A save that succeeds while its publication fails must keep the
        # preview readable and must not claim a generation.  The failure is
        # injected in a separate server process because the receipt hook is
        # read when that process builds the manifest.
        fail_env = dict(env)
        fail_env["MAD_CLI_TEST_FAIL_RECEIPT"] = "1"
        fail_client = ServeClient(argv, fail_env)
        try:
            fail_path = os.path.join(workdir, "failed-promotion.mad")
            shutil.copy(sales_document, fail_path)
            fail_open = fail_client.request("open", {"path": fail_path})
            fail_handle = result(fail_open).get("handle")
            fail_layout = result(fail_client.request("layout-model", {"handle": fail_handle}))
            fail_detail = next(s["id"] for s in fail_layout.get("sections", [])
                               if s.get("title") == "Report Detail")
            fail_client.request("set-section", {"handle": fail_handle,
                                                "section": fail_detail, "height": 190})
            fail_preview = fail_client.request("refresh", {"handle": fail_handle})
            check(ok(fail_preview) and result(fail_preview).get("published") is False,
                  "promotion failure: the refresh is a preview")
            fail_save = fail_client.request("write", {"handle": fail_handle, "out": fail_path})
            check(ok(fail_save) and result(fail_save).get("promoted") is False and
                  "receipt" in result(fail_save).get("promotionError", ""),
                  "promotion failure: the save succeeds but the publication does not")
            fail_info = result(fail_client.request("document-info", {"handle": fail_handle}))
            check(fail_info.get("sessionResult") is True,
                  "promotion failure: the preview remains readable")
            fail_rows = fail_client.request("node-result", {"handle": fail_handle})
            check(ok(fail_rows) and result(fail_rows).get("rowCount") == 3,
                  "promotion failure: the preview rows are intact")
        finally:
            fail_client.close()

        converted = client.request("convert", {"handle": handle, "childName": "invoices"})
        check(ok(converted), "convert to a composition")
        root_id = result(converted).get("rootQuery", 0)
        queries = result(converted).get("queries", [])
        check(result(converted).get("composed") == True, "document-info: composed after convert")
        check(root_id > 0, "document-info: names the root query")
        check(len(queries) == 2, "document-info: root + one leaf after convert")

        leaf_id = 0
        for q in queries:
            if not q.get("isRoot"):
                leaf_id = q.get("id", 0)
        check(leaf_id > 0 and leaf_id != root_id, "document-info: names the leaf query")

        # --- describe before any refresh -------------------------------------------
        described = client.request("describe", {"handle": handle})
        check(ok(described), "describe (root default) answers before refresh")
        check(len(result(described).get("columns", [])) > 0, "describe: root columns present")
        check(len(result(described).get("tables", [])) > 0, "describe: root tables are the document's schema")

        leaf_described = client.request("describe", {"handle": handle, "query": leaf_id})
        check(ok(leaf_described), "describe?query=leaf answers before refresh")
        check(len(result(leaf_described).get("columns", [])) > 0, "describe: leaf columns present")
        check(len(result(leaf_described).get("tables", [])) > 0, "describe: leaf tables are its own schema")

        root_described = client.request("describe", {"handle": handle, "query": root_id})
        check(ok(root_described), "describe?query=root answers before refresh")
        check(result(root_described).get("tables") == [], "describe: a composing node reports no schema tables")

        # --- layout-model with and without a query ----------------------------------
        root_layout = client.request("layout-model", {"handle": handle})
        check(ok(root_layout), "layout-model (root default) answers")
        root_sections = result(root_layout).get("sections", [])
        check(len(root_sections) >= 5, "layout-model: the root has its structural sections")

        leaf_layout = client.request("layout-model", {"handle": handle, "query": leaf_id})
        check(ok(leaf_layout), "layout-model?query=leaf answers")
        leaf_sections = result(leaf_layout).get("sections", [])
        check(len(leaf_sections) == 5, "layout-model: the leaf materializes five sections")
        check(len(result(leaf_layout).get("fields", [])) > 0, "layout-model: the leaf lists its fields")

        root_scoped_layout = client.request("layout-model", {"handle": handle, "query": root_id})
        check(ok(root_scoped_layout), "layout-model?query=root answers")
        check([s["id"] for s in result(root_scoped_layout).get("sections", [])] == [s["id"] for s in root_sections],
              "layout-model: the root default and ?query=root agree")

        # --- query-model: isComposing + isRoot --------------------------------------
        root_model = client.request("query-model", {"handle": handle})
        check(ok(root_model), "query-model (root default) answers")
        check(result(root_model).get("isRoot") == True, "query-model: root isRoot")
        check(result(root_model).get("isComposing") == True, "query-model: root isComposing")

        leaf_model = client.request("query-model", {"handle": handle, "query": leaf_id})
        check(ok(leaf_model), "query-model?query=leaf answers")
        check(result(leaf_model).get("isRoot") == False, "query-model: leaf is not root")
        check(result(leaf_model).get("isComposing") == False, "query-model: leaf is not composing")

        # --- SQL editing is rejected for a composed node ----------------------------
        validate = client.request("validate-sql", {"handle": handle, "query": root_id, "sql": "SELECT 1"})
        check(not ok(validate), "validate-sql rejects the composed root")
        check("composed node" in error_message(validate), "validate-sql names the composed node")

        apply = client.request("apply-sql", {"handle": handle, "query": root_id, "sql": "SELECT 1"})
        check(not ok(apply), "apply-sql rejects the composed root")
        check("composed node" in error_message(apply), "apply-sql names the composed node")

        # --- a scoped layout mutation ----------------------------------------------
        detail_id = None
        for section in leaf_sections:
            if section.get("title") == "Report Detail":
                detail_id = section.get("id")
        check(detail_id is not None, "the leaf has a detail section id")

        added = client.request("add-element", {"handle": handle, "query": leaf_id, "section": detail_id, "kind": "data-field"})
        check(ok(added), "add-element scoped to the leaf answers")
        check(len(result(added).get("elements", [])) == 1, "add-element: the leaf's layout gains one element")

        # --- refresh materializes every node's result ------------------------------
        refreshed = client.request("refresh", {"handle": handle})
        check(ok(refreshed), "refresh the converted composition")
        row_count = result(refreshed).get("rowCount", 0)
        check(row_count == 76, "refresh: the root has 76 rows")

        # --- node-result reads a node's rows ---------------------------------------
        node_root = client.request("node-result", {"handle": handle})
        check(ok(node_root), "node-result (root default) answers")
        check(result(node_root).get("rowCount") == 76, "node-result: the root's 76 rows")

        node_leaf = client.request("node-result", {"handle": handle, "query": leaf_id})
        check(ok(node_leaf), "node-result?query=leaf answers")
        check(result(node_leaf).get("query") == leaf_id, "node-result: names the leaf")
        check(result(node_leaf).get("rowCount") == 76, "node-result: the leaf's 76 rows")
        check(len(result(node_leaf).get("columns", [])) > 0, "node-result: the leaf has columns")

        # --- export?query for the node-scoped formats ------------------------------
        leaf_json = client.request("export", {"handle": handle, "query": leaf_id, "format": "json"})
        check(ok(leaf_json), "export?query=leaf&format=json answers")
        check(len(result(leaf_json).get("data", "")) > 0, "export?query=leaf&format=json returns bytes")

        leaf_html = client.request("export", {"handle": handle, "query": leaf_id, "format": "html"})
        check(ok(leaf_html), "export?query=leaf&format=html answers")
        check(len(result(leaf_html).get("data", "")) > 0, "export?query=leaf&format=html returns bytes")

        # Save the working composition, refresh the clean definition so it
        # publishes, and read the leaf's retained node generation from a new
        # session.  A node result is not only an in-memory convenience.
        composition_saved = client.request("write", {"handle": handle, "out": composition_path})
        check(ok(composition_saved), "composition: save the working definition")
        composition_publish = client.request("refresh", {"handle": handle})
        check(ok(composition_publish) and result(composition_publish).get("published") is True,
              "composition: a clean saved refresh publishes")
        composition_reader = client.request("open", {"path": composition_path})
        check(ok(composition_reader), "composition: a second session opens the saved file")
        node_reopened = client.request("node-result",
                                       {"handle": result(composition_reader).get("handle"),
                                        "query": leaf_id})
        check(ok(node_reopened) and result(node_reopened).get("rowCount") == 76,
              "composition: the leaf generation survives reopen")

        # json-report is not node-scoped yet.
        leaf_report = client.request("export", {"handle": handle, "query": leaf_id, "format": "json-report"})
        check(not ok(leaf_report), "export?query=leaf&format=json-report is refused")

        # --- a node WITH an authored layout renders its own bands -------------------
        # Materialise the leaf's five sections, author a static label in its detail band,
        # then export the leaf's HTML: it must contain a rendered line, not the root's
        # (empty) detail band.
        leaf_layout = client.request("layout-model", {"handle": handle, "query": leaf_id})
        check(ok(leaf_layout), "leaf layout-model?query materialises the leaf's bands")
        leaf_body = 0
        for section in result(leaf_layout).get("sections", []):
            if section.get("type") == 5:  # MADDocumentSectionTypeBody
                leaf_body = section.get("id", 0)
                break
        check(leaf_body > 0, "the leaf has a detail band")

        added = client.request("add-element", {"handle": handle, "query": leaf_id,
                                               "kind": "label", "section": leaf_body,
                                               "x": 16, "y": 10})
        check(ok(added), "add a label to the leaf's detail band")
        leaf_element = 0
        for element in result(added).get("elements", []):
            leaf_element = max(leaf_element, element.get("id", 0))
        check(leaf_element > 0, "the added label has an id")

        content = client.request("set-element-content", {"handle": handle, "query": leaf_id,
                                                         "element": leaf_element,
                                                         "content": {"text": "NODE LABEL"}})
        check(ok(content), "set the leaf label's text")

        leaf_layout_html = client.request("export", {"handle": handle, "query": leaf_id, "format": "html"})
        check(ok(leaf_layout_html), "export?query=leaf&format=html after authoring answers")
        leaf_layout_data = result(leaf_layout_html).get("data", "")
        check("class=\"line\"" in leaf_layout_data, "the leaf's HTML has rendered lines")
        check("NODE LABEL" in leaf_layout_data, "the leaf's HTML renders its own label")

        # --- a node with no materialized layout exports without throwing ------------
        # A fresh conversion: convert and refresh, then export the leaf BEFORE any
        # scoped layout-model call has created its five sections.  The render must
        # return an empty result or a clear error, never an engine exception.
        layoutless_path = os.path.join(workdir, "layoutless.mad")
        shutil.copy(fixture, layoutless_path)
        layoutless_open = client.request("open", {"path": layoutless_path})
        check(ok(layoutless_open), "layoutless node: open a fresh copy")
        layoutless_handle = result(layoutless_open).get("handle")
        layoutless_convert = client.request("convert", {"handle": layoutless_handle, "childName": "invoices"})
        layoutless_leaf = 0
        for q in result(layoutless_convert).get("queries", []):
            if not q.get("isRoot"):
                layoutless_leaf = q.get("id", 0)
        check(ok(layoutless_convert) and layoutless_leaf > 0, "layoutless node: convert")
        check(ok(client.request("refresh", {"handle": layoutless_handle})), "layoutless node: refresh")

        layoutless_export = client.request("export", {"handle": layoutless_handle,
                                                       "query": layoutless_leaf,
                                                       "format": "html"})
        check("engine error" not in error_message(layoutless_export),
              "layoutless node: html export does not raise an engine exception")
        check(ok(layoutless_export) or "not been refreshed" in error_message(layoutless_export),
              "layoutless node: html export returns a result or a clear error")
        if ok(layoutless_export):
            check("Sales Report" not in result(layoutless_export).get("data", ""),
                  "layoutless node: html export does not borrow the root layout")

        # --- per-source credentials on a two-source composition ---------------------
        # Two SQLite sources carry one credential each in `sourceCredentials`, keyed by
        # query id.  The sources need no real password, so this pins the map, the join,
        # and the source-scoped error without a live server.
        sample_sqlite = os.path.join(repo_root(), "MADDesigner", "Resources", "Assets",
                                     "Samples.xcassets", "Data", "chinook.dataset", "chinook.sqlite3")
        if os.path.exists(sample_sqlite):
            two_path = os.path.join(workdir, "two-source.mad")
            two_open = client.request("create-empty", {"path": two_path})
            check(ok(two_open), "two-source: create-empty")
            two_handle = result(two_open).get("handle")
            two_root = client.request("add-root", {"handle": two_handle, "name": "root"})
            check(ok(two_root), "two-source: add-root")
            root_query = result(two_root).get("rootQuery", 0)

            a_sqlite = os.path.join(workdir, "a.sqlite3")
            b_sqlite = os.path.join(workdir, "b.sqlite3")
            shutil.copyfile(sample_sqlite, a_sqlite)
            shutil.copyfile(sample_sqlite, b_sqlite)
            a_source = client.request("add-source", {"handle": two_handle, "name": "a",
                                                      "driver": "sqlite3", "file": a_sqlite})
            b_source = client.request("add-source", {"handle": two_handle, "name": "b",
                                                      "driver": "sqlite3", "file": b_sqlite})
            check(ok(a_source) and ok(b_source), "two-source: add two SQLite sources")
            a_query = next((q["id"] for q in result(a_source).get("queries", []) if q.get("name") == "a"), 0)
            b_query = next((q["id"] for q in result(b_source).get("queries", []) if q.get("name") == "b"), 0)
            check(a_query > 0 and b_query > 0, "two-source: names both source queries")

            check(ok(client.request("add-table", {"handle": two_handle, "table": "Album", "query": a_query})),
                  "two-source: add a table to a")
            check(ok(client.request("add-table", {"handle": two_handle, "table": "Album", "query": b_query})),
                  "two-source: add a table to b")
            check(ok(client.request("add-upstream", {"handle": two_handle, "query": a_query})),
                  "two-source: a feeds the root")
            check(ok(client.request("add-upstream", {"handle": two_handle, "query": b_query})),
                  "two-source: b feeds the root")

            # `query-model` without `query` is the document's main query (a source in
            # a composition); the composed root is addressed explicitly.
            root_model = client.request("query-model", {"handle": two_handle, "query": root_query})

            def field_on(upstream, name):
                for table in result(root_model).get("tables", []):
                    if table.get("upstreamQuery") == upstream:
                        for field in table.get("fields", []):
                            if field.get("name") == name:
                                return field.get("id", 0)
                return 0

            a_album = field_on(a_query, "AlbumId")
            b_album = field_on(b_query, "AlbumId")
            b_title = field_on(b_query, "Title")
            if not (a_album > 0 and b_album > 0 and b_title > 0):
                print("DIAG two-source root model: " +
                      json.dumps(result(root_model))[:4000])
            check(a_album > 0 and b_album > 0 and b_title > 0,
                  "two-source: finds the join and output fields")
            check(ok(client.request("add-link", {"handle": two_handle, "query": root_query,
                                                  "leftField": a_album, "rightField": b_album})),
                  "two-source: joins the two sources")
            check(ok(client.request("set-root-outputs", {"handle": two_handle, "outputs": [
                      {"field": a_album, "key": "a_id"},
                      {"field": b_title, "key": "b_title"}]})),
                  "two-source: sets the root outputs")

            credentials = {str(a_query): "a:one", str(b_query): "b:two"}
            two_refresh = client.request("refresh", {"handle": two_handle, "sourceCredentials": credentials})
            check(ok(two_refresh), "two-source: refresh with two source credentials")
            check(result(two_refresh).get("rowCount") == 347,
                  "two-source: the joined Album result has 347 rows")

            # With the SQLite handle closed after the refresh, the source file is free
            # to be rewritten; the next refresh must fail on that source and name it.
            with open(b_sqlite, "w") as broken:
                broken.write("this is not a SQLite database")
            source_failure = client.request("refresh", {"handle": two_handle,
                                                         "sourceCredentials": credentials})
            check(not ok(source_failure), "two-source: a broken source fails the refresh")
            source = source_failure.get("error", {}).get("source", {})
            check(source.get("name") == "b", "two-source: the error names the source")
            check(source.get("queryId") == b_query, "two-source: the error carries the query id")
            check("b.sqlite3" in source.get("connectionString", ""),
                  "two-source: the error carries the source connection string")

            # A trusted minimum applies to every network source of a multi-source
            # document, not merely to the first one.
            two_saved = os.path.join(workdir, "two-source-saved.mad")
            check(ok(client.request("write", {"handle": two_handle, "out": two_saved})),
                  "two-source: save the composition")
            two_policy = client.request("open", {"path": two_saved, "transport": "verify-full",
                                                 "serverName": "trusted.example"})
            two_policy_handle = result(two_policy).get("handle")
            check(ok(two_policy), "two-source: reopen with a session transport policy")
            two_weaker = client.request("refresh", {"handle": two_policy_handle,
                                                    "sourceCredentials": credentials,
                                                    "transport": "prefer"})
            check(not ok(two_weaker) and "weaker" in error_message(two_weaker),
                  "two-source: a weaker refresh is refused for all sources")
        else:
            print("SKIP two-source credentials (chinook sample database not found)")

        # --- recovery: checkpoint, list, recover, discard --------------------------
        # `handle` carries unsaved layout edits at this point (the leaf label added
        # after the last publish), so a checkpoint must be dirty and must exist as
        # a readable working copy without touching the saved document.
        saved_before = file_digest(composition_path)
        checkpoint = client.request("recovery-checkpoint", {"handle": handle})
        check(ok(checkpoint), "recovery-checkpoint answers")
        recovery_session = result(checkpoint).get("session", "")
        checkpoint_path = result(checkpoint).get("checkpoint", "")
        check(isinstance(recovery_session, str) and len(recovery_session) > 0,
              "recovery-checkpoint names a session")
        check(os.path.exists(checkpoint_path), "recovery-checkpoint writes a readable file")
        check(result(checkpoint).get("bytes", 0) > 0, "recovery-checkpoint reports its bytes")
        check(file_digest(composition_path) == saved_before,
              "recovery-checkpoint leaves the saved document unchanged")

        unchanged = client.request("recovery-checkpoint", {"handle": handle})
        check(ok(unchanged) and result(unchanged).get("unchanged") is True,
              "recovery-checkpoint without edits reports unchanged")

        info = client.request("document-info", {"handle": handle})
        recovery_info = result(info).get("recovery", {})
        check(recovery_info.get("session") == recovery_session,
              "document-info reports the recovery session")
        check(result(info).get("dirty") is True,
              "a checkpoint leaves the working definition dirty")
        check(recovery_info.get("checkpoint") == checkpoint_path,
              "document-info reports the checkpoint path")

        listing = client.request("recovery-list", {})
        sessions = result(listing).get("sessions", [])
        listed = next((s for s in sessions if s.get("session") == recovery_session), None)
        check(ok(listing) and listed is not None, "recovery-list lists the session")
        check(listed.get("live") is True, "recovery-list marks an open session live")
        check(listed.get("dirty") is True, "recovery-list records the unsaved state")
        check(listed.get("name", "") == "composition",
              "recovery-list names the document")

        filtered = client.request("recovery-list", {"path": composition_path})
        filtered_sessions = result(filtered).get("sessions", [])
        check(ok(filtered) and any(s.get("session") == recovery_session for s in filtered_sessions),
              "recovery-list filters by the source path")
        other_filter = client.request("recovery-list", {"path": os.path.join(workdir, "absent.mad")})
        check(ok(other_filter) and result(other_filter).get("sessions") == [],
              "recovery-list filters out other paths")

        recovered = client.request("recovery-recover", {"session": recovery_session})
        check(ok(recovered), "recovery-recover answers for an existing session")
        check(result(recovered).get("checkpoint") == checkpoint_path,
              "recovery-recover returns the checkpoint")
        check(os.path.getsize(checkpoint_path) == result(recovered).get("bytes"),
              "recovery-recover reports the checkpoint size")

        missing = client.request("recovery-recover", {"session": "00000000-0000-0000-0000-000000000000"})
        check(not ok(missing) and "No such recovery session" in error_message(missing),
              "recovery-recover refuses an unknown session")
        missing_discard = client.request("recovery-discard",
                                         {"session": "00000000-0000-0000-0000-000000000000"})
        check(not ok(missing_discard) and "No such recovery session" in error_message(missing_discard),
              "recovery-discard refuses an unknown session")

        discarded = client.request("recovery-discard", {"session": recovery_session})
        check(ok(discarded) and result(discarded).get("discarded") is True,
              "recovery-discard removes the session")
        after = client.request("recovery-list", {})
        check(all(s.get("session") != recovery_session for s in result(after).get("sessions", [])),
              "recovery-list no longer lists a discarded session")
        # Windows may keep an emptied directory locked until the process exits;
        # the session is gone when no metadata, lease or checkpoint remains, and
        # a later process's listing reclaims the empty directory.
        session_dir = os.path.dirname(checkpoint_path)
        check(not os.path.exists(os.path.join(session_dir, "session.json")) and
              not os.path.exists(os.path.join(session_dir, "owner.json")),
              "recovery-discard removes the session files")
        check(not os.path.exists(checkpoint_path), "recovery-discard removes its checkpoint")

        # --- recovery error lifecycle: failure, committed retry and discard --------
        # A pre-commit checkpoint failure exposes its error and preserves the last
        # durable checkpoint; a subsequent success clears the obsolete error and
        # publishes a new recoverable checkpoint.  A post-commit metadata/lease
        # failure reports the committed state, and a retry uses the unchanged
        # refresh path instead of writing a duplicate.  Successful discard clears
        # the recovery error as well.
        lifecycle_path = os.path.join(workdir, "recovery-error-lifecycle.mad")
        shutil.copy(fixture, lifecycle_path)
        lifecycle_digest = file_digest(lifecycle_path)
        lifecycle_open = client.request("open", {"path": lifecycle_path})
        check(ok(lifecycle_open), "recovery lifecycle: open a copy")
        lifecycle_handle = result(lifecycle_open).get("handle")
        lifecycle_sections = result(client.request(
            "layout-model", {"handle": lifecycle_handle})).get("sections", [])
        lifecycle_detail = next((section.get("id", 0) for section in lifecycle_sections
                                 if section.get("type") == 5), 0)
        check(lifecycle_detail > 0, "recovery lifecycle: detail band exists")
        first_add = client.request("add-element", {
            "handle": lifecycle_handle, "section": lifecycle_detail,
            "kind": "label", "x": 16, "y": 10})
        first_element = max((e.get("id", 0) for e in result(first_add).get("elements", [])),
                            default=0)
        check(ok(first_add) and first_element > 0, "recovery lifecycle: first edit added")
        check(ok(client.request("set-element-content", {
            "handle": lifecycle_handle, "element": first_element,
            "content": {"text": "RECOVERY LIFECYCLE EDIT ONE"}})),
              "recovery lifecycle: first edit content set")
        first_checkpoint = client.request("recovery-checkpoint", {"handle": lifecycle_handle})
        check(ok(first_checkpoint), "recovery lifecycle: first checkpoint succeeds")
        lifecycle_session = result(first_checkpoint).get("session", "")
        lifecycle_checkpoint = result(first_checkpoint).get("checkpoint", "")
        lifecycle_sequence = result(first_checkpoint).get("sequence", 0)
        lifecycle_revision = result(first_checkpoint).get("revision")
        check(isinstance(lifecycle_session, str) and lifecycle_session and
              os.path.exists(lifecycle_checkpoint),
              "recovery lifecycle: first checkpoint is durable")
        lifecycle_info = result(client.request(
            "document-info", {"handle": lifecycle_handle})).get("recovery", {})
        check(not lifecycle_info.get("error"),
              "recovery lifecycle: first checkpoint exposes no error")

        second_add = client.request("add-element", {
            "handle": lifecycle_handle, "section": lifecycle_detail,
            "kind": "label", "x": 40, "y": 10})
        second_element = max((e.get("id", 0) for e in result(second_add).get("elements", [])),
                             default=0)
        check(ok(second_add) and second_element > 0, "recovery lifecycle: second edit added")
        check(ok(client.request("set-element-content", {
            "handle": lifecycle_handle, "element": second_element,
            "content": {"text": "RECOVERY LIFECYCLE EDIT TWO"}})),
              "recovery lifecycle: second edit content set")
        lifecycle_dir = os.path.dirname(lifecycle_checkpoint)
        blocked_revision = os.path.join(
            lifecycle_dir, "checkpoint-%d.revision" % (int(lifecycle_sequence) + 1))
        os.mkdir(blocked_revision)
        try:
            failed_checkpoint = client.request("recovery-checkpoint", {"handle": lifecycle_handle})
            failed_message = error_message(failed_checkpoint)
            failed_info = result(client.request(
                "document-info", {"handle": lifecycle_handle})).get("recovery", {})
            check(not ok(failed_checkpoint) and "checkpoint revision" in failed_message.lower(),
                  "recovery lifecycle: failed checkpoint reports its injected error")
            check(bool(failed_info.get("error")) and
                  failed_info.get("error") == failed_message,
                  "recovery lifecycle: document-info exposes the failed checkpoint error")
            check(failed_info.get("checkpoint") == lifecycle_checkpoint and
                  failed_info.get("revision") == lifecycle_revision,
                  "recovery lifecycle: failed checkpoint keeps the prior checkpoint identity")
            check(os.path.exists(lifecycle_checkpoint),
                  "recovery lifecycle: last valid checkpoint remains durable")
            last_recover = client.request("recovery-recover", {"session": lifecycle_session})
            check(ok(last_recover) and result(last_recover).get("checkpoint") == lifecycle_checkpoint,
                  "recovery lifecycle: last valid checkpoint remains recoverable")
            failed_again = client.request("recovery-checkpoint", {"handle": lifecycle_handle})
            failed_again_info = result(client.request(
                "document-info", {"handle": lifecycle_handle})).get("recovery", {})
            check(not ok(failed_again) and bool(failed_again_info.get("error")) and
                  failed_again_info.get("error") == error_message(failed_again),
                  "recovery lifecycle: repeated failure cannot clear the unresolved error")
        finally:
            if os.path.isdir(blocked_revision):
                os.rmdir(blocked_revision)
        second_checkpoint = client.request("recovery-checkpoint", {"handle": lifecycle_handle})
        check(ok(second_checkpoint) and
              result(second_checkpoint).get("session") == lifecycle_session,
              "recovery lifecycle: subsequent checkpoint succeeds")
        second_checkpoint_path = result(second_checkpoint).get("checkpoint", "")
        second_sequence = result(second_checkpoint).get("sequence", 0)
        check(int(second_sequence) == int(lifecycle_sequence) + 1 and
              os.path.exists(second_checkpoint_path),
              "recovery lifecycle: new checkpoint is durable at the next sequence")
        check(os.path.getsize(second_checkpoint_path) == result(second_checkpoint).get("bytes"),
              "recovery lifecycle: new checkpoint reports its durable bytes")
        cleared_info = result(client.request(
            "document-info", {"handle": lifecycle_handle})).get("recovery", {})
        check(not cleared_info.get("error"),
              "recovery lifecycle: successful checkpoint clears document-info error")
        check(cleared_info.get("checkpoint") == second_checkpoint_path and
              cleared_info.get("revision") == result(second_checkpoint).get("revision") and
              cleared_info.get("sequence") == second_sequence,
              "recovery lifecycle: document-info reports the new checkpoint state")
        recovered_new = client.request("recovery-recover", {"session": lifecycle_session})
        check(ok(recovered_new) and
              result(recovered_new).get("checkpoint") == second_checkpoint_path,
              "recovery lifecycle: new checkpoint is the recoverable offer")
        restored_copy = os.path.join(workdir, "recovery-lifecycle-restored.mad")
        shutil.copyfile(second_checkpoint_path, restored_copy)
        lifecycle_reader = ServeClient(argv, env)
        try:
            opened_restored = lifecycle_reader.request("open", {"path": restored_copy})
            check(ok(opened_restored),
                  "recovery lifecycle: new checkpoint opens in a fresh process")
            restored_layout = result(lifecycle_reader.request(
                "layout-model", {"handle": result(opened_restored).get("handle")}))
            restored_texts = [item.get("text") for item in restored_layout.get("elements", [])]
            check("RECOVERY LIFECYCLE EDIT ONE" in restored_texts and
                  "RECOVERY LIFECYCLE EDIT TWO" in restored_texts,
                  "recovery lifecycle: new checkpoint carries both edits")
        finally:
            if lifecycle_reader.proc.poll() is None:
                lifecycle_reader.proc.kill()
                lifecycle_reader.proc.wait(timeout=10)
        check(file_digest(lifecycle_path) == lifecycle_digest,
              "recovery lifecycle: checkpoints leave the saved source unchanged")

        # Unchanged-revision refresh failure and recovery.  touchSession renews
        # the owner lease and then rewrites session metadata; the blocker makes
        # that metadata write fail while the checkpoint identity stays put.  A
        # later successful refresh clears the error on the unchanged path.
        session_metadata = os.path.join(lifecycle_dir, "session.json")
        metadata_backup = session_metadata + ".saved"
        before_refresh_info = result(client.request(
            "document-info", {"handle": lifecycle_handle})).get("recovery", {})
        os.replace(session_metadata, metadata_backup)
        try:
            os.mkdir(session_metadata)
            try:
                refresh_failure = client.request(
                    "recovery-checkpoint", {"handle": lifecycle_handle})
                refresh_message = error_message(refresh_failure)
                refresh_failure_info = result(client.request(
                    "document-info", {"handle": lifecycle_handle})).get("recovery", {})
                check(not ok(refresh_failure) and "session.json" in refresh_message,
                      "recovery lifecycle: unchanged-revision refresh failure reports its error")
                check(bool(refresh_failure_info.get("error")) and
                      refresh_failure_info.get("error") == refresh_message,
                      "recovery lifecycle: document-info exposes the refresh error")
                check(refresh_failure_info.get("session") == before_refresh_info.get("session") and
                      refresh_failure_info.get("checkpoint") == before_refresh_info.get("checkpoint") and
                      refresh_failure_info.get("revision") == before_refresh_info.get("revision") and
                      refresh_failure_info.get("sequence") == before_refresh_info.get("sequence"),
                      "recovery lifecycle: refresh failure preserves session checkpoint revision and sequence")
                check(os.path.exists(second_checkpoint_path),
                      "recovery lifecycle: refresh failure keeps the last checkpoint")
                refresh_failure_again = client.request(
                    "recovery-checkpoint", {"handle": lifecycle_handle})
                refresh_failure_again_info = result(client.request(
                    "document-info", {"handle": lifecycle_handle})).get("recovery", {})
                check(not ok(refresh_failure_again) and
                      bool(refresh_failure_again_info.get("error")) and
                      refresh_failure_again_info.get("error") == error_message(refresh_failure_again),
                      "recovery lifecycle: repeated refresh failure cannot clear the error")
            finally:
                if os.path.isdir(session_metadata):
                    os.rmdir(session_metadata)
        finally:
            if os.path.exists(metadata_backup):
                os.replace(metadata_backup, session_metadata)
        refresh_recovered = client.request("recovery-checkpoint", {"handle": lifecycle_handle})
        check(ok(refresh_recovered) and result(refresh_recovered).get("unchanged") is True,
              "recovery lifecycle: unchanged checkpoint after refresh recovery reports unchanged")
        refresh_cleared_info = result(client.request(
            "document-info", {"handle": lifecycle_handle})).get("recovery", {})
        check(not refresh_cleared_info.get("error"),
              "recovery lifecycle: successful refresh clears document-info error")
        check(refresh_cleared_info.get("checkpoint") == before_refresh_info.get("checkpoint") and
              refresh_cleared_info.get("revision") == before_refresh_info.get("revision") and
              refresh_cleared_info.get("sequence") == before_refresh_info.get("sequence"),
              "recovery lifecycle: successful refresh preserves the checkpoint identity")

        # Post-commit failure: the checkpoint and revision sidecar are durable,
        # but metadata publication fails.  The error must name the committed
        # checkpoint, document-info must expose that state, and a retry must
        # refresh rather than write a duplicate checkpoint.
        third_add = client.request("add-element", {
            "handle": lifecycle_handle, "section": lifecycle_detail,
            "kind": "label", "x": 64, "y": 10})
        third_element = max((e.get("id", 0) for e in result(third_add).get("elements", [])),
                            default=0)
        check(ok(third_add) and third_element > 0,
              "recovery lifecycle: committed-failure edit added")
        check(ok(client.request("set-element-content", {
            "handle": lifecycle_handle, "element": third_element,
            "content": {"text": "RECOVERY LIFECYCLE EDIT THREE"}})),
              "recovery lifecycle: committed-failure edit content set")
        committed_backup = session_metadata + ".committed.saved"
        os.replace(session_metadata, committed_backup)
        try:
            os.mkdir(session_metadata)
            try:
                committed_failure = client.request(
                    "recovery-checkpoint", {"handle": lifecycle_handle})
                committed_message = error_message(committed_failure)
                committed_info = result(client.request(
                    "document-info", {"handle": lifecycle_handle})).get("recovery", {})
                check(not ok(committed_failure) and "committed" in committed_message.lower(),
                      "recovery lifecycle: post-commit failure reports the committed checkpoint")
                check(bool(committed_info.get("error")) and
                      committed_info.get("error") == committed_message,
                      "recovery lifecycle: document-info reports the post-commit failure")
                committed_path = committed_info.get("checkpoint", "")
                committed_sequence = committed_info.get("sequence", 0)
                check(committed_path and committed_path != second_checkpoint_path and
                      os.path.exists(committed_path),
                      "recovery lifecycle: committed checkpoint is durable despite metadata failure")
                check(int(committed_sequence) == int(second_sequence) + 1,
                      "recovery lifecycle: committed checkpoint advances the durable sequence")
                check(os.path.exists(second_checkpoint_path),
                      "recovery lifecycle: prior checkpoint survives post-commit metadata failure")
            finally:
                if os.path.isdir(session_metadata):
                    os.rmdir(session_metadata)
        finally:
            if os.path.exists(committed_backup):
                os.replace(committed_backup, session_metadata)
        committed_retry = client.request("recovery-checkpoint", {"handle": lifecycle_handle})
        check(ok(committed_retry) and result(committed_retry).get("unchanged") is True,
              "recovery lifecycle: retry after committed failure takes unchanged-refresh path")
        committed_cleared_info = result(client.request(
            "document-info", {"handle": lifecycle_handle})).get("recovery", {})
        check(not committed_cleared_info.get("error") and
              committed_cleared_info.get("checkpoint") == committed_path and
              committed_cleared_info.get("sequence") == committed_sequence,
              "recovery lifecycle: successful retry clears the post-commit error")
        duplicate_checkpoint = os.path.join(
            lifecycle_dir, "checkpoint-%d.mad" % (int(committed_sequence) + 1))
        check(not os.path.exists(duplicate_checkpoint),
              "recovery lifecycle: committed retry does not write a duplicate checkpoint")
        check(result(client.request(
            "recovery-recover", {"session": lifecycle_session})).get("checkpoint") == committed_path,
              "recovery lifecycle: committed checkpoint is the recoverable offer")

        # Successful discard clears an unresolved recovery error and session state.
        fourth_add = client.request("add-element", {
            "handle": lifecycle_handle, "section": lifecycle_detail,
            "kind": "label", "x": 88, "y": 10})
        fourth_element = max((e.get("id", 0) for e in result(fourth_add).get("elements", [])),
                             default=0)
        check(ok(fourth_add) and fourth_element > 0,
              "recovery lifecycle: discard-failure edit added")
        check(ok(client.request("set-element-content", {
            "handle": lifecycle_handle, "element": fourth_element,
            "content": {"text": "RECOVERY LIFECYCLE EDIT FOUR"}})),
              "recovery lifecycle: discard-failure edit content set")
        discard_blocked_revision = os.path.join(
            lifecycle_dir, "checkpoint-%d.revision" % (int(committed_sequence) + 1))
        os.mkdir(discard_blocked_revision)
        try:
            before_discard_failure = client.request(
                "recovery-checkpoint", {"handle": lifecycle_handle})
            check(not ok(before_discard_failure),
                  "recovery lifecycle: failure before discard is raised")
        finally:
            if os.path.isdir(discard_blocked_revision):
                os.rmdir(discard_blocked_revision)
        before_discard_info = result(client.request(
            "document-info", {"handle": lifecycle_handle})).get("recovery", {})
        check(bool(before_discard_info.get("error")),
              "recovery lifecycle: recovery error is unresolved before discard")
        check(result(client.request("recovery-discard",
                                    {"session": lifecycle_session})).get("discarded") is True,
              "recovery lifecycle: session discarded")
        after_discard_info = result(client.request(
            "document-info", {"handle": lifecycle_handle})).get("recovery", {})
        check(not after_discard_info.get("error") and
              after_discard_info.get("session") is None,
              "recovery lifecycle: successful discard clears the obsolete recovery error")

        # --- a second process sees a live lease; a killed one leaves it abandoned --
        # The owner lease is what lets one editor distinguish another active window
        # from work left behind by an unexpected termination.
        crashed_path = os.path.join(workdir, "crashed.mad")
        shutil.copy(fixture, crashed_path)
        crashed_client = ServeClient(argv, env)
        try:
            crashed_open = crashed_client.request("open", {"path": crashed_path})
            check(ok(crashed_open), "crash session: open a copy")
            crashed_handle = result(crashed_open).get("handle")
            crashed_checkpoint = crashed_client.request("recovery-checkpoint", {"handle": crashed_handle})
            check(ok(crashed_checkpoint), "crash session: write a checkpoint")
            crash_session = result(crashed_checkpoint).get("session", "")
            check(isinstance(crash_session, str) and len(crash_session) > 0,
                  "crash session: names the session")
            crashed_digest = file_digest(crashed_path)

            other_listing = client.request("recovery-list", {"path": crashed_path})
            other_listed = next((s for s in result(other_listing).get("sessions", [])
                                 if s.get("session") == crash_session), None)
            check(other_listed is not None and other_listed.get("live") is True,
                  "a second process sees another editor's session live")
            live_discard = client.request("recovery-discard", {"session": crash_session})
            check(not ok(live_discard) and "in use" in error_message(live_discard),
                  "a live session is not discarded out from under its editor")

            crashed_client.proc.kill()
            crashed_client.proc.wait(timeout=10)
            abandoned = client.request("recovery-list", {"path": crashed_path})
            abandoned_session = next((s for s in result(abandoned).get("sessions", [])
                                      if s.get("session") == crash_session), None)
            check(abandoned_session is not None and abandoned_session.get("live") is False,
                  "a killed process leaves an abandoned session")
            check(file_digest(crashed_path) == crashed_digest,
                  "the abandoned checkpoint never rewrote the saved document")

            recovered_crash = client.request("recovery-recover", {"session": crash_session})
            check(ok(recovered_crash) and os.path.exists(result(recovered_crash).get("checkpoint", "")),
                  "the abandoned checkpoint can be recovered")

            # A dedicated editor process recovers the killed checkpoint, edits,
            # checkpoints again, and is killed in turn.  The relaunch below must
            # offer the second edit under a distinct working identity.
            recovery_client = ServeClient(argv, env)
            try:
                adopt_open = recovery_client.request(
                    "open", {"path": result(recovered_crash).get("checkpoint", "")})
                check(ok(adopt_open), "the checkpoint opens as a working document")
                adopt_handle = result(adopt_open).get("handle")
                adopt_before = recovery_client.request("document-info", {"handle": adopt_handle})
                check(ok(adopt_before) and result(adopt_before).get("dirty") is False,
                      "a freshly opened checkpoint is not yet a dirty working copy")
                adopted = recovery_client.request("recovery-adopt",
                                                  {"handle": adopt_handle, "session": crash_session})
                working_session = result(adopted).get("session", "")
                check(ok(adopted) and result(adopted).get("dirty") is True,
                      "recovery-adopt binds the working copy to the original")
                check(isinstance(working_session, str) and working_session not in ("", crash_session),
                      "adoption creates a distinct working session")
                check(result(adopted).get("recoveredFrom") == crash_session,
                      "adoption records the source session")
                check(result(adopted).get("sequence") == 1,
                      "the seeded working checkpoint starts at sequence 1")
                adopt_info = recovery_client.request("document-info", {"handle": adopt_handle})
                adopt_recovery = result(adopt_info).get("recovery", {})
                check(ok(adopt_info) and result(adopt_info).get("dirty") is True,
                      "the adopted working copy stays dirty")
                check(adopt_recovery.get("session") == working_session and
                      adopt_recovery.get("recoveredFrom") == crash_session,
                      "document-info reports the adopted working session and its source")

                # Author one static label in the recovered root layout, then
                # checkpoint under the new session and die without saving.
                root_layout = result(recovery_client.request(
                    "layout-model", {"handle": adopt_handle})).get("sections", [])
                detail = next((section.get("id", 0) for section in root_layout
                               if section.get("type") == 5), 0)
                check(detail > 0, "the recovered layout has a detail band")
                added = recovery_client.request("add-element",
                                                {"handle": adopt_handle, "section": detail,
                                                 "kind": "label", "x": 16, "y": 10})
                element = max((item.get("id", 0) for item in result(added).get("elements", [])),
                              default=0)
                check(ok(added) and element > 0, "the second editor adds a label")
                check(ok(recovery_client.request(
                    "set-element-content",
                    {"handle": adopt_handle, "element": element,
                     "content": {"text": "SECOND CRASH EDIT"}})),
                      "the second editor changes the label text")
                second_checkpoint = recovery_client.request(
                    "recovery-checkpoint", {"handle": adopt_handle})
                check(ok(second_checkpoint) and result(second_checkpoint).get("session") == working_session,
                      "the second editor checkpoints under its working session")
                check(result(second_checkpoint).get("sequence") == 2,
                      "the second checkpoint advances the durable sequence")
                second_checkpoint_path = result(second_checkpoint).get("checkpoint", "")
                check(os.path.basename(second_checkpoint_path) == "checkpoint-2.mad",
                      "the second checkpoint does not reuse the old revision as a file name")
            finally:
                if recovery_client.proc.poll() is None:
                    recovery_client.proc.kill()
                    recovery_client.proc.wait(timeout=10)

            after_second = result(client.request("recovery-list", {"path": crashed_path})).get("sessions", [])
            second_listed = next((s for s in after_second if s.get("session") == working_session), None)
            check(second_listed is not None and second_listed.get("live") is False,
                  "the killed second editor leaves its working session recoverable")
            check(second_listed.get("sequence") == 2 and
                  second_listed.get("checkpoint") == second_checkpoint_path,
                  "the listing reports the second edit's durable checkpoint")
            check(all(s.get("session") != crash_session for s in after_second),
                  "the recovered source session is not offered a second time")
            check(file_digest(crashed_path) == crashed_digest,
                  "neither crash rewrote the saved document")

            relaunch_open = client.request("open", {"path": second_checkpoint_path})
            check(ok(relaunch_open), "the second edit's checkpoint opens after relaunch")
            relaunch_handle = result(relaunch_open).get("handle")
            relaunched = client.request("recovery-adopt",
                                        {"handle": relaunch_handle, "session": working_session})
            check(ok(relaunched) and result(relaunched).get("recoveredFrom") == working_session,
                  "the second crash is adopted from its working session")
            resumed_session = result(relaunched).get("session", "")
            relaunch_layout = result(client.request("layout-model",
                                                    {"handle": relaunch_handle})).get("elements", [])
            check(any(item.get("text") == "SECOND CRASH EDIT" for item in relaunch_layout),
                  "the second edit survives the second crash and relaunch")
            check(ok(client.request("recovery-discard", {"session": resumed_session})),
                  "the resumed working session can be discarded")
        finally:
            if crashed_client.proc.poll() is None:
                crashed_client.proc.kill()
                crashed_client.proc.wait(timeout=10)

        # --- competing publication identities -------------------------------------
        # Two sessions review the same saved report.  The first must export the
        # generation it reviewed even after the second publishes a later one; a
        # token that is unavailable must fail rather than fall back to the latest.
        reader_a = ServeClient(argv, env)
        reader_b = ServeClient(argv, env)
        try:
            open_a = reader_a.request("open", {"path": sales_document})
            open_b = reader_b.request("open", {"path": sales_document})
            check(ok(open_a) and ok(open_b),
                  "generation: two sessions open the saved report")
            handle_a = result(open_a).get("handle")
            handle_b = result(open_b).get("handle")
            refresh_a = reader_a.request("refresh", {"handle": handle_a})
            generation_a = result(refresh_a).get("generation")
            check(ok(refresh_a) and isinstance(generation_a, str) and generation_a,
                  "generation: the first session publishes a named generation")
            refresh_b = reader_b.request("refresh", {"handle": handle_b})
            generation_b = result(refresh_b).get("generation")
            check(ok(refresh_b) and isinstance(generation_b, str) and generation_b
                  and generation_b != generation_a,
                  "generation: a second session publishes a different generation")
            node_a = reader_a.request("node-result", {"handle": handle_a})
            check(result(node_a).get("generation") == generation_a,
                  "generation: the first session's reviewed node keeps its generation")
            export_a = reader_a.request("export", {"handle": handle_a, "format": "csv",
                                                   "generation": generation_a})
            check(ok(export_a) and result(export_a).get("generation") == generation_a,
                  "generation: a pinned export returns the reviewed generation")
            export_b = reader_b.request("export", {"handle": handle_b, "format": "csv",
                                                   "generation": generation_b})
            check(ok(export_b) and result(export_b).get("generation") == generation_b,
                  "generation: the competing session exports its own generation")
            stale = reader_a.request("export", {"handle": handle_a, "format": "csv",
                                                "generation": "99999999-0000-0000-0000-000000000000"})
            check(not ok(stale) and not result(stale).get("data"),
                  "generation: an unavailable pin is refused, never substituted")

            # --- strict reviewed-generation identity ----------------------------------
            # The first session keeps its reviewed generation in memory; the source and a
            # second publication change under it.  Its pinned bytes must not move.
            export_a_data = result(export_a).get("data", "")
            source_changed = sqlite3.connect(sales_db)
            source_changed.execute("UPDATE sales SET amount = 600.00 WHERE id = 2")
            source_changed.commit()
            source_changed.close()
            refresh_b2 = reader_b.request("refresh", {"handle": handle_b})
            generation_b2 = result(refresh_b2).get("generation")
            check(ok(refresh_b2) and isinstance(generation_b2, str) and generation_b2
                  and generation_b2 != generation_b,
                  "generation strict: the competing session publishes changed data")
            pinned_a2 = reader_a.request("export", {"handle": handle_a, "format": "csv",
                                                    "generation": generation_a})
            pinned_a2_data = result(pinned_a2).get("data", "")
            check(ok(pinned_a2) and "60.00" in pinned_a2_data and "600.00" not in pinned_a2_data,
                  "generation strict: the first session exports its reviewed bytes, not the change")
            pinned_b2 = reader_b.request("export", {"handle": handle_b, "format": "csv",
                                                    "generation": generation_b2})
            pinned_b2_data = result(pinned_b2).get("data", "")
            check(ok(pinned_b2) and "600.00" in pinned_b2_data,
                  "generation strict: the competing session exports its changed bytes")
            ordinary_a = reader_a.request("export", {"handle": handle_a, "format": "csv"})
            check(ok(ordinary_a) and "600.00" not in result(ordinary_a).get("data", ""),
                  "generation strict: an omitted generation keeps the session's ordinary result")

            malformed = [
                ("empty-string", ""),
                ("whitespace", "   \t "),
                ("null", None),
                ("number", 7),
                ("boolean", True),
                ("array", []),
                ("object", {"token": generation_a}),
            ]
            for name, value in malformed:
                inline = reader_a.request("export", {"handle": handle_a, "format": "csv",
                                                     "generation": value})
                check(not ok(inline) and not result(inline).get("data"),
                      "generation strict: %s generation is refused inline" % name)
                target = os.path.join(workdir, "malformed-%s.csv" % name)
                with open(target, "w", encoding="utf-8") as handle_out:
                    handle_out.write("keep %s" % name)
                file_export = reader_a.request("export", {"handle": handle_a, "format": "csv",
                                                           "generation": value, "path": target})
                check(not ok(file_export), "generation strict: %s generation is refused for a file" % name)
                with open(target, encoding="utf-8") as handle_in:
                    check(handle_in.read() == "keep %s" % name,
                          "generation strict: %s failure preserves the destination" % name)

            unavailable_target = os.path.join(workdir, "unavailable.csv")
            with open(unavailable_target, "w", encoding="utf-8") as handle_out:
                handle_out.write("keep unavailable")
            unavailable_inline = reader_a.request(
                "export", {"handle": handle_a, "format": "csv",
                           "generation": "99999999-0000-0000-0000-000000000000"})
            check(not ok(unavailable_inline) and not result(unavailable_inline).get("data"),
                  "generation strict: an unavailable generation returns no data")
            unavailable_file = reader_a.request(
                "export", {"handle": handle_a, "format": "csv",
                           "generation": "99999999-0000-0000-0000-000000000000",
                           "path": unavailable_target})
            check(not ok(unavailable_file), "generation strict: an unavailable file export fails")
            with open(unavailable_target, encoding="utf-8") as handle_in:
                check(handle_in.read() == "keep unavailable",
                      "generation strict: an unavailable file export preserves the destination")

            # Composed reports: a two-source composition has distinct root and leaf
            # results.  A token belonging to the other node must fail before it is
            # installed, and a correct leaf token must export the leaf's bytes to both
            # the inline and file forms.
            # A fresh one-child composition has distinct, in-memory root and leaf
            # generations.  A token belonging to the other node must fail before it is
            # installed, and the correct leaf token must export the leaf's bytes to both
            # the inline and file forms.
            strict_path = os.path.join(workdir, "strict-composition.mad")
            shutil.copyfile(fixture, strict_path)
            composed_reader = ServeClient(argv, env)
            try:
                composed_open = composed_reader.request("open", {"path": strict_path})
                composed_handle = result(composed_open).get("handle")
                composed_convert = composed_reader.request(
                    "convert", {"handle": composed_handle, "childName": "invoices"})
                composed_queries = result(composed_convert).get("queries", [])
                composed_leaf = next((q.get("id") for q in composed_queries
                                      if not q.get("isRoot")), 0)
                composed_refresh = composed_reader.request(
                    "refresh", {"handle": composed_handle})
                root_node = composed_reader.request("node-result",
                                                    {"handle": composed_handle})
                leaf_node = composed_reader.request("node-result",
                                                    {"handle": composed_handle,
                                                     "query": composed_leaf})
                root_generation = result(root_node).get("generation")
                leaf_generation = result(leaf_node).get("generation")
                check(ok(composed_open) and ok(composed_convert) and ok(composed_refresh)
                      and composed_leaf > 0 and ok(root_node) and ok(leaf_node)
                      and isinstance(root_generation, str)
                      and isinstance(leaf_generation, str)
                      and root_generation != leaf_generation,
                      "generation strict: the composed root and leaf have distinct generations")
                wrong_target = os.path.join(workdir, "wrong-node.csv")
                with open(wrong_target, "w", encoding="utf-8") as handle_out:
                    handle_out.write("keep wrong node")
                wrong_leaf = composed_reader.request(
                    "export", {"handle": composed_handle, "query": composed_leaf,
                               "format": "csv", "generation": root_generation})
                check(not ok(wrong_leaf) and not result(wrong_leaf).get("data"),
                      "generation strict: the root token cannot export the leaf")
                wrong_root = composed_reader.request(
                    "export", {"handle": composed_handle, "format": "csv",
                               "generation": leaf_generation})
                check(not ok(wrong_root) and not result(wrong_root).get("data"),
                      "generation strict: the leaf token cannot export the root")
                wrong_file = composed_reader.request(
                    "export", {"handle": composed_handle, "query": composed_leaf,
                               "format": "csv", "generation": root_generation,
                               "path": wrong_target})
                check(not ok(wrong_file),
                      "generation strict: a wrong-node file export fails")
                with open(wrong_target, encoding="utf-8") as handle_in:
                    check(handle_in.read() == "keep wrong node",
                          "generation strict: a wrong-node failure preserves the destination")
                root_after = composed_reader.request("node-result",
                                                     {"handle": composed_handle})
                leaf_after = composed_reader.request("node-result",
                                                     {"handle": composed_handle,
                                                      "query": composed_leaf})
                check(result(root_after).get("generation") == root_generation and
                      result(leaf_after).get("generation") == leaf_generation,
                      "generation strict: wrong-node attempts do not replace the reviewed results")

                leaf_inline = composed_reader.request(
                    "export", {"handle": composed_handle, "query": composed_leaf,
                               "format": "csv", "generation": leaf_generation})
                leaf_data = result(leaf_inline).get("data", "")
                leaf_target = os.path.join(workdir, "leaf-pinned.csv")
                leaf_file = composed_reader.request(
                    "export", {"handle": composed_handle, "query": composed_leaf,
                               "format": "csv", "generation": leaf_generation,
                               "path": leaf_target})
                check(ok(leaf_inline) and leaf_data and ok(leaf_file) and
                      result(leaf_file).get("generation") == leaf_generation,
                      "generation strict: the composed leaf exports its reviewed generation inline and to a file")
                with open(leaf_target, encoding="utf-8", newline="") as handle_in:
                    leaf_file_data = handle_in.read()
                    check(leaf_file_data == leaf_data,
                          "generation strict: the composed leaf's file bytes equal its inline bytes")
            finally:
                composed_reader.close()

            # A receipt-backed generation that is not in a fresh session's memory follows
            # the same identity rules and exports the published bytes.
            receipt_reader = ServeClient(argv, env)
            try:
                receipt_open = receipt_reader.request("open", {"path": sales_document})
                receipt_handle = result(receipt_open).get("handle")
                receipt_inline = receipt_reader.request(
                    "export", {"handle": receipt_handle, "format": "csv",
                               "generation": generation_b2})
                receipt_data = result(receipt_inline).get("data", "")
                check(ok(receipt_inline) and "600.00" in receipt_data and
                      result(receipt_inline).get("generation") == generation_b2,
                      "generation strict: a receipt-backed generation exports after reopen")
                receipt_target = os.path.join(workdir, "receipt-backed.csv")
                receipt_file = receipt_reader.request(
                    "export", {"handle": receipt_handle, "format": "csv",
                               "generation": generation_b2, "path": receipt_target})
                check(ok(receipt_file) and result(receipt_file).get("generation") == generation_b2,
                      "generation strict: the receipt-backed file export succeeds")
                with open(receipt_target, encoding="utf-8", newline="") as handle_in:
                    receipt_file_data = handle_in.read()
                    check(receipt_file_data == receipt_data,
                          "generation strict: the receipt-backed file bytes equal the inline bytes")
            finally:
                receipt_reader.close()

            restore_source = sqlite3.connect(sales_db)
            restore_source.execute("UPDATE sales SET amount = 60.00 WHERE id = 2")
            restore_source.commit()
            restore_source.close()
        finally:
            reader_a.close()
            reader_b.close()

        # --- per-handle close ------------------------------------------------------
        close_info = client.request("engine-info")
        close_caps = result(close_info).get("capabilities", [])
        check(ok(close_info) and "close" in close_caps,
              "engine-info advertises the per-handle close capability")
        for bad_handle in (True, False, "1", 1.5, 0, -1, 2147483648, 4294967296, None):
            for close_method in ("close", "document-info", "recovery-discard"):
                bad = client.request(close_method, {"handle": bad_handle})
                bad_error = bad.get("error", {})
                check(not ok(bad) and bad_error.get("code") == 1
                      and bad_error.get("reason") == "invalid_handle",
                      "%s: malformed handle %r is refused as invalid_handle" % (close_method, bad_handle))
        for missing_key in ("close", "document-info", "recovery-discard"):
            missing = client.request(missing_key, {})
            check(not ok(missing) and missing.get("error", {}).get("reason") == "invalid_handle",
                  "%s: a missing handle is refused as invalid_handle" % missing_key)
        for close_method in ("close", "document-info"):
            unknown = client.request(close_method, {"handle": 2147483647})
            check(not ok(unknown) and unknown.get("error", {}).get("code") == 1
                  and unknown.get("error", {}).get("reason") == "unknown_handle",
                  "%s: a positive unissued handle is refused as unknown_handle" % close_method)

        # One process: two handles on one report and one on another.  Pin a
        # reviewed generation on the first handle, publish a distinct generation
        # through the sibling, then close the sibling.
        close_shared = os.path.join(workdir, "close-shared.mad")
        close_other = os.path.join(workdir, "close-other.mad")
        shutil.copy(fixture, close_shared)
        shutil.copy(fixture, close_other)
        close_shared_digest = file_digest(close_shared)
        close_other_digest = file_digest(close_other)
        close_h1 = result(client.request("open", {"path": close_shared})).get("handle")
        close_h2 = result(client.request("open", {"path": close_shared})).get("handle")
        close_h3 = result(client.request("open", {"path": close_other})).get("handle")
        check(isinstance(close_h1, int) and isinstance(close_h2, int) and isinstance(close_h3, int)
              and close_h1 < close_h2 < close_h3,
              "close: handles are positive and monotonically allocated")
        reviewed_refresh = client.request("refresh", {"handle": close_h1})
        check(ok(reviewed_refresh) and result(reviewed_refresh).get("published") is True,
              "close: first handle publishes the reviewed generation")
        gen_a = result(client.request("node-result", {"handle": close_h1})).get("generation")
        reviewed_export = client.request("export", {"handle": close_h1, "format": "csv",
                                                    "generation": gen_a})
        reviewed_bytes = result(reviewed_export).get("data", "")
        check(ok(reviewed_export) and bool(reviewed_bytes)
              and result(reviewed_export).get("generation") == gen_a,
              "close: reviewed generation A exports its exact bytes")
        sibling_refresh = client.request("refresh", {"handle": close_h2})
        check(ok(sibling_refresh) and result(sibling_refresh).get("published") is True,
              "close: the sibling publishes a distinct generation")
        gen_b = result(client.request("node-result", {"handle": close_h2})).get("generation")
        check(isinstance(gen_a, str) and isinstance(gen_b, str) and gen_a != gen_b,
              "close: reviewed A and published B are distinct generations")
        # The first handle still holds the reviewed A pin; the sibling's refresh
        # moved the shared publication to B.
        sibling_closed = client.request("close", {"handle": close_h2})
        check(ok(sibling_closed) and result(sibling_closed).get("handle") == close_h2
              and result(sibling_closed).get("closed") is True,
              "close: sibling handle closes with explicit success")
        still_a = client.request("export", {"handle": close_h1, "format": "csv",
                                           "generation": gen_a})
        check(ok(still_a) and result(still_a).get("generation") == gen_a
              and result(still_a).get("data", "") == reviewed_bytes,
              "close: closing the sibling leaves the remaining reader's reviewed A bytes exact")
        current_reader = client.request("open", {"path": close_shared})
        current_handle = result(current_reader).get("handle") if ok(current_reader) else None
        check(ok(current_reader) and result(client.request("node-result", {"handle": current_handle})).get("generation") == gen_b,
              "close: generation B remains the shared publication after the sibling closes")
        if isinstance(current_handle, int):
            first_close = client.request("close", {"handle": current_handle})
            repeated_close = client.request("close", {"handle": current_handle})
            check(ok(first_close) and result(first_close).get("closed") is True
                  and not ok(repeated_close)
                  and repeated_close.get("error", {}).get("reason") == "closed_handle",
                  "close: repeated close is refused as closed_handle without side effects")

        # Stale requests for a closed handle never touch another document and
        # never write their destination.
        stale_export_path = os.path.join(workdir, "stale-export-must-not-exist.csv")
        stale_info = client.request("document-info", {"handle": close_h2})
        stale_mutation = client.request("set-paper-size", {"handle": close_h2, "paperSize": 2})
        stale_export = client.request("export", {"handle": close_h2, "format": "csv",
                                                 "path": stale_export_path})
        stale_close = client.request("close", {"handle": close_h2})
        for label, response in (("info", stale_info), ("mutation", stale_mutation),
                                ("export", stale_export), ("close", stale_close)):
            check(not ok(response) and response.get("error", {}).get("reason") == "closed_handle"
                  and response.get("error", {}).get("code") == 1,
                  "close: stale %s on a closed handle is refused as closed_handle" % label)
        check(not os.path.exists(stale_export_path),
              "close: a stale export writes no destination")
        check(result(client.request("layout-model", {"handle": close_h3}))
              == result(client.request("layout-model", {"handle": close_h3})),
              "close: stale closed-handle requests leave other handles unchanged")
        stale_recovery_discard = client.request(
            "recovery-discard", {"session": "00000000-0000-0000-0000-000000000000", "handle": close_h2})
        stale_recovery_invalid = client.request(
            "recovery-discard", {"session": "00000000-0000-0000-0000-000000000000", "handle": True})
        check(not ok(stale_recovery_discard)
              and stale_recovery_discard.get("error", {}).get("reason") == "closed_handle"
              and not ok(stale_recovery_invalid)
              and stale_recovery_invalid.get("error", {}).get("reason") == "invalid_handle",
              "close: recovery-discard validates a supplied handle before session work")

        # Highest handle closed, then every allocation route issues a fresh,
        # higher identifier (no reuse); replay stale requests against the new map.
        close_h3_closed = client.request("close", {"handle": close_h3})
        check(ok(close_h3_closed) and result(close_h3_closed).get("closed") is True,
              "close: the highest handle closes")
        sentinel_open = client.request("open", {"path": close_other})
        sentinel_handle = result(sentinel_open).get("handle")
        sentinel_close = client.request("close", {"handle": sentinel_handle})
        check(ok(sentinel_open) and isinstance(sentinel_handle, int)
              and ok(sentinel_close) and result(sentinel_close).get("closed") is True,
              "close: an issued handle after the closed highest closes cleanly")
        failed_open = client.request("open", {"path": os.path.join(workdir, "close-missing.mad")})
        check(not ok(failed_open), "close: a failed open is refused before allocation")
        empty_path = os.path.join(workdir, "close-empty.mad")
        created_empty = client.request("create-empty", {"path": empty_path})
        handle_empty = result(created_empty).get("handle")
        create_path = os.path.join(workdir, "close-created.mad")
        created_new = client.request("create", {"path": create_path, "driver": "sqlite3",
                                                "file": sales_db})
        handle_create = result(created_new).get("handle")
        reopened = client.request("open", {"path": close_other})
        handle_reopened = result(reopened).get("handle")
        check(ok(created_empty) and isinstance(handle_empty, int) and handle_empty == sentinel_handle + 1,
              "close: a failed open consumes no handle and create-empty allocates the next identifier")
        check(ok(created_new) and isinstance(handle_create, int) and handle_create > handle_empty,
              "close: create allocates a fresh handle without reuse")
        check(ok(reopened) and isinstance(handle_reopened, int) and handle_reopened > handle_create,
              "close: open allocates a fresh handle without reuse")
        if isinstance(handle_reopened, int):
            before_new = result(client.request("layout-model", {"handle": handle_reopened}))
            for stale_method, stale_params in (
                    ("document-info", {"handle": close_h3}),
                    ("layout-model", {"handle": close_h3}),
                    ("set-paper-size", {"handle": close_h3, "paperSize": 2}),
                    ("export", {"handle": close_h3, "format": "csv",
                                "path": os.path.join(workdir, "closed-h3.csv")})):
                stale = client.request(stale_method, stale_params)
                check(not ok(stale) and stale.get("error", {}).get("reason") == "closed_handle",
                      "close: stale %s after reuse check stays closed_handle" % stale_method)
            after_new = result(client.request("layout-model", {"handle": handle_reopened}))
            check(before_new == after_new,
                  "close: stale closed-handle requests leave the new document unchanged")
            check(not os.path.exists(os.path.join(workdir, "closed-h3.csv")),
                  "close: stale closed-handle export leaves no destination")
        for cleanup_handle in (handle_empty, handle_create, handle_reopened):
            if isinstance(cleanup_handle, int):
                cleaned = client.request("close", {"handle": cleanup_handle})
                check(ok(cleaned) and result(cleaned).get("closed") is True,
                      "close: a clean newly opened handle closes")
        closed_h1 = client.request("close", {"handle": close_h1})
        check(ok(closed_h1) and result(closed_h1).get("handle") == close_h1,
              "close: the remaining reviewed reader closes cleanly")
        check(file_digest(close_shared) == close_shared_digest
              and file_digest(close_other) == close_other_digest,
              "close: source document bytes are preserved")

        # Closing a handle that owns a preview session result and a composed
        # result releases each handle without disturbing other handles.
        preview_close_path = os.path.join(workdir, "close-preview.mad")
        shutil.copy(fixture, preview_close_path)
        preview_close_handle = result(client.request("open", {"path": preview_close_path})).get("handle")
        preview_refresh = client.request("refresh", {"handle": preview_close_handle, "rows": 3})
        preview_info = result(client.request("document-info", {"handle": preview_close_handle}))
        check(ok(preview_refresh) and result(preview_refresh).get("published") is False
              and preview_info.get("sessionResult") is True,
              "close: preview refresh creates a handle-owned session result")
        preview_closed = client.request("close", {"handle": preview_close_handle})
        check(ok(preview_closed) and result(preview_closed).get("closed") is True,
              "close: a clean handle with a preview result closes and releases it")
        composed_close = client.request("open", {"path": composition_path})
        composed_close_handle = result(composed_close).get("handle") if ok(composed_close) else None
        check(ok(composed_close) and isinstance(composed_close_handle, int),
              "close: open a composed report handle")
        if isinstance(composed_close_handle, int):
            composed_node = client.request("node-result", {"handle": composed_close_handle})
            composed_closed = client.request("close", {"handle": composed_close_handle})
            check(ok(composed_node) and ok(composed_closed)
                  and result(composed_closed).get("closed") is True,
                  "close: a composed report handle closes after reading its result")

        # Dirty work refuses close and stays usable; recovery evidence is
        # preserved until an explicit save or discard resolves it.
        dirty_path = os.path.join(workdir, "close-dirty.mad")
        shutil.copy(fixture, dirty_path)
        dirty_handle = result(client.request("open", {"path": dirty_path})).get("handle")
        dirty_layout = result(client.request("layout-model", {"handle": dirty_handle}))
        dirty_section = next(s["id"] for s in dirty_layout.get("sections", [])
                             if s.get("title") == "Report Detail")
        edited = client.request("set-section", {"handle": dirty_handle,
                                                "section": dirty_section, "height": 133})
        check(ok(edited), "close: edit creates unsaved work")
        refused_dirty = client.request("close", {"handle": dirty_handle})
        check(not ok(refused_dirty) and refused_dirty.get("error", {}).get("reason") == "dirty_document",
              "close: dirty close is refused as dirty_document")
        dirty_info = result(client.request("document-info", {"handle": dirty_handle}))
        check(dirty_info.get("dirty") is True,
              "close: a refused dirty close leaves the edits intact and usable")
        checkpoint = client.request("recovery-checkpoint", {"handle": dirty_handle})
        check(ok(checkpoint) and result(checkpoint).get("session"),
              "close: dirty work can checkpoint a recovery session")
        dirty_session = result(checkpoint).get("session")
        refused_dirty_recovery = client.request("close", {"handle": dirty_handle})
        check(not ok(refused_dirty_recovery)
              and refused_dirty_recovery.get("error", {}).get("reason") == "dirty_document",
              "close: dirty close stays refused while recovery evidence exists")
        check(ok(client.request("recovery-discard", {"session": dirty_session})),
              "close: explicit recovery-discard resolves the recovery session")
        refused_after_discard = client.request("close", {"handle": dirty_handle})
        check(not ok(refused_after_discard)
              and refused_after_discard.get("error", {}).get("reason") == "dirty_document",
              "close: recoverable edits persisted internally remain dirty after discard")
        saved_dirty = client.request("write", {"handle": dirty_handle, "out": dirty_path})
        check(ok(saved_dirty), "close: explicit save writes the dirty working definition")
        closed_dirty = client.request("close", {"handle": dirty_handle})
        check(ok(closed_dirty) and result(closed_dirty).get("closed") is True,
              "close: explicit save then close succeeds")
        check(ok(client.request("engine-info")),
              "close: the serve process remains alive after closing handles")

        # Clean documents with active recovery ownership refuse close until the
        # owned session is explicitly discarded; unrelated sessions survive.
        recovery_paths = [os.path.join(workdir, "close-recovery-%d.mad" % i) for i in range(3)]
        recovery_handles = []
        for path in recovery_paths:
            shutil.copy(fixture, path)
            recovery_handles.append(result(client.request("open", {"path": path})).get("handle"))
        recovery_sessions = []
        for recovery_handle in recovery_handles:
            cp = client.request("recovery-checkpoint", {"handle": recovery_handle})
            recovery_sessions.append(result(cp).get("session") if ok(cp) else None)
        check(all(isinstance(s, str) and s for s in recovery_sessions),
              "close: clean handles can hold recovery sessions")
        refused_recovery = client.request("close", {"handle": recovery_handles[0]})
        check(not ok(refused_recovery) and refused_recovery.get("error", {}).get("reason") == "recovery_active",
              "close: active recovery ownership refuses close as recovery_active")
        check(ok(client.request("recovery-discard", {"session": recovery_sessions[0]})),
              "close: discarding the owned recovery session is explicit")
        closed_recovery = client.request("close", {"handle": recovery_handles[0]})
        check(ok(closed_recovery) and result(closed_recovery).get("closed") is True,
              "close: close succeeds after resolving the owned recovery session")
        listed = result(client.request("recovery-list", {})).get("sessions", [])
        listed_ids = [entry.get("session") for entry in listed if isinstance(entry, dict)]
        check(recovery_sessions[1] in listed_ids and recovery_sessions[2] in listed_ids,
              "close: unrelated recovery sessions remain after closing a sibling handle")
        check(ok(client.request("recovery-close", {"session": recovery_sessions[1]})),
              "close: recovery-close remains the recovery-session discard path")
        recovery_closed = client.request("close", {"handle": recovery_handles[1]})
        recovery_second_close = client.request("close", {"handle": recovery_handles[1]})
        check(ok(recovery_closed) and result(recovery_closed).get("closed") is True
              and not ok(recovery_second_close)
              and recovery_second_close.get("error", {}).get("reason") == "closed_handle",
              "close: close after recovery-close succeeds; a second close is closed_handle")
        check(ok(client.request("recovery-discard", {"session": recovery_sessions[2]}))
              and ok(client.request("close", {"handle": recovery_handles[2]})),
              "close: the remaining recovery handle resolves and closes")

        # A handled save conflict leaves the work dirty and refuses close until
        # an explicit Save As makes the session clean.
        conflict_close_path = os.path.join(workdir, "close-conflict.mad")
        shutil.copy(fixture, conflict_close_path)
        conflict_close_handle = result(client.request("open", {"path": conflict_close_path})).get("handle")
        with open(conflict_close_path, "ab") as conflict_file:
            conflict_file.write(b"\0")
        conflict_layout = result(client.request("layout-model", {"handle": conflict_close_handle}))
        conflict_section = next(s["id"] for s in conflict_layout.get("sections", [])
                                if s.get("title") == "Report Detail")
        client.request("set-section", {"handle": conflict_close_handle,
                                       "section": conflict_section, "height": 144})
        conflict_failed = client.request("write", {"handle": conflict_close_handle, "out": conflict_close_path})
        check(not ok(conflict_failed) and "changed on disk" in error_message(conflict_failed),
              "close: handled save conflict refuses the overwrite")
        check(not ok(client.request("close", {"handle": conflict_close_handle}))
              and client.request("close", {"handle": conflict_close_handle}).get("error", {}).get("reason") == "dirty_document",
              "close: conflicted dirty work stays protected")
        conflict_as = os.path.join(workdir, "close-conflict-as.mad")
        saved_as = client.request("write", {"handle": conflict_close_handle, "out": conflict_as})
        check(ok(saved_as) and os.path.exists(conflict_as),
              "close: Save As resolves the conflict by saving a clean copy")
        check(ok(client.request("close", {"handle": conflict_close_handle})),
              "close: close succeeds after Save As")

        # EOF after an explicit close ends the process cleanly.
        eof_client = ServeClient(argv, env)
        try:
            eof_path = os.path.join(workdir, "close-eof.mad")
            shutil.copy(fixture, eof_path)
            eof_handle = result(eof_client.request("open", {"path": eof_path})).get("handle")
            eof_closed = eof_client.request("close", {"handle": eof_handle})
            check(ok(eof_closed) and result(eof_closed).get("closed") is True,
                  "close: EOF session closes its clean handle")
            eof_client.proc.stdin.close()
            eof_rc = eof_client.proc.wait(timeout=30)
            check(eof_rc == 0, "close: EOF after close exits 0")
        finally:
            try:
                eof_client.proc.kill()
            except Exception:
                pass
            eof_client.stderr_reader.join(timeout=2)

        # --- unknown query ---------------------------------------------------------
        unknown = client.request("layout-model", {"handle": handle, "query": 987654321})
        check(not ok(unknown), "layout-model?query=unknown is refused")
        check("no query 987654321" in error_message(unknown), "the unknown query error names the id")
        for malformed_query in (0, -1, True, False, "1", 1.5, [], {}, None):
            for method, extra in (("describe", {}), ("node-result", {}),
                                  ("export", {"format": "csv"})):
                params = {"handle": handle, "query": malformed_query}
                params.update(extra)
                refused = client.request(method, params)
                check(not ok(refused) and not result(refused).get("data"),
                      "%s: malformed query %r is refused" % (method, malformed_query))
        for malformed_rows in (0, -1, True, "3", 1.5, 1e20, 9007199254740993, [], {}, None):
            refused_rows = client.request("refresh", {"handle": handle,
                                                      "rows": malformed_rows})
            check(not ok(refused_rows),
                  "refresh: malformed rows %r is refused" % (malformed_rows,))
        for malformed_path in (7, True, [], {}, None):
            refused_path = client.request("export", {"handle": handle,
                                                     "format": "csv",
                                                     "path": malformed_path})
            check(not ok(refused_path) and not result(refused_path).get("data"),
                  "export: malformed path %r is refused" % (malformed_path,))

        # --- shutdown --------------------------------------------------------------
        client.request("shutdown")
    finally:
        client.close()
        if workdir is not None:
            shutil.rmtree(workdir, ignore_errors=True)

    print("")
    print("MADSERVE %d passed, %d failed" % (passed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
