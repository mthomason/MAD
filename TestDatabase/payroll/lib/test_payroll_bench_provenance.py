#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Unit tests for payroll benchmark provenance enforcement.

Runs without Docker, live databases, or a compiled MAD CLI:

    python3 -I TestDatabase/payroll/lib/test_payroll_bench_provenance.py
    python3 TestDatabase/payroll/lib/payroll_bench.py selftest
"""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import payroll_provenance as provenance  # noqa: E402


def _shell_quote(value: str) -> str:
    return "'" + value.replace("'", "'\"'\"'") + "'"


class BenchFixture:
    """A synthetic repository plus a built CLI, plist and 12 frameworks."""

    def __init__(self, root: Path, *, build_info: bool = True,
                 framework_digests="auto", dirty: bool = False):
        self.root = root
        self.repo = root / "repo"
        self.repo.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        (self.repo / "Versions.yml").write_text(
            'schema: "1"\nmacos_app_version: "0.8.0"\n', encoding="utf-8")
        self.commit = self.commit_changes("initial")
        self.build_root = root / "build"
        self.cli_dir = self.build_root / "mad-cli"
        self.cli = self.cli_dir / "mad"
        self.frameworks_dir = self.cli_dir / "Frameworks"
        self.expected_digests: dict[str, str] = {}
        self.build_values: dict | None = None
        self.version_json: dict | None = None
        self._make_frameworks()
        self.write_version_json(commit=self.commit, dirty=dirty)
        if build_info:
            self.write_build_info(commit=self.commit, dirty=dirty,
                                  framework_digests=framework_digests)

    def git(self, *args: str) -> str:
        proc = subprocess.run(
            ["git", "-C", str(self.repo), *args],
            capture_output=True, text=True, check=True)
        return proc.stdout

    def commit_changes(self, message: str, filename: str | None = None) -> str:
        if filename:
            (self.repo / filename).write_text(f"{message}\n", encoding="utf-8")
        self.git("add", "-A")
        self.git("-c", "user.email=t@example.com", "-c", "user.name=T",
                 "commit", "-qm", message)
        return self.git("rev-parse", "HEAD").strip()

    def _make_frameworks(self) -> None:
        for name in provenance.EXPECTED_FRAMEWORKS:
            framework = self.frameworks_dir / f"{name}.framework"
            binary = framework / "Versions" / "A" / name
            binary.parent.mkdir(parents=True)
            binary.write_bytes(f"framework-{name}".encode("utf-8"))
            (framework / "Versions" / "Current").symlink_to("A")
            self.expected_digests[name] = hashlib.sha256(binary.read_bytes()).hexdigest()

    def framework_binary(self, name: str) -> Path:
        return self.frameworks_dir / f"{name}.framework" / "Versions" / "A" / name

    def write_version_json(self, *, commit: str, dirty: bool,
                           overrides: dict | None = None,
                           payload: dict | None = None,
                           raw_stdout: str | None = None,
                           exit_code: int = 0) -> None:
        payload = dict(payload) if payload is not None else {
            "engineVersion": "9.1",
            "engineRevision": "r7",
            "sourceCommit": commit,
            "sourceCommitShort": commit[:8],
            "sourceDirty": dirty,
            "appVersion": "0.8.0",
            "protocolVersion": 2,
            "commandContractVersion": 2,
            "madqlVersions": [1],
        }
        if overrides:
            payload.update(overrides)
        self.version_json = payload
        text = raw_stdout if raw_stdout is not None else json.dumps(payload)
        script = (
            "#!/bin/sh\n"
            'if [ "$1" = "version" ]; then\n'
            f"\tprintf '%s\\n' {_shell_quote(text)}\n"
            f"\texit {int(exit_code)}\n"
            "fi\n"
            "exit 0\n"
        )
        self.cli.parent.mkdir(parents=True, exist_ok=True)
        self.cli.write_text(script, encoding="utf-8")
        os.chmod(self.cli, 0o755)

    def write_build_info(self, *, commit: str, dirty: bool,
                         framework_digests="auto",
                         overrides: dict | None = None,
                         raw: bytes | None = None) -> None:
        values = {
            "MADAppVersion": "0.8.0",
            "MADAppBuild": "7",
            "MADBuildNumber": "7",
            "MADEngineVersion": "9.1",
            "MADEngineRevision": "r7",
            "MADSourceCommit": commit,
            "MADSourceCommitShort": commit[:8],
            "MADSourceDirty": dirty,
            "MADBuildDate": "2026-12-16T00:00:00Z",
            "MADServeProtocolVersion": "2",
            "MADContainerFormat": "1.0",
            "MADStoreRevision": "2",
        }
        if framework_digests == "auto":
            values["MADFrameworkDigests"] = dict(self.expected_digests)
        elif isinstance(framework_digests, dict):
            values["MADFrameworkDigests"] = dict(framework_digests)
        if overrides:
            values.update(overrides)
        self.build_values = values
        path = self.cli_dir / "MADBuildInfo.plist"
        if raw is not None:
            path.write_bytes(raw)
        else:
            with open(path, "wb") as handle:
                plistlib.dump(values, handle)


class ProvenanceTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="mad-prov-")
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self._count = 0

    def make_fixture(self, **kwargs) -> BenchFixture:
        self._count += 1
        root = self.root / f"case-{self._count}"
        return BenchFixture(root, **kwargs)

    def collect(self, fixture: BenchFixture, **kwargs) -> dict:
        kwargs.setdefault("env", {})
        return provenance.collect_provenance(fixture.repo, fixture.cli, **kwargs)

    def test_clean_strict_ok_and_records_identity(self):
        fixture = self.make_fixture()
        result = self.collect(fixture, mode="strict")
        self.assertEqual(result["status"], "ok", result["reasons"])
        self.assertEqual(result["label"], "verified-clean")
        self.assertTrue(result["releaseEligible"])
        self.assertFalse(result["developmentBuild"])
        self.assertTrue(result["strictAcceptable"])
        self.assertEqual(result["mismatches"], [])
        self.assertEqual(result["deviations"], [])
        self.assertEqual(result["expectedCommit"], fixture.commit)
        self.assertEqual(result["repository"]["commit"], fixture.commit)
        self.assertFalse(result["repository"]["dirty"])
        executable = result["executable"]
        self.assertEqual(executable["path"], str(fixture.cli.absolute()))
        self.assertEqual(executable["resolvedPath"], str(fixture.cli.resolve()))
        self.assertEqual(executable["sha256"],
                         hashlib.sha256(fixture.cli.read_bytes()).hexdigest())
        self.assertEqual(executable["bytes"], fixture.cli.stat().st_size)
        self.assertIsNotNone(executable["mtimeEpoch"])
        self.assertTrue(executable["mtimeIso"].endswith("Z"))
        embedded = result["embedded"]
        self.assertEqual(embedded["sourceCommit"], fixture.commit)
        self.assertIs(embedded["sourceDirty"], False)
        self.assertEqual(embedded["buildInfoPath"],
                         str(fixture.cli_dir / "MADBuildInfo.plist"))
        self.assertEqual(embedded["versionJson"]["sourceCommit"], fixture.commit)
        self.assertTrue(embedded["agreement"]["commitMatches"])
        self.assertTrue(embedded["agreement"]["dirtyMatches"])
        self.assertTrue(embedded["agreement"]["engineVersionMatches"])
        self.assertTrue(embedded["agreement"]["engineRevisionMatches"])
        frameworks = result["frameworks"]
        self.assertTrue(frameworks["exists"])
        self.assertEqual(frameworks["expectedCount"], 12)
        self.assertEqual(len(frameworks["frameworks"]), 12)
        self.assertEqual(frameworks["missing"], [])
        self.assertEqual(frameworks["unexpected"], [])
        self.assertEqual(frameworks["buildRecordedDigests"], fixture.expected_digests)
        self.assertTrue(frameworks["digestEvidencePresent"])
        self.assertTrue(frameworks["digestEvidenceComplete"])
        seen = set()
        for entry in frameworks["frameworks"]:
            name = entry["name"]
            seen.add(name)
            self.assertIn(name, provenance.EXPECTED_FRAMEWORKS)
            self.assertTrue(entry["exists"])
            self.assertEqual(entry["sha256"], fixture.expected_digests[name])
            self.assertTrue(entry["digestMatches"])
            self.assertIsNotNone(entry["mtimeEpoch"])
            self.assertTrue(entry["mtimeIso"].endswith("Z"))
            self.assertTrue(entry["binaryPath"].startswith(str(fixture.frameworks_dir)))
            self.assertTrue(entry["binaryResolvedPath"].endswith(f"Versions/A/{name}"))
            self.assertGreater(entry["bytes"], 0)
        self.assertEqual(seen, set(provenance.EXPECTED_FRAMEWORKS))
        self.assertEqual(result["buildConfiguration"]["configurationHint"],
                         provenance.DEFAULT_CONFIGURATION_HINT)
        self.assertEqual(result["buildConfiguration"]["configurationHintSource"], "default")
        self.assertEqual(result["buildConfiguration"]["buildDate"], "2026-12-16T00:00:00Z")
        self.assertTrue(all(result["checks"][key] for key in (
            "expectedCommitResolved", "repositoryClean", "repositoryCommitMatchesExpected",
            "executableExists", "executableHashRecorded", "buildInfoPresent",
            "versionJsonPresent", "embeddedAgreementComplete",
            "embeddedCommitMatchesRepository", "embeddedClean",
            "frameworkDirectoryPresent", "expectedFrameworksPresent",
            "frameworkDigestEvidencePresent", "frameworkDigestEvidenceComplete",
            "allFrameworkDigestsMatch", "buildConfigurationRecorded")))
        provenance.enforce_provenance(result)
        banner = provenance.format_provenance_banner(result, "pre-run")
        self.assertIn("status=OK", banner)
        self.assertIn("releaseEligible=yes", banner)
        self.assertIn(fixture.commit, banner)

    def test_dirty_repository_strict_refuses_dev_accepts_and_labels(self):
        fixture = self.make_fixture()
        (fixture.repo / "scratch.txt").write_text("uncommitted\n", encoding="utf-8")
        strict = self.collect(fixture, mode="strict")
        self.assertEqual(strict["status"], "mismatch")
        self.assertFalse(strict["releaseEligible"])
        self.assertFalse(strict["strictAcceptable"])
        self.assertTrue(any(reason.startswith("repository_dirty:")
                            for reason in strict["deviations"]), strict["deviations"])
        with self.assertRaises(provenance.ProvenanceError) as caught:
            provenance.enforce_provenance(strict, stage="pre-run")
        self.assertIn("strict mode", str(caught.exception))
        self.assertIn("repository_dirty", str(caught.exception))
        self.assertIn("--provenance dev", str(caught.exception))
        dev = self.collect(fixture, mode="dev")
        self.assertEqual(dev["status"], "dev")
        self.assertEqual(dev["label"], "development-build")
        self.assertFalse(dev["releaseEligible"])
        self.assertTrue(dev["developmentBuild"])
        self.assertTrue(any(reason.startswith("repository_dirty:")
                            for reason in dev["deviations"]))
        provenance.enforce_provenance(dev)
        banner = provenance.format_provenance_banner(dev, "pre-run")
        self.assertIn("status=DEV", banner)
        self.assertIn("development-build", banner)
        self.assertIn("releaseEligible=NO", banner)
        self.assertIn("DEVIATION repository_dirty", banner)

    def test_dirty_embedded_build_with_dirty_repo_is_dev(self):
        fixture = self.make_fixture(dirty=True)
        (fixture.repo / "work.txt").write_text("pending\n", encoding="utf-8")
        strict = self.collect(fixture, mode="strict")
        self.assertEqual(strict["status"], "mismatch")
        self.assertTrue(any(reason.startswith("embedded_source_dirty:")
                            for reason in strict["deviations"]))
        dev = self.collect(fixture, mode="dev")
        self.assertEqual(dev["status"], "dev")
        self.assertEqual(dev["label"], "development-build")
        self.assertFalse(dev["releaseEligible"])
        self.assertTrue(any(reason.startswith("embedded_source_dirty:")
                            for reason in dev["deviations"]))
        self.assertFalse(any("embedded_commit_mismatch" in reason
                             for reason in dev["mismatches"]))

    def test_clean_repository_dev_is_labelled_development_build(self):
        fixture = self.make_fixture()
        dev = self.collect(fixture, mode="dev")
        self.assertEqual(dev["status"], "dev")
        self.assertEqual(dev["label"], "development-build")
        self.assertFalse(dev["releaseEligible"])
        self.assertTrue(dev["developmentBuild"])
        self.assertEqual(dev["mismatches"], [])
        strict = self.collect(fixture, mode="strict")
        self.assertEqual(strict["status"], "ok")
        self.assertTrue(strict["releaseEligible"])

    def test_historical_commit_mismatch_is_detected(self):
        fixture = self.make_fixture(dirty=True)
        stale_commit = fixture.commit
        new_commit = fixture.commit_changes(
            "post-build commit", filename="post-build.txt")
        self.assertNotEqual(stale_commit, new_commit)
        strict = self.collect(fixture, mode="strict")
        self.assertEqual(strict["status"], "mismatch")
        self.assertFalse(strict["releaseEligible"])
        reasons = strict["mismatches"] + strict["deviations"]
        self.assertTrue(any(
            reason.startswith("embedded_commit_mismatch:")
            and stale_commit in reason and new_commit in reason
            for reason in reasons), reasons)
        self.assertTrue(any(reason.startswith("embedded_dirty_but_repository_clean:")
                            for reason in reasons), reasons)
        self.assertFalse(strict["checks"]["embeddedCommitMatchesRepository"])
        dev = self.collect(fixture, mode="dev")
        self.assertEqual(dev["status"], "mismatch")
        self.assertEqual(dev["label"], "provenance-mismatch")
        self.assertFalse(dev["releaseEligible"])
        self.assertTrue(dev["developmentBuild"])
        self.assertTrue(any(reason.startswith("embedded_commit_mismatch:")
                            for reason in dev["mismatches"]))
        provenance.enforce_provenance(dev)
        banner = provenance.format_provenance_banner(dev)
        self.assertIn("status=MISMATCH", banner)
        self.assertIn("MISMATCH embedded_commit_mismatch", banner)

    def test_historical_clean_new_commit_still_mismatched(self):
        fixture = self.make_fixture(dirty=False)
        fixture.commit_changes("advance", filename="advance.txt")
        strict = self.collect(fixture, mode="strict")
        self.assertEqual(strict["status"], "mismatch")
        self.assertTrue(any(reason.startswith("embedded_commit_mismatch:")
                            for reason in strict["mismatches"]),
                        strict["mismatches"])
        dev = self.collect(fixture, mode="dev")
        self.assertEqual(dev["status"], "mismatch")
        self.assertFalse(dev["releaseEligible"])

    def test_expected_commit_resolution_and_mismatch(self):
        fixture = self.make_fixture()
        first = fixture.commit
        second = fixture.commit_changes("second", filename="second.txt")
        fixture.write_version_json(commit=second, dirty=False)
        fixture.write_build_info(commit=second, dirty=False)
        exact = self.collect(fixture, mode="strict", expected_commit=second)
        self.assertEqual(exact["status"], "ok", exact["reasons"])
        short = self.collect(fixture, mode="strict", expected_commit=second[:8])
        self.assertEqual(short["status"], "ok", short["reasons"])
        other = self.collect(fixture, mode="strict", expected_commit=first)
        self.assertEqual(other["status"], "mismatch")
        self.assertTrue(any(reason.startswith("repository_commit_mismatch:")
                            for reason in other["mismatches"]), other["mismatches"])
        unresolved = self.collect(fixture, mode="strict",
                                  expected_commit="0" * 40)
        self.assertEqual(unresolved["status"], "mismatch")
        self.assertTrue(any(reason.startswith("expected_commit_unresolved:")
                            for reason in unresolved["mismatches"]),
                        unresolved["mismatches"])

    def test_missing_build_info_and_unreadable_build_info(self):
        fixture = self.make_fixture(build_info=False)
        missing = self.collect(fixture, mode="strict")
        self.assertEqual(missing["status"], "mismatch")
        self.assertTrue(any(reason.startswith("build_info_missing:")
                            for reason in missing["mismatches"]), missing["mismatches"])
        self.assertFalse(missing["embedded"]["buildInfoExists"])
        with self.assertRaises(provenance.ProvenanceError):
            provenance.enforce_provenance(missing)
        dev_missing = self.collect(fixture, mode="dev")
        self.assertEqual(dev_missing["status"], "mismatch")
        self.assertFalse(dev_missing["releaseEligible"])
        provenance.enforce_provenance(dev_missing)

        broken = self.make_fixture()
        (broken.cli_dir / "MADBuildInfo.plist").write_bytes(b"not a plist")
        unreadable = self.collect(broken, mode="strict")
        self.assertEqual(unreadable["status"], "mismatch")
        self.assertTrue(any(reason.startswith("build_info_unreadable:")
                            for reason in unreadable["mismatches"]),
                        unreadable["mismatches"])

    def test_missing_or_invalid_version_json(self):
        fixture = self.make_fixture()
        fixture.write_version_json(commit=fixture.commit, dirty=False, exit_code=3)
        failed = self.collect(fixture, mode="strict")
        self.assertEqual(failed["status"], "mismatch")
        self.assertTrue(any(reason.startswith("version_json_failed:")
                            for reason in failed["mismatches"]), failed["mismatches"])

        fixture.write_version_json(commit=fixture.commit, dirty=False, raw_stdout="{not json")
        invalid = self.collect(fixture, mode="strict")
        self.assertEqual(invalid["status"], "mismatch")
        self.assertTrue(any("invalid JSON" in reason for reason in invalid["mismatches"]),
                        invalid["mismatches"])

        fixture.write_version_json(commit=fixture.commit, dirty=False,
                                   payload={"sourceDirty": False})
        incomplete = self.collect(fixture, mode="strict")
        self.assertEqual(incomplete["status"], "mismatch")
        self.assertTrue(any(reason.startswith("version_json_missing_fields:")
                            for reason in incomplete["mismatches"]),
                        incomplete["mismatches"])

    def test_embedded_plist_version_disagreement(self):
        fixture = self.make_fixture()
        fixture.write_version_json(commit="f" * 40, dirty=False,
                                   overrides={"sourceCommitShort": "f" * 8})
        result = self.collect(fixture, mode="strict")
        self.assertEqual(result["status"], "mismatch")
        self.assertTrue(any(reason.startswith("embedded_commit_disagreement:")
                            for reason in result["mismatches"]), result["mismatches"])
        self.assertTrue(any(reason.startswith("embedded_commit_mismatch:")
                            for reason in result["mismatches"]), result["mismatches"])
        self.assertFalse(result["checks"]["embeddedAgreementComplete"])

        dirty_fixture = self.make_fixture()
        dirty_fixture.write_version_json(commit=dirty_fixture.commit, dirty=True)
        dirty_result = self.collect(dirty_fixture, mode="strict")
        self.assertEqual(dirty_result["status"], "mismatch")
        self.assertTrue(any(reason.startswith("embedded_dirty_disagreement:")
                            for reason in dirty_result["mismatches"]),
                        dirty_result["mismatches"])

        engine_fixture = self.make_fixture()
        engine_fixture.write_version_json(
            commit=engine_fixture.commit, dirty=False,
            overrides={"engineRevision": "r999"})
        engine_result = self.collect(engine_fixture, mode="strict")
        self.assertEqual(engine_result["status"], "mismatch")
        self.assertTrue(any(reason.startswith("embedded_engine_revision_disagreement:")
                            for reason in engine_result["mismatches"]),
                        engine_result["mismatches"])

    def test_missing_framework_digest_evidence_strict_actionable_dev_labels(self):
        fixture = self.make_fixture(framework_digests=None)
        strict = self.collect(fixture, mode="strict")
        self.assertEqual(strict["status"], "mismatch")
        self.assertFalse(strict["releaseEligible"])
        self.assertFalse(strict["checks"]["frameworkDigestEvidencePresent"])
        self.assertTrue(any(
            reason.startswith("framework_digest_evidence_missing:")
            and "--frameworks-dir" in reason
            for reason in strict["deviations"]), strict["deviations"])
        with self.assertRaises(provenance.ProvenanceError) as caught:
            provenance.enforce_provenance(strict)
        self.assertIn("MADFrameworkDigests", str(caught.exception))
        self.assertIn("--frameworks-dir", str(caught.exception))
        dev = self.collect(fixture, mode="dev")
        self.assertEqual(dev["status"], "dev")
        self.assertEqual(dev["label"], "development-build")
        self.assertFalse(dev["releaseEligible"])
        self.assertTrue(any(
            reason.startswith("framework_digest_evidence_missing:")
            for reason in dev["deviations"]))
        provenance.enforce_provenance(dev)

        partial = self.make_fixture()
        partial_digests = dict(partial.expected_digests)
        partial_digests.pop("MAD")
        partial.write_build_info(commit=partial.commit, dirty=False,
                                 framework_digests=partial_digests)
        partial_strict = self.collect(partial, mode="strict")
        self.assertEqual(partial_strict["status"], "mismatch")
        self.assertTrue(any(
            reason.startswith("framework_digest_evidence_incomplete:")
            and "MAD" in reason
            for reason in partial_strict["deviations"]),
            partial_strict["deviations"])
        partial_dev = self.collect(partial, mode="dev")
        self.assertEqual(partial_dev["status"], "dev")

    def test_wrong_or_stale_framework_digest_refused_and_mismatched_in_dev(self):
        fixture = self.make_fixture()
        fixture.framework_binary("MAD").write_bytes(b"rebuilt-stale-framework")
        strict = self.collect(fixture, mode="strict")
        self.assertEqual(strict["status"], "mismatch")
        self.assertFalse(strict["releaseEligible"])
        self.assertTrue(any(
            reason.startswith("framework_digest_mismatch: MAD ")
            for reason in strict["mismatches"]), strict["mismatches"])
        self.assertEqual(strict["frameworks"]["digestMismatches"], ["MAD"])
        mad_entry = next(entry for entry in strict["frameworks"]["frameworks"]
                         if entry["name"] == "MAD")
        self.assertFalse(mad_entry["digestMatches"])
        self.assertEqual(mad_entry["recordedDigest"], fixture.expected_digests["MAD"])
        self.assertNotEqual(mad_entry["sha256"], fixture.expected_digests["MAD"])
        with self.assertRaises(provenance.ProvenanceError):
            provenance.enforce_provenance(strict)
        dev = self.collect(fixture, mode="dev")
        self.assertEqual(dev["status"], "mismatch")
        self.assertEqual(dev["label"], "provenance-mismatch")
        self.assertFalse(dev["releaseEligible"])
        self.assertTrue(any(reason.startswith("framework_digest_mismatch:")
                            for reason in dev["mismatches"]))
        provenance.enforce_provenance(dev)
        banner = provenance.format_provenance_banner(dev)
        self.assertIn("MISMATCH framework_digest_mismatch", banner)

    def test_framework_missing_unexpected_and_binary_missing(self):
        fixture = self.make_fixture()
        shutil.rmtree(fixture.frameworks_dir / "MAD.framework")
        missing = self.collect(fixture, mode="strict")
        self.assertEqual(missing["status"], "mismatch")
        self.assertEqual(missing["frameworks"]["missing"], ["MAD"])
        self.assertTrue(any(reason.startswith("frameworks_missing:")
                            for reason in missing["mismatches"]), missing["mismatches"])

        extra = self.make_fixture()
        extra_dir = extra.frameworks_dir / "MADSurprise.framework"
        (extra_dir / "Versions" / "A").mkdir(parents=True)
        (extra_dir / "Versions" / "A" / "MADSurprise").write_bytes(b"extra")
        (extra_dir / "Versions" / "Current").symlink_to("A")
        unexpected = self.collect(extra, mode="strict")
        self.assertEqual(unexpected["status"], "mismatch")
        self.assertEqual(unexpected["frameworks"]["unexpected"], ["MADSurprise"])
        self.assertTrue(any(reason.startswith("unexpected_frameworks:")
                            for reason in unexpected["mismatches"]),
                        unexpected["mismatches"])

        broken = self.make_fixture()
        broken.framework_binary("MADSqlite3").unlink()
        no_binary = self.collect(broken, mode="strict")
        self.assertEqual(no_binary["status"], "mismatch")
        self.assertTrue(any(reason.startswith("framework_binary_missing: MADSqlite3")
                            for reason in no_binary["mismatches"]),
                        no_binary["mismatches"])

    def test_build_configuration_recorded(self):
        fixture = self.make_fixture()
        explicit = self.collect(fixture, mode="strict",
                                configuration_hint="custom -O0 debug")
        self.assertEqual(explicit["buildConfiguration"]["configurationHint"],
                         "custom -O0 debug")
        self.assertEqual(explicit["buildConfiguration"]["configurationHintSource"], "argument")
        env_result = provenance.collect_provenance(
            fixture.repo, fixture.cli, mode="strict",
            env={"MAD_PAYROLL_BUILD_CONFIG": "env-config"})
        self.assertEqual(env_result["buildConfiguration"]["configurationHint"], "env-config")
        self.assertEqual(env_result["buildConfiguration"]["configurationHintSource"], "environment")
        missing = self.collect(fixture, mode="strict", configuration_hint="")
        self.assertEqual(missing["status"], "mismatch")
        self.assertTrue(any(reason.startswith("build_configuration_missing:")
                            for reason in missing["mismatches"]), missing["mismatches"])

    def test_executable_missing_and_hash_recorded(self):
        fixture = self.make_fixture()
        fixture.cli.unlink()
        missing = self.collect(fixture, mode="strict")
        self.assertEqual(missing["status"], "mismatch")
        self.assertTrue(any(reason.startswith("executable_missing:")
                            for reason in missing["mismatches"]), missing["mismatches"])
        self.assertIsNone(missing["executable"]["sha256"])

    def test_post_run_change_detection_and_stability(self):
        fixture = self.make_fixture()
        pre = self.collect(fixture, mode="strict")
        self.assertEqual(pre["status"], "ok")
        post_same = self.collect(fixture, mode="strict")
        merged_same = provenance.apply_post_run(dict(pre), post_same)
        self.assertEqual(merged_same["status"], "ok")
        self.assertTrue(merged_same["postRun"]["comparison"]["artifactStable"])
        self.assertEqual(merged_same["mismatches"], [])
        provenance.enforce_provenance(merged_same, stage="post-run")

        stale = self.make_fixture()
        stale_pre = self.collect(stale, mode="strict")
        stale.framework_binary("MADFoundation").write_bytes(b"changed-mid-run")
        stale_post = self.collect(stale, mode="strict")
        merged = provenance.apply_post_run(dict(stale_pre), stale_post)
        self.assertEqual(merged["status"], "mismatch")
        self.assertFalse(merged["releaseEligible"])
        self.assertTrue(any(reason.startswith("framework_changed_during_run:")
                            for reason in merged["mismatches"]),
                        merged["mismatches"])
        self.assertFalse(merged["postRun"]["comparison"]["artifactStable"])
        with self.assertRaises(provenance.ProvenanceError) as caught:
            provenance.enforce_provenance(merged, stage="post-run")
        self.assertIn("post-run", str(caught.exception))

        moved = self.make_fixture()
        moved_pre = self.collect(moved, mode="strict")
        moved.commit_changes("commit moved during run", filename="moved.txt")
        moved_post = self.collect(moved, mode="strict")
        moved_merged = provenance.apply_post_run(dict(moved_pre), moved_post)
        self.assertEqual(moved_merged["status"], "mismatch")
        self.assertTrue(any(reason.startswith("repository_commit_changed_during_run:")
                            for reason in moved_merged["mismatches"]),
                        moved_merged["mismatches"])
        self.assertTrue(any(reason.startswith("embedded_commit_mismatch:")
                            for reason in moved_merged["mismatches"]),
                        moved_merged["mismatches"])

    def test_resolved_executable_path_for_symlink(self):
        fixture = self.make_fixture()
        link = fixture.root / "mad-link"
        link.symlink_to(fixture.cli)
        result = provenance.collect_provenance(
            fixture.repo, link, mode="strict", env={})
        self.assertEqual(result["status"], "ok", result["reasons"])
        self.assertEqual(result["executable"]["path"], str(link.absolute()))
        self.assertEqual(result["executable"]["resolvedPath"], str(fixture.cli.resolve()))
        self.assertEqual(result["executable"]["sha256"],
                         hashlib.sha256(fixture.cli.read_bytes()).hexdigest())

    def test_main_strict_refusal_writes_no_report(self):
        import payroll_bench as bench
        fixture = self.make_fixture()
        output = self.root / "refusal-report.json"
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = bench.main([
                "run", "--scale", "1k", "--cli", str(fixture.cli),
                "--state", str(self.root / "state"),
                "--docker", "/nonexistent-docker",
                "--out", str(output),
            ])
        self.assertEqual(code, 1)
        self.assertFalse(output.exists())
        self.assertIn("provenance verification failed in strict mode",
                      stderr.getvalue())
        self.assertIn("status=MISMATCH", stdout.getvalue())
        self.assertIn("embedded_commit_mismatch", stdout.getvalue())

    def _fake_scale(self, name, cfg, *_args, **_kwargs):
        return {
            "scale": name,
            "employees": cfg["employees"],
            "postings": cfg["postings"],
            "fixture": {"scale": name},
            "coldRefresh": {"success": True, "exitCode": 0, "timedOut": False, "rowCount": 1000},
            "cache": {"bytes": 0, "files": 0, "leftoverScratch": []},
            "warmRefresh": {"success": True, "exitCode": 0, "timedOut": False, "rowCount": 1000},
            "stages": {"totalSeconds": 0.0, "leafPhases": []},
            "firstPageRead": {"offset": 0, "limit": 100, "pageRows": 100},
            "lastPageRead": {"offset": 900, "limit": 100, "pageRows": 100},
            "csvExport": {"sha256": "0" * 64},
            "pdfExport": {"skipped": True},
            "elapsedSeconds": 0.1,
            "cleanup": {
                "runDirectoryRemoved": True,
                "documentCacheRemoved": True,
                "ordinaryDocumentCacheRemoved": True,
            },
            "expected": {
                "composedRowCount": 1000, "composedGrossCents": 1,
                "postingsRowCount": 1000, "postingsGrossCents": 1,
            },
            "ordinaryReport": {
                "coldRefresh": {"success": True, "exitCode": 0, "timedOut": False, "rowCount": 1000},
                "warmRefresh": {"success": True, "exitCode": 0, "timedOut": False, "rowCount": 1000},
                "csvExport": {"exitCode": 0, "timedOut": False, "sha256": "0" * 64},
                "correctness": {"ok": True},
            },
            "resultInspection": {},
            "correctness": {
                "composed": {"ok": True},
                "ordinary": {"ok": True},
                "resultInspection": {},
            },
            "madql": {"skipped": True, "reason": "unit test"},
            "equivalence": {
                "ordinaryVsComposedRowCount": True,
                "ordinaryVsComposedGrossCents": True,
            },
        }

    def test_run_bench_strict_refuses_before_measuring_and_dev_labels_report(self):
        import payroll_bench as bench
        fixture = self.make_fixture()
        (fixture.repo / "uncommitted.txt").write_text("local\n", encoding="utf-8")
        calls = []

        def scale_spy(*args, **kwargs):
            calls.append(args[1] if len(args) > 1 else kwargs.get("name"))
            return self._fake_scale(*args, **kwargs)

        with mock.patch.object(bench.live, "repo_root", return_value=fixture.repo), \
                mock.patch.object(bench, "_benchmark_scale", side_effect=scale_spy):
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                with self.assertRaises(bench.BenchError) as caught:
                    bench.run_bench(
                        self.root / "state", "1k", str(fixture.cli),
                        "/nonexistent-docker", 100000,
                        provenance_mode="strict")
            self.assertIn("repository_dirty", str(caught.exception))
            self.assertEqual(calls, [])
            self.assertIn("status=MISMATCH", stdout.getvalue())

            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                report = bench.run_bench(
                    self.root / "state", "1k", str(fixture.cli),
                    "/nonexistent-docker", 100000, provenance_mode="dev")
            bench.validate_bench_report_schema(report)
            prov = report["provenance"]
            self.assertEqual(prov["mode"], "dev")
            self.assertEqual(prov["status"], "dev")
            self.assertEqual(prov["label"], "development-build")
            self.assertFalse(report["releaseEligible"])
            self.assertTrue(report["developmentBuild"])
            self.assertEqual(len(report["frameworkIdentities"]), 12)
            self.assertEqual(len(calls), 1)
            self.assertIn("status=DEV", stdout.getvalue())
            self.assertIn("post-run", stdout.getvalue())
            self.assertIn("releaseEligible=NO", stdout.getvalue())
            self.assertTrue(report["provenance"]["postRun"]["comparison"]["artifactStable"])

        mismatch = self.make_fixture()
        mismatch.commit_changes("advance", filename="advance.txt")
        with mock.patch.object(bench.live, "repo_root", return_value=mismatch.repo), \
                mock.patch.object(bench, "_benchmark_scale",
                                  side_effect=lambda *a, **k: self._fake_scale(*a, **k)):
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                report = bench.run_bench(
                    self.root / "state", "1k", str(mismatch.cli),
                    "/nonexistent-docker", 100000, provenance_mode="dev")
            bench.validate_bench_report_schema(report)
            self.assertEqual(report["provenance"]["status"], "mismatch")
            self.assertEqual(report["provenance"]["label"], "provenance-mismatch")
            self.assertFalse(report["releaseEligible"])
            self.assertTrue(any("embedded_commit_mismatch" in reason
                                for reason in report["provenance"]["mismatches"]))
            self.assertIn("status=MISMATCH", stdout.getvalue())

        ok_fixture = self.make_fixture()
        with mock.patch.object(bench.live, "repo_root", return_value=ok_fixture.repo), \
                mock.patch.object(bench, "_benchmark_scale",
                                  side_effect=lambda *a, **k: self._fake_scale(*a, **k)):
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                report = bench.run_bench(
                    self.root / "state", "1k", str(ok_fixture.cli),
                    "/nonexistent-docker", 100000, provenance_mode="strict")
            bench.validate_bench_report_schema(report)
            self.assertEqual(report["provenance"]["status"], "ok")
            self.assertEqual(report["provenance"]["label"], "verified-clean")
            self.assertTrue(report["releaseEligible"])
            self.assertFalse(report["developmentBuild"])
            self.assertIn("status=OK", stdout.getvalue())
            self.assertIn("releaseEligible=yes", stdout.getvalue())


    def test_required_embedded_fields_must_be_usable_nonempty_values(self):
        fixture = self.make_fixture()
        fixture.write_build_info(commit=fixture.commit, dirty=False,
                                 overrides={"MADEngineVersion": ""})
        result = self.collect(fixture, mode="strict")
        self.assertEqual(result["status"], "mismatch")
        self.assertFalse(result["releaseEligible"])
        self.assertIn("build_info_field_invalid", " ".join(result["mismatches"]))
        self.assertIs(result["embedded"]["agreement"]["engineVersionMatches"], False)
        self.assertFalse(result["checks"]["embeddedAgreementComplete"])

        fixture = self.make_fixture()
        fixture.write_build_info(commit=fixture.commit, dirty=False,
                                 overrides={"MADEngineVersion": 0})
        result = self.collect(fixture, mode="strict")
        self.assertEqual(result["status"], "mismatch")
        self.assertIn("build_info_field_invalid", " ".join(result["mismatches"]))

        fixture = self.make_fixture()
        fixture.write_version_json(commit=fixture.commit, dirty=False,
                                   overrides={"engineVersion": ""})
        result = self.collect(fixture, mode="strict")
        self.assertEqual(result["status"], "mismatch")
        self.assertIn("version_json_missing_fields", " ".join(result["mismatches"]))
        self.assertIs(result["embedded"]["agreement"]["engineVersionMatches"], False)

    def test_scale_ok_requires_pdf_warm_refreshes_and_ordinary_refreshes(self):
        import payroll_bench as bench
        entry = self._fake_scale("1k", bench.BENCH_SCALES["1k"])
        self.assertTrue(bench._scale_result_ok(entry))
        bad_pdf = json.loads(json.dumps(entry))
        bad_pdf["pdfExport"] = {"exitCode": 1, "timedOut": False, "bytes": 0}
        self.assertFalse(bench._scale_result_ok(bad_pdf))
        timed_out_pdf = json.loads(json.dumps(entry))
        timed_out_pdf["pdfExport"] = {"exitCode": 0, "timedOut": True, "bytes": 100}
        self.assertFalse(bench._scale_result_ok(timed_out_pdf))
        bad_warm = json.loads(json.dumps(entry))
        bad_warm["warmRefresh"]["success"] = False
        self.assertFalse(bench._scale_result_ok(bad_warm))
        bad_ordinary = json.loads(json.dumps(entry))
        bad_ordinary["ordinaryReport"]["warmRefresh"]["timedOut"] = True
        self.assertFalse(bench._scale_result_ok(bad_ordinary))
        bad_ordinary_cold = json.loads(json.dumps(entry))
        bad_ordinary_cold["ordinaryReport"]["coldRefresh"]["success"] = False
        self.assertFalse(bench._scale_result_ok(bad_ordinary_cold))


if __name__ == "__main__":
    unittest.main(verbosity=2)
