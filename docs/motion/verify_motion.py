#!/usr/bin/env python3
"""Dependency-free Phase 2 scalar reference and conformance checks."""

import bisect
import json
import math
from pathlib import Path

HERE = Path(__file__).resolve().parent


def read(name):
    return json.loads((HERE / name).read_text(encoding="utf-8"))


TOKENS = read("motion-tokens.v1.json")
INPUT = TOKENS["input"]
SETTLE = TOKENS["settle"]
LEAF = TOKENS["leaf"]


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def shape(value, schema, path="$"):
    """Validate the Draft 2020-12 vocabulary used by this schema."""
    if "const" in schema:
        require(type(value) is type(schema["const"]) and value == schema["const"], path)
    if "enum" in schema:
        require(value in schema["enum"], path)
    kind = schema.get("type")
    if kind == "object":
        require(isinstance(value, dict), path)
        require(set(value) == set(schema["required"]) == set(schema["properties"]), path)
        for key, child in schema["properties"].items():
            shape(value[key], child, f"{path}.{key}")
    if kind == "array":
        require(isinstance(value, list), path)
        require(schema["minItems"] <= len(value) <= schema["maxItems"], path)
        for index, child in enumerate(value):
            target = schema["prefixItems"][index] if "prefixItems" in schema else schema["items"]
            shape(child, target, f"{path}[{index}]")
    if kind == "number":
        require(type(value) in (int, float) and math.isfinite(value), path)
        require(schema.get("minimum", -math.inf) <= value <= schema.get("maximum", math.inf), path)
        require(value > schema.get("exclusiveMinimum", -math.inf), path)


def sat(x):
    return max(0.0, min(1.0, x))


def mix(a, b, t):
    return a + (b - a) * t


def clamp(x, lo, hi):
    return max(lo, min(hi, x))


def bezier(name, time_fraction):
    t = sat(time_fraction)
    if name == "linear" or t in (0, 1):
        return t
    x1, y1, x2, y2 = TOKENS["curves"][name]

    def component(u, a, b):
        return 3 * (1 - u) ** 2 * u * a + 3 * (1 - u) * u ** 2 * b + u ** 3

    low, high = 0.0, 1.0
    for _ in range(40):
        mid = (low + high) / 2
        if component(mid, x1, x2) < t:
            low = mid
        else:
            high = mid
    return component((low + high) / 2, y1, y2)


def progress(j, applied_dx, width, binding):
    return clamp(j - binding * applied_dx / (INPUT["travelWidthRatio"] * width), -1, 1)


def velocity(samples, release_us):
    latest = {}
    for stamp_us, x in samples:
        if stamp_us <= release_us:
            latest[stamp_us] = x
    points = [(stamp, latest[stamp]) for stamp in sorted(latest)]
    if not points or not all(math.isfinite(x) for _, x in points):
        return 0.0
    last_motion = max(
        (stamp for (_, previous), (stamp, x) in zip(points, points[1:]) if x != previous),
        default=-math.inf,
    )
    if release_us - last_motion >= INPUT["stationaryMs"] * 1000:
        return 0.0
    points = [(stamp, x) for stamp, x in points if stamp >= release_us - INPUT["velocityWindowMs"] * 1000]
    if len(points) < 2 or points[-1][0] - points[0][0] < INPUT["velocityMinSpanMs"] * 1000:
        return 0.0
    times = [(stamp - release_us) / 1_000_000 for stamp, _ in points]
    mean_t = math.fsum(times) / len(times)
    mean_x = math.fsum(x for _, x in points) / len(points)
    return math.fsum((t - mean_t) * (x - mean_x) for t, (_, x) in zip(times, points)) / math.fsum(
        (t - mean_t) ** 2 for t in times
    )


