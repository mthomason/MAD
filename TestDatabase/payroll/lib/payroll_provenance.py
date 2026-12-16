# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Benchmark build provenance collection and enforcement.

A benchmark report may only be treated as clean release evidence when its
executable, embedded build identity, repository revision and dynamically
loaded MAD framework products all agree.  This module collects that evidence,
detects mismatches, and provides the strict/dev policy used by
`payroll_bench.py`.

`strict` mode accepts only a clean repository at the expected commit with an
executable built from that same clean commit whose `mad version --json`
identity agrees with its adjacent `MADBuildInfo.plist`, and whose 12 MAD
frameworks in `Frameworks/` match the digests recorded at build time.
Missing framework digest evidence is a strict failure with an actionable
rebuild instruction.

`dev` mode exists for intentionally benchmarking uncommitted work.  It still
records and prominently reports every mismatch, never marks a report as
release eligible, and labels clean or dirty development runs as
`development-build`.
"""

from __future__ import annotations

import hashlib
import json
import os
import plistlib
import platform
import re
import subprocess
import time
from datetime import datetime, timezone
from pathlib import Path

# Mirrors FRAMEWORKS in Mac/build.sh (the 12 frameworks linked by the CLI).
EXPECTED_FRAMEWORKS = (
	"MADFoundation",
	"MADDataStructures",
	"MADCocoaExtensions",
	"MADFileManager",
	"MADAPI",
	"MADSqlite3",
	"MADTds",
	"MADTdsClient",
	"MADMySQL",
	"MADPostgres",
	"MADBarcodes",
	"MAD",
)

DEFAULT_CONFIGURATION_HINT = "Mac/build.sh --cli (-O2 release)"
PROVENANCE_MODES = ("strict", "dev")
DIGEST_RE = re.compile(r"^[0-9a-f]{64}$")


class ProvenanceError(RuntimeError):
	pass


def _utc_iso(epoch: float | None = None) -> str:
	value = time.time() if epoch is None else epoch
	return datetime.fromtimestamp(value, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _sha256(path: Path) -> str:
	digest = hashlib.sha256()
	with open(path, "rb") as handle:
		while True:
			chunk = handle.read(1024 * 1024)
			if not chunk:
				break
			digest.update(chunk)
	return digest.hexdigest()


def _file_type(path: Path) -> str | None:
	try:
		proc = subprocess.run(["file", str(path)], capture_output=True, text=True, timeout=10)
		return (proc.stdout or "").strip() or None
	except Exception:  # noqa: BLE001
		return None


def _git(repo: Path, args: list[str]) -> tuple[int, str, str]:
	try:
		proc = subprocess.run(
			["git", "-C", str(repo)] + args,
			capture_output=True, text=True, timeout=30)
		return proc.returncode, proc.stdout or "", proc.stderr or ""
	except Exception as error:  # noqa: BLE001
		return 127, "", str(error)


def repository_state(repo: Path) -> dict:
	repo = Path(repo)
	rc_commit, commit_out, commit_err = _git(repo, ["rev-parse", "HEAD"])
	rc_branch, branch_out, _ = _git(repo, ["rev-parse", "--abbrev-ref", "HEAD"])
	rc_describe, describe_out, _ = _git(repo, ["describe", "--always", "--dirty"])
	rc_status, status_out, status_err = _git(repo, ["status", "--porcelain"])
	entries = [line for line in status_out.splitlines() if line.strip()] if rc_status == 0 else []
	return {
		"repoRoot": str(repo),
		"commit": commit_out.strip() if rc_commit == 0 else "",
		"commitError": None if rc_commit == 0 else commit_err.strip(),
		"branch": branch_out.strip() if rc_branch == 0 else "",
		"describe": describe_out.strip() if rc_describe == 0 else "",
		"dirty": bool(entries) if rc_status == 0 else None,
		"dirtyEntryCount": len(entries),
		"statusEntries": entries[:100],
		"statusError": None if rc_status == 0 else status_err.strip(),
	}


def resolve_commit(repo: Path, ref: str) -> str:
	if not ref:
		return ""
	rc, out, _err = _git(Path(repo), ["rev-parse", "--verify", f"{ref}^{{commit}}"])
	return out.strip() if rc == 0 else ""


def _read_build_info(cli_abs: Path) -> dict:
	candidates = [cli_abs.parent / "MADBuildInfo.plist"]
	try:
		resolved_parent = cli_abs.resolve().parent
	except OSError:
		resolved_parent = cli_abs.parent
	if resolved_parent != cli_abs.parent:
		candidates.append(resolved_parent / "MADBuildInfo.plist")
	chosen = candidates[0]
	for candidate in candidates:
		if candidate.exists():
			chosen = candidate
			break
	record = {
		"path": str(chosen),
		"exists": chosen.exists(),
		"readable": False,
		"error": None,
		"values": None,
	}
	if not chosen.exists():
		return record
	try:
		with open(chosen, "rb") as handle:
			data = plistlib.load(handle)
		if not isinstance(data, dict):
			raise ValueError("MADBuildInfo.plist root is not a dictionary")
		record["readable"] = True
		record["values"] = data
	except Exception as error:  # noqa: BLE001
		record["error"] = f"{type(error).__name__}: {error}"
	return record


def _read_version_json(cli_abs: Path, env: dict | None) -> dict:
	record = {
		"command": [str(cli_abs), "version", "--json"],
		"exitCode": None,
		"json": None,
		"error": None,
	}
	if not cli_abs.exists():
		record["error"] = "executable does not exist"
		return record
	try:
		proc = subprocess.run(
			[str(cli_abs), "version", "--json"],
			capture_output=True, text=True, timeout=60,
			env=dict(env) if env is not None else None)
		record["exitCode"] = proc.returncode
		if proc.returncode != 0:
			record["error"] = f"exit {proc.returncode}: {(proc.stderr or proc.stdout or '').strip()[:400]}"
			return record
		try:
			parsed = json.loads(proc.stdout or "")
		except Exception as error:  # noqa: BLE001
			record["error"] = f"invalid JSON: {error}"
			return record
		if not isinstance(parsed, dict):
			record["error"] = "version output is not a JSON object"
			return record
		record["json"] = parsed
	except Exception as error:  # noqa: BLE001
		record["error"] = f"{type(error).__name__}: {error}"
	return record


def _framework_binary_path(framework_dir: Path, name: str) -> tuple[Path | None, Path]:
	logical = framework_dir / "Versions" / "Current" / name
	candidates = [logical, framework_dir / name]
	versions = framework_dir / "Versions"
	if versions.is_dir():
		try:
			for child in sorted(versions.iterdir(), key=lambda item: item.name):
				if child.name == "Current":
					continue
				candidates.append(child / name)
		except OSError:
			pass
	for candidate in candidates:
		try:
			if candidate.exists() and candidate.is_file():
				return candidate, candidate
		except OSError:
			continue
	return None, logical


def _framework_identity(framework_dir: Path, name: str) -> dict:
	binary, logical = _framework_binary_path(framework_dir, name)
	record = {
		"name": name,
		"frameworkPath": str(framework_dir),
		"frameworkResolvedPath": None,
		"binaryPath": str(binary) if binary is not None else str(logical),
		"binaryResolvedPath": None,
		"exists": binary is not None,
		"sha256": None,
		"bytes": None,
		"mtimeEpoch": None,
		"mtimeIso": None,
		"error": None,
	}
	try:
		record["frameworkResolvedPath"] = str(framework_dir.resolve())
	except OSError:
		pass
	if binary is None:
		record["error"] = "framework binary not found"
		return record
	try:
		resolved = binary.resolve()
		stat = resolved.stat()
		record["binaryResolvedPath"] = str(resolved)
		record["sha256"] = _sha256(resolved)
		record["bytes"] = stat.st_size
		record["mtimeEpoch"] = stat.st_mtime
		record["mtimeIso"] = _utc_iso(stat.st_mtime)
	except Exception as error:  # noqa: BLE001
		record["error"] = f"{type(error).__name__}: {error}"
	return record


def framework_state(cli_abs: Path, build_info: dict | None) -> dict:
	frameworks_dir = cli_abs.parent / "Frameworks"
	if not frameworks_dir.is_dir():
		try:
			resolved_parent = cli_abs.resolve().parent
		except OSError:
			resolved_parent = cli_abs.parent
		fallback = resolved_parent / "Frameworks"
		if fallback.is_dir():
			frameworks_dir = fallback
	state = {
		"directory": str(frameworks_dir),
		"resolvedDirectory": None,
		"expected": list(EXPECTED_FRAMEWORKS),
		"expectedCount": len(EXPECTED_FRAMEWORKS),
		"exists": frameworks_dir.is_dir(),
		"presentNames": [],
		"missing": [],
		"unexpected": [],
		"otherEntries": [],
		"frameworks": [],
		"buildRecordedDigests": None,
		"digestEvidencePresent": False,
		"digestEvidenceComplete": False,
		"digestMismatches": [],
		"missingDigestEntries": [],
		"malformedDigestEntries": [],
		"unexpectedDigestEntries": [],
		"binaryErrors": [],
		"mismatches": [],
		"deviations": [],
	}
	if not frameworks_dir.is_dir():
		state["mismatches"].append(
			f"frameworks_directory_missing: {frameworks_dir} does not exist; "
			"build the CLI with Mac/build.sh --cli")
		return state
	try:
		state["resolvedDirectory"] = str(frameworks_dir.resolve())
	except OSError:
		pass
	by_name: dict[str, Path] = {}
	for entry in sorted(frameworks_dir.iterdir(), key=lambda item: item.name):
		if entry.name.endswith(".framework") and (entry.is_dir() or entry.is_symlink()):
			by_name[entry.name[:-len(".framework")]] = entry
		else:
			state["otherEntries"].append(entry.name)
	state["presentNames"] = sorted(by_name)
	state["missing"] = [name for name in EXPECTED_FRAMEWORKS if name not in by_name]
	state["unexpected"] = sorted(name for name in by_name if name not in EXPECTED_FRAMEWORKS)
	if state["missing"]:
		state["mismatches"].append(
			"frameworks_missing: expected 12 MAD frameworks; missing "
			+ ", ".join(state["missing"]))
	if state["unexpected"]:
		state["mismatches"].append(
			"unexpected_frameworks: Frameworks/ contains unknown framework(s) "
			+ ", ".join(state["unexpected"]))

	raw_digests = None
	if isinstance(build_info, dict) and build_info.get("readable"):
		raw_digests = (build_info.get("values") or {}).get("MADFrameworkDigests")
	recorded: dict[str, str] = {}
	if raw_digests is None:
		state["deviations"].append(
			"framework_digest_evidence_missing: MADBuildInfo.plist has no "
			"MADFrameworkDigests dictionary; rebuild the CLI with "
			"scripts/dev/build-info.sh --frameworks-dir <cli>/Frameworks "
			"(Mac/build.sh --cli must pass --frameworks-dir)")
	elif not isinstance(raw_digests, dict) or not raw_digests:
		state["deviations"].append(
			"framework_digest_evidence_invalid: MADFrameworkDigests is not a "
			"non-empty dictionary; rebuild the CLI with build-info.sh "
			"--frameworks-dir <cli>/Frameworks")
		state["buildRecordedDigests"] = raw_digests if isinstance(raw_digests, dict) else {}
	else:
		state["digestEvidencePresent"] = True
		for key, value in raw_digests.items():
			if key not in EXPECTED_FRAMEWORKS:
				state["unexpectedDigestEntries"].append(str(key))
				continue
			if not isinstance(value, str) or not DIGEST_RE.match(value.lower()):
				state["malformedDigestEntries"].append(str(key))
				state["mismatches"].append(
					f"framework_digest_invalid: MADFrameworkDigests[{key!r}] is not a SHA-256 hex digest")
				continue
			recorded[key] = value.lower()
		state["buildRecordedDigests"] = dict(sorted(recorded.items()))
		if state["unexpectedDigestEntries"]:
			state["mismatches"].append(
				"unexpected_framework_digests: MADFrameworkDigests names unknown framework(s) "
				+ ", ".join(sorted(state["unexpectedDigestEntries"])))
		missing_digest = [name for name in EXPECTED_FRAMEWORKS if name not in recorded]
		state["missingDigestEntries"] = missing_digest
		if missing_digest:
			state["deviations"].append(
				"framework_digest_evidence_incomplete: MADFrameworkDigests has no entry for "
				+ ", ".join(missing_digest)
				+ "; rebuild the CLI with build-info.sh --frameworks-dir <cli>/Frameworks")
		state["digestEvidenceComplete"] = not missing_digest and not state["malformedDigestEntries"]

	for name in list(EXPECTED_FRAMEWORKS) + state["unexpected"]:
		framework_dir = by_name.get(name)
		if framework_dir is None:
			continue
		identity = _framework_identity(framework_dir, name)
		recorded_digest = recorded.get(name)
		identity["recordedDigest"] = recorded_digest
		identity["digestMatches"] = None
		if not identity["exists"]:
			state["binaryErrors"].append(f"{name}: {identity['error']}")
			state["mismatches"].append(
				f"framework_binary_missing: {name} has no binary at {identity['binaryPath']}")
		elif identity["sha256"] is None:
			state["binaryErrors"].append(f"{name}: {identity['error']}")
			state["mismatches"].append(
				f"framework_binary_unreadable: {name}: {identity['error']}")
		elif recorded_digest is not None:
			matches = identity["sha256"].lower() == recorded_digest
			identity["digestMatches"] = matches
			if not matches:
				state["digestMismatches"].append(name)
				state["mismatches"].append(
					f"framework_digest_mismatch: {name} recorded "
					f"{recorded_digest[:16]}… actual {identity['sha256'][:16]}… "
					f"at {identity['binaryPath']}")
		state["frameworks"].append(identity)
	state["allDigestsMatch"] = (
		state["digestEvidencePresent"]
		and state["digestEvidenceComplete"]
		and not state["digestMismatches"]
		and not state["mismatches"])
	return state


def _build_configuration(provenance_executable: dict, build_info_values: dict | None,
						 configuration_hint: str | None, env: dict) -> dict:
	if configuration_hint is not None:
		hint = configuration_hint
		source = "argument"
	elif env.get("MAD_PAYROLL_BUILD_CONFIG"):
		hint = env["MAD_PAYROLL_BUILD_CONFIG"]
		source = "environment"
	else:
		hint = DEFAULT_CONFIGURATION_HINT
		source = "default"
	values = build_info_values if isinstance(build_info_values, dict) else {}
	return {
		"configurationHint": hint,
		"configurationHintSource": source,
		"defaultConfigurationHint": DEFAULT_CONFIGURATION_HINT,
		"buildInfoPresent": bool(values),
		"buildDate": values.get("MADBuildDate"),
		"buildNumber": values.get("MADBuildNumber"),
		"engineVersion": values.get("MADEngineVersion"),
		"engineRevision": values.get("MADEngineRevision"),
		"appVersion": values.get("MADAppVersion"),
		"platformTarget": platform.machine(),
		"binaryFileType": provenance_executable.get("fileType"),
	}


def _normalize_commit(value) -> str:
	return value.strip().lower() if isinstance(value, str) else ""


def collect_provenance(repo: Path, cli: str | Path, *, mode: str = "strict",
					   expected_commit: str | None = None,
					   configuration_hint: str | None = None,
					   env: dict | None = None) -> dict:
	if mode not in PROVENANCE_MODES:
		raise ValueError(f"unknown provenance mode {mode!r}")
	run_env = dict(os.environ) if env is None else dict(env)
	repo = Path(repo)
	cli_input = str(cli)
	cli_abs = Path(os.path.abspath(os.path.expanduser(cli_input)))
	try:
		resolved_path = cli_abs.resolve()
	except OSError:
		resolved_path = cli_abs

	mismatches: list[str] = []
	deviations: list[str] = []

	repo_state = repository_state(repo)
	repo_commit = _normalize_commit(repo_state.get("commit"))
	repo_dirty = repo_state.get("dirty")

	expected_input = expected_commit
	expected_resolved = ""
	expected_error = None
	if expected_input:
		expected_resolved = _normalize_commit(resolve_commit(repo, expected_input))
		if not expected_resolved:
			expected_error = f"{expected_input!r} does not resolve to a commit"
			mismatches.append(
				f"expected_commit_unresolved: {expected_error} in {repo}")
	else:
		expected_resolved = repo_commit

	if not repo_commit:
		mismatches.append(
			f"repository_commit_unavailable: git rev-parse HEAD failed in {repo}"
			+ (f": {repo_state.get('commitError')}" if repo_state.get("commitError") else ""))
	if repo_dirty is None:
		mismatches.append(
			"repository_status_unavailable: git status --porcelain failed"
			+ (f": {repo_state.get('statusError')}" if repo_state.get("statusError") else ""))
	elif repo_dirty:
		deviations.append(
			f"repository_dirty: {repo_state.get('dirtyEntryCount')} tracked/untracked "
			"working-tree entr(y/ies) are not committed")
	if expected_resolved and repo_commit and repo_commit != expected_resolved:
		mismatches.append(
			f"repository_commit_mismatch: expected {expected_resolved}, repository HEAD is {repo_commit}")

	executable = {
		"inputPath": cli_input,
		"path": str(cli_abs),
		"resolvedPath": str(resolved_path),
		"exists": cli_abs.exists(),
		"resolvedExists": resolved_path.exists(),
		"isFile": None,
		"executable": False,
		"sha256": None,
		"bytes": None,
		"mtimeEpoch": None,
		"mtimeIso": None,
		"fileType": None,
	}
	try:
		stat = resolved_path.stat()
		executable["isFile"] = resolved_path.is_file()
		executable["executable"] = executable["isFile"] and os.access(resolved_path, os.X_OK)
		if executable["isFile"]:
			executable["sha256"] = _sha256(resolved_path)
			executable["bytes"] = stat.st_size
			executable["mtimeEpoch"] = stat.st_mtime
			executable["mtimeIso"] = _utc_iso(stat.st_mtime)
			executable["fileType"] = _file_type(resolved_path)
	except OSError as error:
		executable["isFile"] = False
		executable["error"] = f"{type(error).__name__}: {error}"
	if not executable["exists"]:
		mismatches.append(f"executable_missing: {cli_abs} does not exist")
	elif not executable["isFile"]:
		mismatches.append(f"executable_not_file: {cli_abs} is not a regular file")
	elif not executable["executable"]:
		mismatches.append(f"executable_not_executable: {cli_abs} is not executable")

	build_info = _read_build_info(cli_abs)
	build_values = build_info.get("values") if build_info.get("readable") else None
	version = _read_version_json(cli_abs, run_env)
	version_json = version.get("json") if isinstance(version.get("json"), dict) else {}
	if not build_info["exists"]:
		mismatches.append(
			f"build_info_missing: {build_info['path']} is absent; "
			"build the CLI with Mac/build.sh --cli")
	elif not build_info["readable"]:
		mismatches.append(
			f"build_info_unreadable: {build_info['path']}: {build_info.get('error')}")
	if version.get("error"):
		mismatches.append(f"version_json_failed: {version['error']}")

	required_build_keys = (
		"MADAppVersion", "MADBuildNumber", "MADEngineVersion", "MADEngineRevision",
		"MADSourceCommit", "MADSourceDirty", "MADBuildDate",
	)
	missing_build_keys: list[str] = []
	invalid_build_keys: list[str] = []
	build_commit = ""
	build_dirty: bool | None = None
	if isinstance(build_values, dict):
		missing_build_keys = [key for key in required_build_keys if key not in build_values]
		if missing_build_keys:
			mismatches.append(
				"build_info_missing_fields: MADBuildInfo.plist lacks "
				+ ", ".join(missing_build_keys))
		for key in required_build_keys:
			if key == "MADSourceDirty" or key not in build_values:
				continue
			value = build_values.get(key)
			if not isinstance(value, str) or not value.strip():
				invalid_build_keys.append(key)
		if invalid_build_keys:
			mismatches.append(
				"build_info_field_invalid: MADBuildInfo.plist fields must be "
				"non-empty strings: " + ", ".join(invalid_build_keys))
		build_commit = _normalize_commit(build_values.get("MADSourceCommit"))
		if not build_commit or build_commit == "unknown":
			mismatches.append(
				"build_info_commit_unknown: MADBuildInfo.plist MADSourceCommit is missing or unknown")
			build_commit = ""
		if not isinstance(build_values.get("MADSourceDirty"), bool):
			if "MADSourceDirty" not in missing_build_keys:
				mismatches.append(
					"build_info_dirty_invalid: MADBuildInfo.plist MADSourceDirty is not a boolean")
		else:
			build_dirty = build_values.get("MADSourceDirty")
		engine_revision = build_values.get("MADEngineRevision")
		build_number = build_values.get("MADBuildNumber")
		if isinstance(engine_revision, str) and str(build_number or "") and \
				engine_revision != f"r{build_number}":
			mismatches.append(
				f"build_info_revision_mismatch: MADEngineRevision {engine_revision!r} "
				f"does not match MADBuildNumber {build_number!r}")

	required_version_keys = ("sourceCommit", "sourceDirty", "engineVersion", "engineRevision")
	missing_version_keys: list[str] = []
	version_commit = ""
	version_dirty: bool | None = None
	if version_json:
		missing_version_keys = []
		for key in required_version_keys:
			if key not in version_json:
				missing_version_keys.append(key)
				continue
			value = version_json.get(key)
			if key == "sourceDirty":
				if not isinstance(value, bool):
					missing_version_keys.append(key)
			elif not isinstance(value, str) or not value.strip():
				missing_version_keys.append(key)
		if missing_version_keys:
			mismatches.append(
				"version_json_missing_fields: mad version --json lacks usable "
				+ ", ".join(missing_version_keys))
		version_commit = _normalize_commit(version_json.get("sourceCommit"))
		if version_commit == "unknown":
			version_commit = ""
			mismatches.append(
				"version_source_commit_missing: mad version --json sourceCommit is unknown")
		if version_json.get("sourceCommitShort"):
			if version_commit and version_json.get("sourceCommitShort") != version_commit[:8]:
				mismatches.append(
					"version_commit_short_mismatch: sourceCommitShort "
					f"{version_json.get('sourceCommitShort')!r} does not match sourceCommit "
					f"{version_commit!r}")
		if isinstance(version_json.get("sourceDirty"), bool):
			version_dirty = version_json.get("sourceDirty")
		elif "sourceDirty" not in missing_version_keys:
			mismatches.append(
				"version_dirty_invalid: mad version --json sourceDirty is not a boolean")
	elif not version.get("error"):
		mismatches.append("version_json_missing: mad version --json returned no JSON object")

	agreement = {
		"bothPresent": isinstance(build_values, dict) and bool(version_json),
		"commitMatches": None,
		"dirtyMatches": None,
		"engineVersionMatches": None,
		"engineRevisionMatches": None,
		"protocolVersionMatches": None,
		"appVersionMatches": None,
	}
	if isinstance(build_values, dict) and version_json:
		agreement["commitMatches"] = bool(
			build_commit and version_commit and build_commit == version_commit)
		if not agreement["commitMatches"]:
			mismatches.append(
				"embedded_commit_disagreement: MADBuildInfo.plist MADSourceCommit "
				f"{build_commit!r} != mad version --json sourceCommit {version_commit!r}")
		agreement["dirtyMatches"] = bool(
			build_dirty is not None and version_dirty is not None
			and bool(build_dirty) == bool(version_dirty))
		if not agreement["dirtyMatches"]:
			mismatches.append(
				"embedded_dirty_disagreement: MADBuildInfo.plist MADSourceDirty "
				f"{build_dirty!r} != mad version --json sourceDirty {version_dirty!r}")
		build_engine_version = build_values.get("MADEngineVersion")
		version_engine_version = version_json.get("engineVersion")
		agreement["engineVersionMatches"] = bool(
			isinstance(build_engine_version, str) and build_engine_version.strip()
			and isinstance(version_engine_version, str) and version_engine_version.strip()
			and build_engine_version == version_engine_version)
		if not agreement["engineVersionMatches"]:
			mismatches.append(
				"embedded_engine_version_disagreement: MADBuildInfo.plist "
				f"{build_engine_version!r} != mad version --json {version_engine_version!r}")
		build_engine_revision = build_values.get("MADEngineRevision")
		version_engine_revision = version_json.get("engineRevision")
		agreement["engineRevisionMatches"] = bool(
			isinstance(build_engine_revision, str) and build_engine_revision.strip()
			and isinstance(version_engine_revision, str) and version_engine_revision.strip()
			and build_engine_revision == version_engine_revision)
		if not agreement["engineRevisionMatches"]:
			mismatches.append(
				"embedded_engine_revision_disagreement: MADBuildInfo.plist "
				f"{build_engine_revision!r} != mad version --json {version_engine_revision!r}")
		build_protocol = build_values.get("MADServeProtocolVersion")
		version_protocol = version_json.get("protocolVersion")
		if build_protocol is not None or version_protocol is not None:
			agreement["protocolVersionMatches"] = bool(
				build_protocol is not None and version_protocol is not None
				and str(build_protocol).strip() and str(version_protocol).strip()
				and str(build_protocol) == str(version_protocol))
			if not agreement["protocolVersionMatches"]:
				mismatches.append(
					"embedded_protocol_version_disagreement: MADBuildInfo.plist "
					f"{build_protocol!r} != mad version --json {version_protocol!r}")
		build_app_version = build_values.get("MADAppVersion")
		version_app_version = version_json.get("appVersion")
		if build_app_version is not None or version_app_version is not None:
			agreement["appVersionMatches"] = bool(
				isinstance(build_app_version, str) and build_app_version.strip()
				and isinstance(version_app_version, str) and version_app_version.strip()
				and build_app_version == version_app_version)
			if not agreement["appVersionMatches"]:
				mismatches.append(
					"embedded_app_version_disagreement: MADBuildInfo.plist "
					f"{build_app_version!r} != mad version --json {version_app_version!r}")

	embedded_commit = build_commit or version_commit
	embedded_commits = sorted({candidate for candidate in (build_commit, version_commit) if candidate})
	embedded_dirty = build_dirty if build_dirty is not None else version_dirty
	if embedded_dirty is None:
		mismatches.append("embedded_dirty_missing: neither MADBuildInfo.plist nor mad version --json reports a boolean sourceDirty value")
	for candidate in embedded_commits:
		if repo_commit and candidate != repo_commit:
			mismatches.append(
				f"embedded_commit_mismatch: binary was built from {candidate}, "
				f"repository HEAD is {repo_commit}")
		elif expected_resolved and candidate != expected_resolved:
			mismatches.append(
				f"embedded_commit_mismatch: binary was built from {candidate}, "
				f"expected commit is {expected_resolved}")
	if embedded_dirty is True:
		deviations.append(
			"embedded_source_dirty: executable was built from a dirty working tree "
			"(MADSourceDirty=true)")
		if repo_dirty is False:
			mismatches.append(
				"embedded_dirty_but_repository_clean: binary reports a dirty local build "
				"but git status --porcelain is clean")

	frameworks = framework_state(cli_abs, build_info)
	mismatches.extend(frameworks.get("mismatches") or [])
	deviations.extend(frameworks.get("deviations") or [])

	build_configuration = _build_configuration(executable, build_values, configuration_hint, run_env)
	if not str(build_configuration.get("configurationHint") or "").strip():
		mismatches.append("build_configuration_missing: configurationHint is empty")

	checks = {
		"expectedCommitResolved": bool(expected_resolved) and not expected_error,
		"repositoryClean": repo_dirty is False,
		"repositoryCommitMatchesExpected": bool(
			repo_commit and expected_resolved and repo_commit == expected_resolved),
		"executableExists": bool(executable["exists"] and executable["isFile"]),
		"executableExecutable": bool(executable["executable"]),
		"executableHashRecorded": bool(executable["sha256"]),
		"buildInfoPresent": bool(build_info["exists"] and build_info["readable"]),
		"versionJsonPresent": bool(version_json),
		"embeddedAgreementComplete": bool(
			agreement["bothPresent"]
			and agreement["commitMatches"] is True
			and agreement["dirtyMatches"] is True
			and agreement["engineVersionMatches"] is True
			and agreement["engineRevisionMatches"] is True
			and agreement["appVersionMatches"] is not False
			and agreement["protocolVersionMatches"] is not False),
		"embeddedCommitMatchesRepository": bool(
			embedded_commits and repo_commit
			and all(candidate == repo_commit for candidate in embedded_commits)),
		"embeddedCommitMatchesExpected": bool(
			embedded_commits and expected_resolved
			and all(candidate == expected_resolved for candidate in embedded_commits)),
		"embeddedClean": embedded_dirty is False,
		"frameworkDirectoryPresent": bool(frameworks.get("exists")),
		"expectedFrameworksPresent": bool(
			frameworks.get("exists")
			and not frameworks.get("missing")
			and not frameworks.get("unexpected")),
		"frameworkDigestEvidencePresent": bool(frameworks.get("digestEvidencePresent")),
		"frameworkDigestEvidenceComplete": bool(frameworks.get("digestEvidenceComplete")),
		"allFrameworkDigestsMatch": bool(frameworks.get("allDigestsMatch")),
		"buildConfigurationRecorded": bool(
			str(build_configuration.get("configurationHint") or "").strip()),
	}

	strict_acceptable = not mismatches and not deviations
	if mode == "strict":
		status = "ok" if strict_acceptable else "mismatch"
	else:
		status = "mismatch" if mismatches else "dev"
	label = {
		"ok": "verified-clean",
		"dev": "development-build",
		"mismatch": "provenance-mismatch",
	}[status]
	return {
		"schemaVersion": 1,
		"mode": mode,
		"status": status,
		"label": label,
		"releaseEligible": status == "ok",
		"developmentBuild": status != "ok",
		"strictAcceptable": strict_acceptable,
		"expectedCommitInput": expected_input,
		"expectedCommit": expected_resolved or expected_input or None,
		"mismatches": mismatches,
		"deviations": deviations,
		"reasons": mismatches + deviations,
		"checks": checks,
		"repository": repo_state,
		"executable": executable,
		"embedded": {
			"buildInfoPath": build_info["path"],
			"buildInfoExists": build_info["exists"],
			"buildInfoReadable": build_info["readable"],
			"buildInfoError": build_info.get("error"),
			"buildInfo": build_values,
			"versionCommand": {
				"command": version.get("command"),
				"exitCode": version.get("exitCode"),
				"error": version.get("error"),
			},
			"versionJson": version_json,
			"agreement": agreement,
			"sourceCommit": embedded_commit or None,
			"sourceCommits": embedded_commits,
			"sourceDirty": embedded_dirty,
		},
		"frameworks": frameworks,
		"buildConfiguration": build_configuration,
		"generatedAt": _utc_iso(),
	}


def strict_refusal_message(provenance: dict, stage: str = "pre-run") -> str:
	reasons = list(provenance.get("mismatches") or []) + list(provenance.get("deviations") or [])
	if not reasons:
		reasons = list(provenance.get("reasons") or [])
	joined = "; ".join(reasons) if reasons else "provenance status is not ok"
	return (
		f"provenance verification failed in strict mode ({stage}): {joined}. "
		"Strict final evidence requires a clean repository at the expected commit, an "
		"executable built from that same clean commit with agreeing mad version --json "
		"and MADBuildInfo.plist identities, and the 12 MAD frameworks in Frameworks/ "
		"matching the digests recorded at build time (MADFrameworkDigests). Rebuild the "
		"CLI with ./Mac/build.sh --cli at a clean committed revision (build-info.sh "
		"must receive --frameworks-dir), or pass --provenance dev for an explicitly "
		"labelled development-build report."
	)


def enforce_provenance(provenance: dict, stage: str = "pre-run") -> None:
	if provenance.get("mode") != "strict":
		return
	if provenance.get("status") == "ok" and provenance.get("strictAcceptable"):
		return
	raise ProvenanceError(strict_refusal_message(provenance, stage))


def format_provenance_banner(provenance: dict, phase: str = "") -> str:
	mode = provenance.get("mode")
	status = str(provenance.get("status") or "mismatch").upper()
	label = provenance.get("label")
	executable = provenance.get("executable") or {}
	repository = provenance.get("repository") or {}
	embedded = provenance.get("embedded") or {}
	frameworks = provenance.get("frameworks") or {}
	phase_tag = f" {phase}" if phase else ""
	header = f"[provenance{phase_tag}]"
	lines = [
		"=" * 78,
		f"{header} mode={mode} status={status} label={label} "
		f"releaseEligible={'yes' if provenance.get('releaseEligible') else 'NO'} "
		f"developmentBuild={'yes' if provenance.get('developmentBuild') else 'no'}",
		f"{header} expectedCommit={provenance.get('expectedCommit') or 'unavailable'} "
		f"repositoryCommit={repository.get('commit') or 'unavailable'} "
		f"repositoryDirty={repository.get('dirty')} "
		f"dirtyEntries={repository.get('dirtyEntryCount')}",
		f"{header} executable={executable.get('resolvedPath') or executable.get('path')} "
		f"sha256={executable.get('sha256')} bytes={executable.get('bytes')}",
		f"{header} embeddedSourceCommit={embedded.get('sourceCommit') or 'unavailable'} "
		f"embeddedSourceDirty={embedded.get('sourceDirty')} "
		f"frameworks={len(frameworks.get('frameworks') or [])}/"
		f"{frameworks.get('expectedCount')} "
		f"digestEvidence={frameworks.get('digestEvidencePresent')}",
		f"{header} buildConfiguration="
		f"{(provenance.get('buildConfiguration') or {}).get('configurationHint')!r} "
		f"buildDate={(provenance.get('buildConfiguration') or {}).get('buildDate')}",
	]
	for reason in provenance.get("mismatches") or []:
		lines.append(f"{header} MISMATCH {reason}")
	for reason in provenance.get("deviations") or []:
		lines.append(f"{header} DEVIATION {reason}")
	post = provenance.get("postRun")
	if post:
		comparison = post.get("comparison") or {}
		lines.append(
			f"{header} postRun status={post.get('status')} artifactStable="
			f"{comparison.get('artifactStable')} executableStable="
			f"{comparison.get('executableStable')} frameworksStable="
			f"{comparison.get('frameworksStable')} "
			f"repositoryCommitStable={comparison.get('repositoryCommitStable')}")
	lines.append("=" * 78)
	return "\n".join(lines)


def compare_run_state(pre: dict, post: dict) -> dict:
	def executable_signature(provenance: dict) -> tuple:
		executable = provenance.get("executable") or {}
		return (executable.get("resolvedPath"), executable.get("sha256"), executable.get("bytes"))

	def framework_signature(provenance: dict) -> tuple:
		frameworks = ((provenance.get("frameworks") or {}).get("frameworks") or [])
		return tuple(
			(entry.get("name"), entry.get("sha256"), entry.get("exists"))
			for entry in frameworks)

	exe_stable = executable_signature(pre) == executable_signature(post)
	fw_stable = framework_signature(pre) == framework_signature(post)
	repo_commit_stable = (
		(pre.get("repository") or {}).get("commit")
		== (post.get("repository") or {}).get("commit"))
	expected_stable = pre.get("expectedCommit") == post.get("expectedCommit")
	return {
		"executableStable": exe_stable,
		"frameworksStable": fw_stable,
		"artifactStable": exe_stable and fw_stable,
		"repositoryCommitStable": repo_commit_stable,
		"expectedCommitStable": expected_stable,
	}


def apply_post_run(pre: dict, post: dict) -> dict:
	comparison = compare_run_state(pre, post)
	extra: list[str] = []
	if not comparison["executableStable"]:
		extra.append(
			"executable_changed_during_run: executable path/hash/size changed between "
			"pre-run and post-run provenance collection")
	if not comparison["frameworksStable"]:
		extra.append(
			"framework_changed_during_run: a MAD framework binary changed or disappeared "
			"between pre-run and post-run provenance collection")
	if not comparison["repositoryCommitStable"]:
		extra.append(
			"repository_commit_changed_during_run: repository HEAD changed during the benchmark")
	if not comparison["expectedCommitStable"]:
		extra.append("expected_commit_changed_during_run: expected commit changed during the benchmark")
	for reason in extra:
		if reason not in pre.setdefault("mismatches", []):
			pre["mismatches"].append(reason)
	for reason in post.get("mismatches") or []:
		if reason not in pre.setdefault("mismatches", []):
			pre["mismatches"].append(reason)
	for reason in post.get("deviations") or []:
		if reason not in pre.setdefault("deviations", []):
			pre["deviations"].append(reason)
	pre["reasons"] = list(pre.get("mismatches") or []) + list(pre.get("deviations") or [])
	pre["strictAcceptable"] = not pre["mismatches"] and not pre["deviations"]
	if pre.get("mode") == "strict":
		pre["status"] = "ok" if pre["strictAcceptable"] else "mismatch"
	else:
		pre["status"] = "mismatch" if pre["mismatches"] else "dev"
	pre["label"] = {
		"ok": "verified-clean",
		"dev": "development-build",
		"mismatch": "provenance-mismatch",
	}[pre["status"]]
	pre["releaseEligible"] = pre["status"] == "ok"
	pre["developmentBuild"] = pre["status"] != "ok"
	pre["postRun"] = {
		"checkedAt": post.get("generatedAt"),
		"mode": post.get("mode"),
		"status": post.get("status"),
		"mismatches": list(post.get("mismatches") or []),
		"deviations": list(post.get("deviations") or []),
		"comparison": comparison,
	}
	return pre
