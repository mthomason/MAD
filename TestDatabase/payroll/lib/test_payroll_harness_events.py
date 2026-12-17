#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Deterministic regression tests for the K late-credential gate detector.

Run: python3 -I TestDatabase/payroll/lib/test_payroll_harness_events.py
"""

import copy
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import payroll_harness as harness


def _base_events():
    a_start = {"event": "operation-start", "alias": "a_late", "ts": 99.9}
    enter = {"event": "gate-enter", "alias": "a_late", "point": "credential",
             "gateId": "a_late:credential:0:3", "ts": 100.0}
    b_start = {"event": "operation-start", "alias": "b_new", "ts": 100.1}
    b_end = {"event": "operation-end", "alias": "b_new", "ts": 100.2}
    exit_ = {"event": "gate-exit", "alias": "a_late", "point": "credential",
             "gateId": "a_late:credential:0:3", "ts": 100.25, "timedOut": False,
             "releaseReason": "releaseOnEvent", "releaseEvent": "operation-end",
             "releaseEventAlias": "b_new", "releaseEventTs": 100.2,
             "elapsedMs": 240.0, "cancelIssued": True}
    a_end = {"event": "operation-end", "alias": "a_late", "ts": 100.3}
    return [a_start, enter, b_start, b_end, exit_, a_end]


def _at(events, event_type, alias):
    for i, event in enumerate(events):
        if event.get("event") == event_type and event.get("alias") == alias:
            return i
    raise AssertionError(f"missing {event_type}/{alias}")


class KLateGateValidatorTests(unittest.TestCase):
    def test_correct_order_accepted(self):
        ok, detail = harness.validate_k_late_gate_events(_base_events())
        self.assertTrue(ok, detail)

    def test_old_file_order_race_rejected(self):
        events = _base_events()
        exit_i = _at(events, "gate-exit", "a_late")
        b_end_i = _at(events, "operation-end", "b_new")
        popped = events.pop(exit_i)
        events.insert(events.index(next(e for e in events if e.get("event") == "operation-end" and e.get("alias") == "b_new")), popped)
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("file order", detail)

    def test_missing_release_reason_rejected(self):
        events = _base_events()
        events[_at(events, "gate-exit", "a_late")]["releaseReason"] = "deadline"
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("releaseReason", detail)

    def test_wrong_release_event_alias_rejected(self):
        events = _base_events()
        events[_at(events, "gate-exit", "a_late")]["releaseEventAlias"] = "a_late"
        ok, _ = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)

    def test_duplicate_lifecycle_event_rejected(self):
        events = _base_events()
        events.append(copy.deepcopy(events[_at(events, "operation-end", "b_new")]))
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("duplicate", detail)

    def test_missing_gate_exit_rejected(self):
        events = _base_events()
        del events[_at(events, "gate-exit", "a_late")]
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("gate-exit", detail)

    def test_missing_gate_id_rejected(self):
        events = _base_events()
        enter = events[_at(events, "gate-enter", "a_late")]
        exit_ = events[_at(events, "gate-exit", "a_late")]
        enter.pop("gateId")
        exit_.pop("gateId")
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("gateId", detail)

    def test_timeout_exit_rejected(self):
        events = _base_events()
        events[_at(events, "gate-exit", "a_late")]["timedOut"] = True
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("timedOut", detail)

    def test_operation_lifecycle_outside_gate_rejected(self):
        events = _base_events()
        a_end = events.pop(_at(events, "operation-end", "a_late"))
        events.insert(0, a_end)
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("file order", detail)

    def test_non_monotonic_timestamps_rejected(self):
        events = _base_events()
        exit_i = _at(events, "gate-exit", "a_late")
        events[exit_i]["ts"] = 100.15
        events[exit_i]["elapsedMs"] = 140.0
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("non-monotonic", detail)

    def test_release_timestamp_mismatch_rejected(self):
        events = _base_events()
        events[_at(events, "gate-exit", "a_late")]["releaseEventTs"] = 100.19
        ok, _ = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)

    def test_gate_identity_mismatch_rejected(self):
        events = _base_events()
        events[_at(events, "gate-exit", "a_late")]["gateId"] = "a_late:credential:1:3"
        ok, detail = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)
        self.assertIn("gateId", detail)

    def test_inconsistent_elapsed_rejected(self):
        events = _base_events()
        events[_at(events, "gate-exit", "a_late")]["elapsedMs"] = 9999.0
        ok, _ = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)

    def test_cancel_not_issued_rejected(self):
        events = _base_events()
        events[_at(events, "gate-exit", "a_late")]["cancelIssued"] = False
        ok, _ = harness.validate_k_late_gate_events(events)
        self.assertFalse(ok)


if __name__ == "__main__":
    unittest.main()
