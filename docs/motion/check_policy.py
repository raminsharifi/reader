"""Executable Phase 3 admission and recovery examples. No renderer or product adapter."""
from dataclasses import dataclass, replace
from math import isfinite
from typing import Optional
import unittest

import verify_motion as v1

PERF = v1.TOKENS["performance"]


@dataclass(frozen=True)
class Cost:
    # Aggregate incremental reservations, including any pending retirements.
    total: int
    gpu: int
    longest: int
    max_plates_per_pane: int


@dataclass(frozen=True)
class Caps:
    total: int
    gpu: int
    edge: int

    def admits(self, cost):
        return (cost is not None and 0 < cost.total <= self.total
                and 0 <= cost.gpu <= min(cost.total, self.gpu)
                and 0 < cost.longest <= self.edge and 1 <= cost.max_plates_per_pane <= 2)


@dataclass(frozen=True)
class Request:
    # One leaf-eligible step after hit testing and unit resolution.
    caps: Caps
    full: Optional[Cost]
    flat: Optional[Cost]
    paper: Optional[Cost]
    exchange: Optional[Cost]
    reduced: bool = False
    protected: bool = False
    safe_source: bool = True
    flat_only: bool = False
    critical: bool = False


def admit(r, recovering):
    # None means unavailable or unqualified, including failed color/registration.
    if r.reduced:
        return "reduced"
    if r.protected or r.critical:
        return "fixed"
    if r.safe_source:
        if not (r.flat_only or recovering) and r.caps.admits(r.full):
            return "projected"
        if r.caps.admits(r.flat):
            return "flat"
        if r.caps.admits(r.paper):
            return "flat-paper"
    return "exchange" if r.caps.admits(r.exchange) else "fixed"


class Governor:
    """Serial events for a single window. t is monotonic milliseconds."""
    def __init__(self):
        self.recovering = self.pressure = False
        self.clear_since = None
        self.active = None

    def penalize(self, t):
        self.recovering = True
        self.clear_since = None if self.pressure else t
        self.clean = False

    def signal(self, t, pressure):
        if pressure:
            self.pressure = True
            self.penalize(t)
        elif self.pressure:
            self.pressure = False
            self.clear_since = t

    def start(self, t, request):
        if self.active is not None:
            raise RuntimeError("transaction still active")
        if request.critical:
            self.signal(t, True)
        self.active = admit(request, self.recovering)
        self.clean = not self.pressure
        self.slow = self.samples = 0
        return self.active

    def discontinuity(self):
        self.slow = 0
        self.clean = False

    def interval(self, t, actual, nominal):
        # Pass only contiguous, visible, same-epoch turn intervals here.
        if self.active not in ("projected", "flat", "flat-paper"):
            return
        if not all(isfinite(x) and x > 0 for x in (actual, nominal)):
            self.discontinuity()
            return
        self.samples += 1
        if actual > PERF["slowRatio"] * nominal:
            self.clean = False
            self.slow += 1
            if self.slow >= PERF["slowIntervals"]:
                self.penalize(t)
        else:
            self.slow = 0

    def end(self, t, successful):
        if (self.recovering and self.active in ("flat", "flat-paper")
                and self.clean and self.samples > 0 and successful and not self.pressure
                and self.clear_since is not None and t - self.clear_since >= PERF["recoveryMs"]):
            self.recovering = False
        self.active = None


class Examples(unittest.TestCase):
    # Tiny synthetic budgets in bytes to exercise inclusive limits.
    r = Request(Caps(128, 96, 16), Cost(128, 96, 16, 2),
                Cost(96, 64, 12, 2), Cost(64, 32, 8, 1), Cost(16, 8, 4, 1))

    def test_caps_and_safety(self):
        self.assertEqual(admit(self.r, False), "projected")
        for change in (dict(total=129), dict(gpu=97), dict(longest=17),
                       dict(max_plates_per_pane=3)):
            self.assertEqual(admit(replace(self.r, full=replace(self.r.full, **change)), False), "flat")
        for changes, want in [
            (dict(flat_only=True), "flat"), (dict(full=None, flat=None), "flat-paper"),
            (dict(safe_source=False), "exchange"), (dict(caps=Caps(16, 8, 4)), "exchange"),
            (dict(caps=Caps(1, 1, 1)), "fixed"),
            (dict(safe_source=False, exchange=None), "fixed"),
            (dict(protected=True), "fixed"), (dict(critical=True), "fixed"),
            (dict(reduced=True, critical=True), "reduced"),
        ]:
            self.assertEqual(admit(replace(self.r, **changes), False), want)

    def test_latch_and_recovery(self):
        g = Governor()
        self.assertEqual(g.start(0, self.r), "projected")
        for t, dt, nominal in [(16, 16, 10), (31, 15, 10), (51, 20, 20), (67, 16, 10)]:
            g.interval(t, dt, nominal)
        self.assertFalse(g.recovering)
        g.discontinuity()
        g.interval(83, 16, 10)
        self.assertFalse(g.recovering)
        g.interval(99, 16, 10)
        self.assertTrue(g.recovering)
        self.assertEqual(g.active, "projected")
        g.end(100, True)
        for start, end, success in [(1900, 2098, True), (2098, 2099, True)]:
            self.assertEqual(g.start(start, self.r), "flat")
            g.interval(start + 1, 1, 1)
            g.end(end, success)
        self.assertEqual(g.start(2500, self.r), "projected")

    def test_pressure_is_sticky(self):
        g = Governor()
        g.signal(0, True)
        self.assertEqual(g.start(3000, self.r), "flat")
        g.signal(3001, False)
        g.end(3010, True)
        for t, delta in [(5001, 16), (5200, float("nan")), (5400, 10), (5600, 10)]:
            self.assertEqual(g.start(t, self.r), "flat")
            g.interval(t + 20, delta, 10)
            g.end(t + 100, t != 5400)
        self.assertFalse(g.recovering)

    def test_elapsed_time(self):
        fixtures = v1.read("motion-fixtures.v1.json")
        for row in fixtures["releases"]:
            p, g, v = (row[k] for k in ("p", "g", "v"))
            for geometry in ("2d", "3d"):
                duration, tangent = v1.settle(p, g, v, geometry, forced=row.get("canceled", False))
                for scale in (0.5, 1, 2):
                    samples = [v1.settle_sample(p, g, t, duration, tangent, scale)
                               for t in (0, 8, 8, 25, 42, 111, 200, 700)]
                    self.assertEqual(samples[1], samples[2])
                    self.assertEqual(samples, sorted(samples, reverse=(g == 0)))
                    self.assertAlmostEqual(samples[-1], g)
        self.assertEqual(v1.settle(0.24, 1, 0, "2d")[0], 211.6)


if __name__ == "__main__":
    unittest.main()