def release(p, v, available=True, canceled=False):
    eps = INPUT["thresholdEpsilon"]
    if canceled or not available or p == 0:
        return 0
    if v <= INPUT["reverseVelocity"] + eps:
        return 0
    if p >= INPUT["flickMinProgress"] - eps and v >= INPUT["flickVelocity"] - eps:
        return 1
    minimum = INPUT["distanceProgress"] - eps
    return int(p >= minimum and p + INPUT["lookaheadSeconds"] * v >= minimum)


def progress_velocity(vx, width, binding, j):
    if not j:
        return 0.0
    limit = INPUT["progressVelocityCap"]
    return clamp(-binding * math.copysign(1, j) * vx / (INPUT["travelWidthRatio"] * width), -limit, limit)


def settle(p, g, v, tier, forced=False):
    d = abs(g - p)
    if d == 0:
        return 0.0, 0.0
    w = 0.0 if forced else max(0.0, math.copysign(1, g - p) * v)
    path = SETTLE["complete" + tier] if g else SETTLE["cancel"]
    duration = clamp(
        (path["baseMs"] + path["distanceMs"] * d) / (1 + SETTLE["speedSeconds"] * w),
        path["minMs"], path["maxMs"],
    )
    return duration, min(SETTLE["tangentCap"], w * duration / (1000 * d))


def settle_sample(p, g, elapsed_ms, duration, tangent, multiplier=1):
    a = sat(elapsed_ms / (multiplier * duration)) if duration else 1
    return mix(p, g, a * a * (3 - 2 * a) + tangent * a * (1 - a) ** 2)


def spring_shape(name, x, g, velocity0):
    token = TOKENS["springs"][name]
    mass, stiffness, damping = (token[key] for key in ("mass", "stiffness", "damping"))
    omega2 = stiffness / mass
    rate = damping / (2 * mass)
    frequency = math.sqrt(max(0.0, omega2 - rate * rate))
    a = x - g
    b = velocity0 + rate * a

    def sample(t):
        decay = math.exp(-rate * t)
        if frequency:
            sine, cosine = math.sin(frequency * t), math.cos(frequency * t)
            f = a * cosine + b * sine / frequency
            df = -a * frequency * sine + b * cosine
        else:
            f = a + b * t
            df = b
        return decay * f, decay * (df - rate * f)

    def zeros(f0, df0, end):
        if frequency:
            phase = math.atan2((df0 + rate * f0) / frequency, f0)
            first = ((phase + math.pi / 2) % math.pi) / frequency
            return [
                first + i * math.pi / frequency
                for i in range(1 + int(end * frequency / math.pi))
                if 0 < first + i * math.pi / frequency < end
            ]
        slope = df0 + rate * f0
        root = -f0 / slope if slope else -1
        return [root] if 0 < root < end else []

    end = token["endMs"] / 1000
    acceleration0 = -2 * rate * velocity0 - omega2 * a
    jerk0 = -2 * rate * acceleration0 - omega2 * velocity0
    bounds = (TOKENS["springSnap"]["position"], TOKENS["springSnap"]["velocityPerSecond"])
    candidates = [0.0, end]
    for index, extrema in enumerate((zeros(velocity0, acceleration0, end), zeros(acceleration0, jerk0, end))):
        partitions = [0] + extrema + [end]
        candidates.extend(extrema)
        for start, finish in zip(partitions, partitions[1:]):
            left, right = sample(start)[index], sample(finish)[index]
            for target in (-bounds[index], bounds[index]):
                if min(left, right) <= target <= max(left, right):
                    low, high = start, finish
                    for _ in range(48):
                        mid = (low + high) / 2
                        if (sample(mid)[index] < target) == (left < right):
                            low = mid
                        else:
                            high = mid
                    candidates.append((low + high) / 2)
    snap = next(
        (t for t in sorted(candidates)
         if all(abs(value) <= limit + 1e-12 for value, limit in zip(sample(t), bounds))),
        end,
    )

    def snapped_sample(t):
        if t >= snap:
            return g, 0.0
        displacement, rate_at_t = sample(max(0.0, t))
        return g + displacement, rate_at_t

    return snap, snapped_sample


