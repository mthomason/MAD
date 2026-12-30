#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Regression tests for the Compressor ensure lock in Compressor/build.sh.

Run with: python3 -I Compressor/tests/ensure_lock_test.py

Each test builds a disposable Compressor fixture under a temporary directory
(copying the real build.sh and lib/common.sh, with a trivial recipe and
matrix), then drives the real build.sh CLI with the system Bash.  Path shims
in that fixture observe the real mkdir/cat/rm calls and provide bounded
barriers around them; nothing in the production script changes for tests.
"""

import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
COMPRESSOR = HERE.parent
BUILD_SH = COMPRESSOR / "build.sh"
COMMON_SH = COMPRESSOR / "lib" / "common.sh"
BASH = "/bin/bash"

MATRIX = """\
lib version sha url ios sim mac minios minmac deps
fixturelib 1.0.0 - https://example.invalid/fixture.tar.gz arm64 arm64 arm64 13.0 11.0 -
"""

RECIPE = """\
#!/bin/bash
role="${LOCK_TEST_ROLE:-none}"
barrier="${LOCK_TEST_BARRIER:-}"
exit_code="${LOCK_TEST_EXIT_CODE:-0}"
owns_mutex=0
cleanup() {
\tif [[ "${owns_mutex}" == "1" ]]; then
\t\t/bin/rmdir "${barrier}/mutex" 2>/dev/null || true
\tfi
}
trap cleanup EXIT
if [[ -n "${barrier}" ]]; then
\tprintf '%s\\n' "$$" >> "${barrier}/recipe.starts"
\tif /bin/mkdir "${barrier}/mutex" 2>/dev/null; then
\t\towns_mutex=1
\telse
\t\tprintf '%s\\n' "${role}" >> "${barrier}/overlap"
\tfi
\t: > "${barrier}/${role}.recipe_started"
\tif [[ "${LOCK_TEST_HOLD:-0}" == "1" ]]; then
\t\tn=0
\t\twhile [[ ! -e "${barrier}/${role}.recipe_release" && "${n}" -lt 600 ]]; do
\t\t\t/bin/sleep 0.05
\t\t\tn=$((n + 1))
\t\tdone
\t\tif [[ ! -e "${barrier}/${role}.recipe_release" ]]; then
\t\t\texit 98
\t\tfi
\tfi
fi
exit "${exit_code}"
"""

RM_SHIM = """\
#!/bin/bash
barrier="${LOCK_TEST_BARRIER:-}"
role="${LOCK_TEST_ROLE:-}"
lockdir="${LOCK_TEST_LOCKDIR:-}"
hits=0
for arg in "$@"; do
\t[[ "${arg}" == "${lockdir}" ]] && hits=1
done
if [[ -n "${barrier}" && -n "${role}" && "${hits}" == "1" ]]; then
\tprintf 'rm\\n' >> "${barrier}/${role}.rm.log"
fi
/bin/rm "$@"
status=$?
if [[ "${status}" -eq 0 && "${hits}" == "1" && "${LOCK_TEST_PAUSE_RM_AFTER:-0}" == "1" ]]; then
\tif [[ -n "${barrier}" && ! -e "${barrier}/${role}.rm_paused" ]]; then
\t\t: > "${barrier}/${role}.rm_paused"
\t\t: > "${barrier}/${role}.rm_done"
\t\tn=0
\t\twhile [[ ! -e "${barrier}/${role}.rm_resume" && "${n}" -lt 600 ]]; do
\t\t\t/bin/sleep 0.05
\t\t\tn=$((n + 1))
\t\tdone
\t\tif [[ ! -e "${barrier}/${role}.rm_resume" ]]; then
\t\t\texit 99
\t\tfi
\tfi
fi
exit "${status}"
"""

MKDIR_SHIM = """\
#!/bin/bash
barrier="${LOCK_TEST_BARRIER:-}"
role="${LOCK_TEST_ROLE:-}"
lockdir="${LOCK_TEST_LOCKDIR:-}"
hits=0
for arg in "$@"; do
\t[[ "${arg}" == "${lockdir}" ]] && hits=1
done
if [[ -n "${barrier}" && -n "${role}" && "${hits}" == "1" ]]; then
\tprintf 'mkdir\\n' >> "${barrier}/${role}.mkdir.log"
fi
if [[ "${hits}" == "1" ]]; then
\t/bin/mkdir "$@"
\tstatus=$?
\tif [[ -n "${barrier}" && -n "${role}" ]]; then
\t\tprintf '%s\\n' "${status}" >> "${barrier}/${role}.mkdir.status"
\tfi
\tif [[ "${status}" -eq 0 && "${LOCK_TEST_PAUSE_MKDIR_LOCK:-0}" == "1" && -n "${barrier}" && ! -e "${barrier}/${role}.mkdir_paused" ]]; then
\t\t: > "${barrier}/${role}.mkdir_paused"
\t\t: > "${barrier}/${role}.mkdir_acquired"
\t\tn=0
\t\twhile [[ ! -e "${barrier}/${role}.mkdir_resume" && "${n}" -lt 600 ]]; do
\t\t\t/bin/sleep 0.05
\t\t\tn=$((n + 1))
\t\tdone
\t\tif [[ ! -e "${barrier}/${role}.mkdir_resume" ]]; then
\t\t\texit 99
\t\tfi
\tfi
\texit "${status}"
fi
exec /bin/mkdir "$@"
"""

CAT_SHIM = """\
#!/bin/bash
barrier="${LOCK_TEST_BARRIER:-}"
role="${LOCK_TEST_ROLE:-}"
lockdir="${LOCK_TEST_LOCKDIR:-}"
target=""
for arg in "$@"; do
\ttarget="${arg}"
done
if [[ "${target}" == "${lockdir}/pid" && -n "${barrier}" && -n "${role}" ]]; then
\tprintf 'cat\\n' >> "${barrier}/${role}.cat.log"
\t/bin/cat "$@"
\tstatus=$?
\tif [[ "${LOCK_TEST_PAUSE_CAT_PID_AFTER:-0}" == "1" && ! -e "${barrier}/${role}.cat_paused" ]]; then
\t\t: > "${barrier}/${role}.cat_paused"
\t\t: > "${barrier}/${role}.cat_done"
\t\tn=0
\t\twhile [[ ! -e "${barrier}/${role}.cat_resume" && "${n}" -lt 600 ]]; do
\t\t\t/bin/sleep 0.05
\t\t\tn=$((n + 1))
\t\tdone
\t\tif [[ ! -e "${barrier}/${role}.cat_resume" ]]; then
\t\t\texit 99
\t\tfi
\tfi
\texit "${status}"
fi
if [[ -n "${barrier}" && -n "${role}" && "${target}" == "${lockdir}"/pid.break.* ]]; then
\tprintf 'claim\\n' >> "${barrier}/${role}.claim.log"
\t/bin/cat "$@"
\tstatus=$?
\tif [[ "${LOCK_TEST_PAUSE_CLAIM_AFTER:-0}" == "1" && ! -e "${barrier}/${role}.claim_paused" ]]; then
\t\t: > "${barrier}/${role}.claim_paused"
\t\t: > "${barrier}/${role}.claim_done"
\t\tn=0
\t\twhile [[ ! -e "${barrier}/${role}.claim_resume" && "${n}" -lt 600 ]]; do
\t\t\t/bin/sleep 0.05
\t\t\tn=$((n + 1))
\t\tdone
\t\tif [[ ! -e "${barrier}/${role}.claim_resume" ]]; then
\t\t\texit 99
\t\tfi
\tfi
\texit "${status}"
fi
exec /bin/cat "$@"
"""


class EnsureLockTest(unittest.TestCase):
	def setUp(self):
		self._tmp = tempfile.TemporaryDirectory(prefix="mad-compressor-lock-")
		self.root = Path(self._tmp.name)
		self.compressor = self.root / "Compressor"
		(self.compressor / "lib" / "recipes").mkdir(parents=True)
		shutil.copy2(BUILD_SH, self.compressor / "build.sh")
		shutil.copy2(COMMON_SH, self.compressor / "lib" / "common.sh")
		(self.compressor / "matrix.conf").write_text(MATRIX, encoding="utf-8")
		recipe = self.compressor / "lib" / "recipes" / "fixturelib.sh"
		recipe.write_text(RECIPE, encoding="utf-8")
		recipe.chmod(0o755)
		self.shim = self.root / "shim"
		self.shim.mkdir()
		for name, body in (("rm", RM_SHIM), ("mkdir", MKDIR_SHIM), ("cat", CAT_SHIM)):
			path = self.shim / name
			path.write_text(body, encoding="utf-8")
			path.chmod(0o755)
		self.barrier = self.root / "barrier"
		self.barrier.mkdir()
		self.lockdir = self.compressor / "build" / ".ensure.lock.d"
		self.procs = []

	def tearDown(self):
		for proc in self.procs:
			if proc.poll() is None:
				self._kill(proc)
			if proc.stdout is not None:
				proc.stdout.close()
			if proc.stderr is not None:
				proc.stderr.close()
		self._tmp.cleanup()

	def _kill(self, proc):
		try:
			os.killpg(proc.pid, signal.SIGKILL)
		except OSError:
			try:
				proc.kill()
			except OSError:
				pass
		try:
			proc.wait(timeout=5)
		except subprocess.TimeoutExpired:
			pass

	def start(self, role, **flags):
		env = os.environ.copy()
		env["PATH"] = str(self.shim) + os.pathsep + env.get("PATH", "")
		env["LOCK_TEST_ROLE"] = role
		env["LOCK_TEST_BARRIER"] = str(self.barrier)
		env["LOCK_TEST_LOCKDIR"] = str(self.lockdir)
		for key, value in flags.items():
			env[key] = str(value)
		proc = subprocess.Popen(
			[BASH, str(self.compressor / "build.sh"), "fixturelib"],
			env=env,
			cwd=str(self.root),
			stdin=subprocess.DEVNULL,
			stdout=subprocess.PIPE,
			stderr=subprocess.PIPE,
			text=True,
			start_new_session=True,
		)
		self.procs.append(proc)
		return proc

	def finish(self, proc, timeout=15):
		try:
			out, err = proc.communicate(timeout=timeout)
		except subprocess.TimeoutExpired:
			self._kill(proc)
			out, err = proc.communicate()
			self.fail("build.sh timed out\nstdout:\n%s\nstderr:\n%s" % (out, err))
		return proc.returncode, out, err

	def wait_file(self, path, timeout=10):
		deadline = time.time() + timeout
		while not path.exists():
			if time.time() > deadline:
				self.fail("timed out waiting for barrier %s" % path.name)
			time.sleep(0.01)

	def wait_until(self, predicate, description, timeout=10):
		deadline = time.time() + timeout
		while not predicate():
			if time.time() > deadline:
				self.fail("timed out waiting for %s" % description)
			time.sleep(0.01)

	def release(self, role, name):
		(self.barrier / ("%s.%s" % (role, name))).touch()

	def lines(self, path):
		if not path.exists():
			return 0
		return len([line for line in path.read_text(encoding="utf-8").splitlines() if line])

	def lock_owner(self):
		pid_file = self.lockdir / "pid"
		if not pid_file.is_file():
			return None
		return pid_file.read_text(encoding="utf-8").strip()

	def diagnostic(self, label, proc, result):
		code, out, err = result
		return "%s exit=%s\nstdout:\n%s\nstderr:\n%s" % (label, code, out, err)

	# 1. A paused after its first removal, B acquires and pauses before its PID
	# write, A exits, B resumes: B must finish successfully.
	def test_first_release_cannot_remove_successor_before_pid_write(self):
		a = self.start("A", LOCK_TEST_PAUSE_RM_AFTER="1")
		self.wait_file(self.barrier / "A.rm_done")
		self.assertFalse(self.lockdir.exists(), "A's first removal left the lock directory behind")

		b = self.start("B", LOCK_TEST_PAUSE_MKDIR_LOCK="1")
		self.wait_file(self.barrier / "B.mkdir_acquired")
		self.assertTrue(self.lockdir.is_dir())
		self.assertFalse((self.lockdir / "pid").exists())

		self.release("A", "rm_resume")
		a_result = self.finish(a)
		lock_survived_a = self.lockdir.is_dir()
		self.release("B", "mkdir_resume")
		b_result = self.finish(b)

		self.assertEqual(a_result[0], 0, self.diagnostic("A", a, a_result))
		self.assertEqual(b_result[0], 0, self.diagnostic("B", b, b_result))
		self.assertTrue(lock_survived_a, "A's exit removed the successor's lock directory")
		self.assertEqual(self.lines(self.barrier / "A.rm.log"), 1, "A removed the lock more than once")
		self.assertEqual(self.lines(self.barrier / "B.rm.log"), 1, "B did not remove exactly its own lock")
		self.assertTrue((self.barrier / "A.recipe_started").exists())
		self.assertTrue((self.barrier / "B.recipe_started").exists())
		self.assertFalse((self.barrier / "overlap").exists(), "recipes overlapped")
		self.assertFalse(self.lockdir.exists(), "final lock directory was not cleaned up")

	# 2. B has fully recorded ownership before A exits.  B keeps exclusive
	# access; a third contender waits until B releases; cleanup is complete.
	def test_recorded_successor_keeps_exclusive_access_until_release(self):
		a = self.start("A", LOCK_TEST_PAUSE_RM_AFTER="1")
		self.wait_file(self.barrier / "A.rm_done")

		b = self.start("B", LOCK_TEST_HOLD="1")
		self.wait_file(self.barrier / "B.recipe_started")
		self.assertEqual(self.lock_owner(), str(b.pid))

		self.release("A", "rm_resume")
		a_result = self.finish(a)
		self.assertEqual(a_result[0], 0, self.diagnostic("A", a, a_result))
		self.assertTrue(self.lockdir.is_dir(), "A's exit removed B's recorded lock")
		self.assertEqual(self.lock_owner(), str(b.pid), "A's exit changed B's lock owner")

		c = self.start("C", LOCK_TEST_PAUSE_CAT_PID_AFTER="1")
		self.wait_file(self.barrier / "C.cat_done")
		self.assertFalse((self.barrier / "C.recipe_started").exists(), "C entered while B held the lock")
		self.assertEqual(self.lock_owner(), str(b.pid))
		self.release("C", "cat_resume")
		self.wait_until(lambda: self.lines(self.barrier / "C.mkdir.log") >= 2, "C's second lock attempt")
		self.assertFalse((self.barrier / "C.recipe_started").exists(), "C entered while B held the lock")

		self.release("B", "recipe_release")
		b_result = self.finish(b)
		c_result = self.finish(c)
		self.assertEqual(b_result[0], 0, self.diagnostic("B", b, b_result))
		self.assertEqual(c_result[0], 0, self.diagnostic("C", c, c_result))
		self.assertFalse((self.barrier / "overlap").exists(), "recipes overlapped")
		self.assertTrue((self.barrier / "C.recipe_started").exists())
		self.assertFalse(self.lockdir.exists(), "final lock directory was not cleaned up")

	def test_normal_sequential_control(self):
		first = self.start("S1")
		first_result = self.finish(first)
		self.assertEqual(first_result[0], 0, self.diagnostic("S1", first, first_result))
		self.assertFalse(self.lockdir.exists())
		second = self.start("S2")
		second_result = self.finish(second)
		self.assertEqual(second_result[0], 0, self.diagnostic("S2", second, second_result))
		self.assertFalse(self.lockdir.exists())
		self.assertTrue((self.barrier / "S1.recipe_started").exists())
		self.assertTrue((self.barrier / "S2.recipe_started").exists())
		self.assertFalse((self.barrier / "overlap").exists())

	# 3. A delayed contender acting on an old dead PID must not remove a live
	# replacement; competing waiters recover a dead owner safely.
	def test_stale_dead_owner_with_competing_waiters(self):
		sleeper = subprocess.Popen(["/bin/sleep", "30"])
		dead_pid = sleeper.pid
		sleeper.kill()
		sleeper.wait()
		with self.assertRaises(ProcessLookupError):
			os.kill(dead_pid, 0)
		self.lockdir.mkdir(parents=True)
		(self.lockdir / "pid").write_text("%s\n" % dead_pid, encoding="utf-8")

		w2 = self.start("W2", LOCK_TEST_PAUSE_CAT_PID_AFTER="1")
		self.wait_file(self.barrier / "W2.cat_done")

		w1 = self.start("W1", LOCK_TEST_HOLD="1")
		self.wait_file(self.barrier / "W1.recipe_started")
		self.assertEqual(self.lock_owner(), str(w1.pid))

		self.release("W2", "cat_resume")

		def w2_acted():
			if self.lines(self.barrier / "W2.cat.log") >= 2:
				return True
			return (self.barrier / "W2.recipe_started").exists()

		self.wait_until(w2_acted, "W2 to act on the old dead PID")
		self.assertTrue(self.lockdir.is_dir(), "W2 removed W1's live lock")
		self.assertEqual(self.lock_owner(), str(w1.pid), "W2 replaced W1's live lock")
		self.assertFalse((self.barrier / "W2.recipe_started").exists(), "W2 entered while W1 held the lock")
		self.assertFalse((self.barrier / "overlap").exists(), "recipes overlapped")

		self.release("W1", "recipe_release")
		w1_result = self.finish(w1)
		w2_result = self.finish(w2)
		self.assertEqual(w1_result[0], 0, self.diagnostic("W1", w1, w1_result))
		self.assertEqual(w2_result[0], 0, self.diagnostic("W2", w2, w2_result))
		self.assertTrue((self.barrier / "W2.recipe_started").exists())
		self.assertFalse((self.barrier / "overlap").exists(), "recipes overlapped")
		self.assertFalse(self.lockdir.exists(), "final lock directory was not cleaned up")

	# 4. A delayed contender that has claimed a live owner's pid file must not
	# let the owner's release expose a successor, and later must not delete a
	# successor that acquired after the stale directory was removed.
	def test_claimed_pid_release_and_delayed_stale_removal(self):
		sleeper = subprocess.Popen(["/bin/sleep", "30"])
		dead_pid = sleeper.pid
		sleeper.kill()
		sleeper.wait()
		self.lockdir.mkdir(parents=True)
		(self.lockdir / "pid").write_text("%s\n" % dead_pid, encoding="utf-8")

		w2 = self.start(
			"W2",
			LOCK_TEST_PAUSE_CAT_PID_AFTER="1",
			LOCK_TEST_PAUSE_CLAIM_AFTER="1",
			LOCK_TEST_PAUSE_RM_AFTER="1",
		)
		self.wait_file(self.barrier / "W2.cat_done")
		self.assertEqual(self.lock_owner(), str(dead_pid))

		w1 = self.start("W1", LOCK_TEST_HOLD="1")
		self.wait_file(self.barrier / "W1.recipe_started")
		self.assertEqual(self.lock_owner(), str(w1.pid))

		# W2 moves W1's live pid file into its stale claim and pauses after
		# reading it.
		self.release("W2", "cat_resume")
		self.wait_file(self.barrier / "W2.claim_done")
		self.assertFalse((self.lockdir / "pid").exists(), "W2 did not claim the pid file")

		# A third process starts while the claim is held; W1 then releases with
		# its pid file missing.
		b = self.start("B", LOCK_TEST_HOLD="1")
		self.release("W1", "recipe_release")
		w1_result = self.finish(w1)
		self.assertEqual(w1_result[0], 0, self.diagnostic("W1", w1, w1_result))

		# Wait until B has completed two lock attempts: failed twice when the
		# claimed directory survives, or acquired on the second when the old
		# release wrongly removed it.
		self.wait_until(
			lambda: self.lines(self.barrier / "B.mkdir.status") >= 2,
			"B's second lock attempt",
		)
		self.release("W2", "claim_resume")
		self.wait_file(self.barrier / "W2.rm_done")
		self.wait_until(
			lambda: (self.barrier / "B.recipe_started").exists() or b.poll() is not None,
			"B to enter or exit after W2's stale removal",
		)
		if b.poll() is not None:
			b_result = self.finish(b)
			self.fail("B exited instead of holding the lock after W2 acted:\n%s" % self.diagnostic("B", b, b_result))

		# B now owns the lock exclusively while W2 is paused after its removal.
		self.assertTrue(self.lockdir.is_dir(), "B's lock directory is missing after W2's stale removal")
		self.assertEqual(self.lock_owner(), str(b.pid))
		self.assertFalse((self.barrier / "W2.recipe_started").exists())

		# Resume W2: it must observe B's live pid and wait for B to release.
		self.release("W2", "rm_resume")
		self.wait_until(lambda: self.lines(self.barrier / "W2.cat.log") >= 2, "W2 to observe B's live lock")
		self.assertTrue(self.lockdir.is_dir())
		self.assertEqual(self.lock_owner(), str(b.pid), "W2 replaced B's live lock")
		self.assertFalse((self.barrier / "W2.recipe_started").exists(), "W2 entered while B held the lock")
		self.assertFalse((self.barrier / "overlap").exists(), "recipes overlapped")

		self.release("B", "recipe_release")
		b_result = self.finish(b)
		w2_result = self.finish(w2)
		self.assertEqual(b_result[0], 0, self.diagnostic("B", b, b_result))
		self.assertEqual(w2_result[0], 0, self.diagnostic("W2", w2, w2_result))
		self.assertTrue((self.barrier / "W2.recipe_started").exists())
		self.assertFalse((self.barrier / "overlap").exists(), "recipes overlapped")
		self.assertFalse(self.lockdir.exists(), "final lock directory was not cleaned up")

	def test_lock_directory_without_pid_is_not_assumed_abandoned(self):
		self.lockdir.mkdir(parents=True)
		waiter = self.start("N")
		self.wait_until(lambda: self.lines(self.barrier / "N.mkdir.log") >= 2, "waiter to retry the lock")
		self.assertTrue(self.lockdir.is_dir(), "waiter removed a lock directory without a pid file")
		self.assertFalse((self.lockdir / "pid").exists(), "waiter wrote a pid into a lock it did not acquire")
		self.assertFalse((self.barrier / "N.recipe_started").exists())
		(self.lockdir / "pid").write_text("%s\n" % os.getpid(), encoding="utf-8")
		self.wait_until(lambda: self.lines(self.barrier / "N.mkdir.log") >= 3, "waiter to retry live lock")
		self.assertEqual(self.lock_owner(), str(os.getpid()))
		self.assertFalse((self.barrier / "N.recipe_started").exists())
		self._kill(waiter)
		self.assertTrue(self.lockdir.is_dir(), "terminated waiter removed the holder's lock")
		self.assertEqual(self.lock_owner(), str(os.getpid()))

	def test_failure_releases_lock_and_preserves_failure_status(self):
		failing = self.start("F", LOCK_TEST_EXIT_CODE="1")
		result = self.finish(failing)
		self.assertNotEqual(result[0], 0, self.diagnostic("F", failing, result))
		self.assertTrue((self.barrier / "F.recipe_started").exists())
		self.assertFalse(self.lockdir.exists(), "lock leaked after recipe failure")

	def test_interrupted_holder_releases_lock_with_signal_status(self):
		holder = self.start("H", LOCK_TEST_HOLD="1")
		self.wait_file(self.barrier / "H.recipe_started")
		self.assertEqual(self.lock_owner(), str(holder.pid))
		holder.send_signal(signal.SIGTERM)
		self.release("H", "recipe_release")
		result = self.finish(holder)
		self.assertEqual(result[0], 143, self.diagnostic("H", holder, result))
		self.assertFalse(self.lockdir.exists(), "lock leaked after SIGTERM")
		self.assertFalse((self.barrier / "overlap").exists())

	def test_interrupted_waiter_never_removes_holder_lock(self):
		holder = self.start("H", LOCK_TEST_HOLD="1")
		self.wait_file(self.barrier / "H.recipe_started")
		holder_pid = str(holder.pid)
		self.assertEqual(self.lock_owner(), holder_pid)

		waiter = self.start("W")
		self.wait_until(lambda: self.lines(self.barrier / "W.cat.log") >= 1, "waiter to observe holder")
		waiter.send_signal(signal.SIGTERM)
		waiter_result = self.finish(waiter)
		waiter_status = waiter_result[0]
		if waiter_status < 0:
			waiter_status = 128 - waiter_status
		self.assertEqual(waiter_status, 143, self.diagnostic("W", waiter, waiter_result))
		self.assertFalse((self.barrier / "W.recipe_started").exists())
		self.assertTrue(self.lockdir.is_dir(), "terminated waiter removed the holder's lock")
		self.assertEqual(self.lock_owner(), holder_pid)

		self.release("H", "recipe_release")
		holder_result = self.finish(holder)
		self.assertEqual(holder_result[0], 0, self.diagnostic("H", holder, holder_result))
		self.assertTrue((self.barrier / "H.recipe_started").exists())
		self.assertFalse((self.barrier / "overlap").exists())
		self.assertFalse(self.lockdir.exists())


if __name__ == "__main__":
	unittest.main(verbosity=2)
