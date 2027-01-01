#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Serve working-copy lifecycle checks.

Starts `mad serve`, opens one live document session, triggers a failed
create (an unreachable SQLite source) and checks that:

  * the failed create's per-instance private workspace is released (no new
    mad-headless-* directory is left under the isolated temporary root);
  * the live session remains usable;
  * a sentinel directory seeded at the legacy ~/tmp/<hash>.mada default
    location is never touched;
  * a second create in the same serve process with a valid source succeeds
    and its workspace is released when the session closes.

Usage: run-working-copy-serve-tests.py path-to-mad [--fixture path]

The test isolates TMPDIR/TMP/TEMP, MAD_RECOVERY_DIR and (on POSIX) uses the
account's home only to place the exact legacy sentinel directory, which it
creates and then removes individually.  No other ~/tmp entry is touched.
"""

import argparse
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile


class Client:
    def __init__(self, mad, env):
        self.proc = subprocess.Popen(
            [mad, "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, bufsize=1, env=env)
        self.next_id = 0

    def request(self, method, params=None):
        self.next_id += 1
        self.proc.stdin.write(json.dumps({"id": self.next_id, "method": method,
                                          "params": params or {}}) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise AssertionError("serve closed: " + self.proc.stderr.read())
        return json.loads(line)

    def close(self):
        try:
            self.request("shutdown")
            self.proc.wait(timeout=15)
        except Exception:
            self.proc.kill()


def compile_legacy_hash_helper(directory):
    source = os.path.join(directory, "legacy_hash.m")
    binary = os.path.join(directory, "legacy_hash")
    with open(source, "w", encoding="utf-8") as handle:
        handle.write(
            '#import <Foundation/Foundation.h>\n'
            '#include <stdio.h>\n'
            'int main(int argc, char **argv) {\n'
            '  @autoreleasepool {\n'
            '    if (argc < 2) return 2;\n'
            '    NSString *path = [NSString stringWithUTF8String:argv[1]];\n'
            '    NSURL *url = [NSURL fileURLWithPath:path];\n'
            '    NSString *key = url.standardizedURL.path ?: url.absoluteString;\n'
            '    printf("%lu\\n", (unsigned long)key.hash);\n'
            '  }\n'
            '  return 0;\n'
            '}\n')
    try:
        flags = subprocess.check_output(["gnustep-config", "--objc-flags"], text=True).split()
        libs = subprocess.check_output(["gnustep-config", "--base-libs"], text=True).split()
        subprocess.check_call(["clang"] + flags + [source, "-o", binary] + libs,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return binary
    except Exception:
        return None


def legacy_hash(binary, path):
    return subprocess.check_output([binary, path], text=True).strip()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mad")
    parser.add_argument("--fixture", default=None)
    args = parser.parse_args()
    mad = os.path.abspath(args.mad)
    here = os.path.dirname(os.path.abspath(__file__))
    repo = os.path.dirname(os.path.dirname(here))
    fixture = args.fixture or os.path.join(repo, "CLI", "Fixtures", "London.portable.mad")
    if not os.path.exists(fixture):
        print(f"SKIP: fixture missing: {fixture}")
        return 0

    base = tempfile.mkdtemp(prefix="mad-workingcopy-")
    isolated_temp = os.path.join(base, "tmp")
    work = os.path.join(base, "work")
    os.makedirs(isolated_temp)
    os.makedirs(work)
    env = dict(os.environ)
    env["TMPDIR"] = isolated_temp
    env["TMP"] = isolated_temp
    env["TEMP"] = isolated_temp
    # Debug headless builds honour the test-only absolute root override; release
    # builds use TMPDIR / GetTempPath2W above.
    env["MAD_TEST_TEMP_ROOT"] = isolated_temp
    env["MAD_RECOVERY_DIR"] = os.path.join(base, "recovery")

    # The legacy ~/tmp sentinel is POSIX-only here: on Windows the account's
    # home may be a redirected network profile and GNUstep does not derive the
    # legacy default solely from the isolated environment.
    legacy_tmp = None
    legacy_tmp_existed = False
    if os.name == "posix":
        try:
            import pwd
            home = pwd.getpwuid(os.getuid()).pw_dir
        except Exception:
            home = os.path.expanduser("~")
        legacy_tmp = os.path.join(home, "tmp")
        legacy_tmp_existed = os.path.isdir(legacy_tmp)
        os.makedirs(legacy_tmp, exist_ok=True)

    valid_db = os.path.join(work, "valid.sqlite3")
    connection = sqlite3.connect(valid_db)
    connection.executescript("CREATE TABLE items(id INTEGER PRIMARY KEY, name TEXT);"
                             "INSERT INTO items VALUES(1,'one');")
    connection.commit()
    connection.close()
    missing_db = os.path.join(work, "missing.sqlite3")
    failed_document = os.path.join(work, "failed-create.mad")
    retry_document = os.path.join(work, "retry-create.mad")

    helper_binary = compile_legacy_hash_helper(base) if legacy_tmp is not None else None
    sentinel_dir = None
    sentinel_created = False
    if helper_binary:
        key = legacy_hash(helper_binary, failed_document)
        candidate = os.path.join(legacy_tmp, f"{key}.mada")
        if os.path.exists(candidate):
            print("NOTE: legacy sentinel path already exists; not overwriting: " + candidate)
        else:
            sentinel_dir = candidate
            os.makedirs(sentinel_dir, exist_ok=False)
            sentinel_created = True
            with open(os.path.join(sentinel_dir, "keep.txt"), "w", encoding="utf-8") as handle:
                handle.write("legacy-working-copy-sentinel")
    else:
        print("NOTE: legacy hash helper unavailable; legacy sentinel check skipped")

    checks = []
    def check(name, ok, detail=""):
        checks.append((name, ok, detail))
        print(("PASS " if ok else "FAIL ") + name + (f" ({detail})" if detail else ""))

    def workspaces():
        return sorted(name for name in os.listdir(isolated_temp) if name.startswith("mad-"))

    client = Client(mad, env)
    try:
        live = client.request("open", {"path": fixture})
        check("1 live session opens", live.get("ok") is True, str(live)[:160])
        handle = live["result"]["handle"]
        before = workspaces()
        check("1b live session workspace is visible under the isolated temp root",
              len(before) == 1, f"workspaces={before}")
        failed = client.request("create", {"path": failed_document, "driver": "sqlite3",
                                           "file": missing_db})
        check("2 failed create is refused", failed.get("ok") is False, str(failed)[:160])
        after = workspaces()
        check("3 failed create releases its workspace", before == after and len(after) == 1,
              f"before={before} after={after}")
        check("4 failed document does not exist", not os.path.exists(failed_document))
        if sentinel_dir:
            sentinel_file = os.path.join(sentinel_dir, "keep.txt")
            content = open(sentinel_file, encoding="utf-8").read() if os.path.exists(sentinel_file) else None
            check("5 legacy default sentinel survives", content == "legacy-working-copy-sentinel",
                  str(sentinel_dir))
        described = client.request("describe", {"handle": handle})
        check("6 live session remains usable", described.get("ok") is True, str(described)[:120])
        retry = client.request("create", {"path": retry_document, "driver": "sqlite3",
                                          "file": valid_db})
        check("7 same-process retry create succeeds", retry.get("ok") is True, str(retry)[:160])
        if retry.get("ok"):
            client.request("close", {"handle": retry["result"]["handle"]})
        client.request("close", {"handle": handle})
        after_close = workspaces()
        check("8 closing documents releases workspaces", after_close == [],
              f"remaining={after_close}")
    finally:
        client.close()

    if sentinel_dir and sentinel_created:
        sentinel_file = os.path.join(sentinel_dir, "keep.txt")
        if os.path.exists(sentinel_file):
            os.remove(sentinel_file)
        if os.path.isdir(sentinel_dir) and not os.listdir(sentinel_dir):
            os.rmdir(sentinel_dir)
    if legacy_tmp is not None and not legacy_tmp_existed and os.path.isdir(legacy_tmp) and not os.listdir(legacy_tmp):
        os.rmdir(legacy_tmp)
    shutil.rmtree(base, ignore_errors=True)
    failed_checks = [name for name, ok, _ in checks if not ok]
    print(f"WORKINGCOPY CHECKS: {len(checks) - len(failed_checks)}/{len(checks)} passed")
    return 0 if not failed_checks else 1


if __name__ == "__main__":
    sys.exit(main())