def leaf(width, q):
    edge = width * (1 - q)
    angle = LEAF["capDeg"] * q
    radians = math.radians(angle)
    camera = LEAF["cameraWidths"] * width
    z_max = width * math.sin(radians)
    h = edge * (1 - z_max / camera) - width * math.cos(radians)
    return edge, angle, camera, z_max, h


def homography(width, height, q, binding):
    """Row-major matrix taking original screen-local units to screen-local units."""
    _, angle, camera, z_max, h = leaf(width, q)
    c = math.cos(math.radians(angle))
    k = z_max / (width * camera)
    cy = height / 2
    if binding == 1:
        return ((c, 0, h), (-cy * k, 1, 0), (-k, 0, 1))
    return ((c + width * k, 0, width * (1 - width * k - c) - h),
            (cy * k, 1, -cy * width * k), (k, 0, 1 - width * k))


def project(matrix, x, y):
    a, b, c = [row[0] * x + row[1] * y + row[2] for row in matrix]
    return a / c, b / c


def srgb_to_linear(channel):
    return channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4


def rgba(color, alpha):
    return tuple(alpha * srgb_to_linear(int(color[i:i + 2], 16) / 255) for i in (0, 2, 4)) + (alpha,)


def stop_gradient(stops, x):
    x = clamp(x, stops[0][0], stops[-1][0])
    right = min(len(stops) - 1, bisect.bisect_right([offset for offset, _ in stops], x))
    a, start = stops[right - 1]
    b, end = stops[right]
    return tuple(mix(l, r, (x - a) / (b - a)) for l, r in zip(start, end))


def rail(x, start, end, count):
    r = sat((x - start) / (end - start))
    return r, math.floor(r * (count - 1) + 0.5)


def close(actual, expected, name, tolerance=1e-8):
    if isinstance(expected, list):
        require(len(actual) == len(expected), name)
        for index, (entry, target) in enumerate(zip(actual, expected)):
            close(entry, target, f"{name}[{index}]", tolerance)
    elif isinstance(expected, (float, int)):
        require(abs(actual - expected) <= tolerance, f"{name}: {actual} != {expected}")
    else:
        require(actual == expected, f"{name}: {actual} != {expected}")


def verify():
    fixtures = read("motion-fixtures.v1.json")
    require(fixtures["contract"] == TOKENS["contract"] and fixtures["fixtureVersion"] == 1, "fixture version")
    shape(TOKENS, read("motion-tokens.v1.schema.json"))
    for key, value in TOKENS["flight"].items():
        if key.endswith("Window"):
            require(value[0] < value[1], key)
    stops = [stop["at"] for stop in LEAF["rollStops"]]
    require(stops[0] == 0 and stops[-1] == 1 and all(a < b for a, b in zip(stops, stops[1:])), "gradient stops")
    require(TOKENS["library"]["widthBreaksU"] == sorted(set(TOKENS["library"]["widthBreaksU"])), "width classes")
    for spring in TOKENS["springs"].values():
        require(spring["damping"] ** 2 <= 4 * spring["mass"] * spring["stiffness"], "supported springs")
    velocities = {case["id"]: velocity(case["samples"], case["releaseUs"]) for case in fixtures["velocities"]}
    for case in fixtures["releases"]:
        name = case["id"]
        p, v, g = (case[key] for key in ("p", "v", "g"))
        if "dx" in case:
            j = progress(case.get("j0", 0), case["dx"], 1000, case.get("binding", 1))
            close(j, case["j"], name)
            close(abs(j), p, name)
            if "velocityTrace" in case:
                close(progress_velocity(velocities[case["velocityTrace"]], 1000, case.get("binding", 1), j), v, name)
        close(release(p, v, case.get("available", True), case.get("canceled", False)), g, name)
        if "durationMs" in case:
            duration, tangent = settle(p, g, v, "3d")
            close(duration, case["durationMs"], name, 0.0005)
            close(settle_sample(p, g, duration / 2, duration, tangent), case["half"], name, 0.000005)
    for case in fixtures["velocities"]:
        close(velocities[case["id"]], case["vx"], case["id"])
    for name, values in fixtures["curves"].items():
        close([bezier(name, t) for t in fixtures["curveTimes"]], values, name)
    for case in fixtures["springs"]:
        snap, sample = spring_shape(case["name"], case["x"], case["g"], case["v"])
        close(sample(case["timeMs"] / 1000), case["value"], case["name"])
        close(sample(snap), [case["g"], 0], "spring rest")
    _, board = spring_shape("board", 0, 1, 0)
    close(board(math.pi / math.sqrt(252))[0], 1 + math.exp(-18 * math.pi / math.sqrt(252)), "Board peak")
    _, press = spring_shape("contact", 0, 1, 0)
    position, speed = press(0.030)
    _, release_press = spring_shape("board", position, 0, speed)
    close(release_press(0), [position, speed], "bookmark interruption carries position and velocity")
    geometry = fixtures["geometry"]
    width, height = geometry["stage"]
    close(leaf(width, 0.5), geometry["halfLeaf"], "half leaf", 0.0005)
    for case in geometry["points"]:
        matrix = homography(width, height, case["q"], case["binding"])
        close(project(matrix, *case["source"]), case["projected"], "projected point", 0.0005)
    for binding in (-1, 1):
        for q in (0, 0.25, 0.5, 0.75, 0.99, 1):
            matrix = homography(width, height, q, binding)
            source_edge = width if binding == 1 else 0
            edge = width * (1 - q) if binding == 1 else width * q
            close(project(matrix, source_edge, height / 2), [edge, height / 2], "registered edge")
    next_pose, previous_pose = fixtures["inverse"]
    def composition(pose):
        if pose["direction"] == "next":
            return pose["source"], pose["neighbor"], pose["p"]
        return pose["neighbor"], pose["source"], 1 - pose["p"]
    require(composition(next_pose) == composition(previous_pose), "same top/base/q in either direction")
    p, v, g = (fixtures["releases"][0][key] for key in ("p", "v", "g"))
    duration, tangent = settle(p, g, v, "3d")
    for rate in (60, 90, 120):
        for multiplier in (0.5, 1, 2):
            interval = 1000 / rate
            frames = [i * interval for i in range(math.ceil(duration * multiplier / interval) + 2)]
            samples = [settle_sample(p, g, t, duration, tangent, multiplier) for t in frames]
            require(samples == sorted(samples), "monotone release")
            completion = frames[samples.index(g)]
            require(0 <= completion - duration * multiplier < interval, "one interval to endpoint")
            close(settle_sample(p, g, 100 * multiplier, duration, tangent, multiplier), fixtures["at100Ms"], "equal time")
            missed_frames = [frames[0], frames[-1]]
            close([settle_sample(p, g, t, duration, tangent, multiplier) for t in missed_frames],
                  [p, g], "elapsed-time catch-up after missed frames")
    for case in fixtures["gradients"]:
        ramp = [(s["at"], rgba(case[s["role"]], s["alpha"] * case["b"])) for s in LEAF["rollStops"]]
        close(stop_gradient(ramp, case["fraction"]), case["expected"], "premultiplied linear roll")
    scrub = fixtures["scrub"]
    close(rail(scrub["x"], scrub["start"], scrub["end"], scrub["count"]), [scrub["r"], scrub["i"]], "RTL rail")
    print(f"Motion v1 verified: {len(fixtures['releases'])} releases, {len(fixtures['velocities'])} velocity traces, "
          f"5 curves, {len(fixtures['springs'])} spring samples, geometry, inversion, gradient, RTL rail, "
          "and 60/90/120 Hz at 0.5×/1×/2×.")


if __name__ == "__main__":
    verify()
