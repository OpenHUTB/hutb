#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""OpenHUTB sensor-fusion unified outlet (ZMQ 5560) test.

Subscribes to the unified outlet published by USensorFusionSubsystem
(settings.json: SensorFusion.Enabled = true) and checks:

  1. samples arrive (>= --min-samples within --duration seconds),
  2. all three domains show up: 0 = Carla, 1 = AirSim, 2 = MuJoCo,
  3. every sample carries the complete field set:
     frame, t_sim, t_wall, domain, sensor_type, source_time, pos[3], rot[3],
     value, valid,
  4. t_sim is monotonically non-decreasing (unified time base),
  5. frames are non-decreasing.

Note: the Carla domain (0) only produces samples while a Carla vehicle actor
exists in the world. If none is present the script spawns one
(vehicle.audi.a2, via the Carla Python API on --carla-port) and destroys it
again at the end.

Exit code: 0 = PASS, 1 = FAIL, 2 = missing dependency (pyzmq).

Requires:  pip install pyzmq      (plus the hutb/carla Python package for the
                                   optional Carla vehicle spawn)
Usage:     python test_sensor_fusion.py [--host 127.0.0.1] [--zmq-port 5560]
                                      [--carla-port 2000] [--no-carla-spawn]
                                      [--wait 60] [--duration 10] [--min-samples 50]
"""
import argparse
import json
import sys
import time

try:
    import zmq
except ImportError:
    print("FAIL: pyzmq is not installed. Install it with: pip install pyzmq")
    sys.exit(2)

DOMAIN_NAMES = {0: "Carla", 1: "AirSim", 2: "MuJoCo"}
REQUIRED_FIELDS = ("frame", "t_sim", "t_wall", "domain", "sensor_type",
                   "source_time", "pos", "rot", "value", "valid")
REQUIRED_DOMAINS = (0, 1, 2)


def _is_number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def validate_sample(s):
    """Return a list of problems for one sample record (empty = ok)."""
    problems = []
    for f in REQUIRED_FIELDS:
        if f not in s:
            problems.append("missing field '%s'" % f)
    if problems:
        return problems
    if not isinstance(s["frame"], int) or isinstance(s["frame"], bool):
        problems.append("frame is not int")
    for f in ("t_sim", "t_wall", "source_time", "value"):
        if not _is_number(s[f]):
            problems.append("%s is not a number" % f)
    if not isinstance(s["domain"], int) or isinstance(s["domain"], bool):
        problems.append("domain is not int")
    if not isinstance(s["sensor_type"], int) or isinstance(s["sensor_type"], bool):
        problems.append("sensor_type is not int")
    for f in ("pos", "rot"):
        v = s[f]
        if not (isinstance(v, list) and len(v) == 3 and all(_is_number(x) for x in v)):
            problems.append("%s is not [x, y, z] numbers" % f)
    if not isinstance(s["valid"], bool):
        problems.append("valid is not bool")
    return problems


def ensure_carla_vehicle(carla_port, wait=60.0):
    """Make sure a Carla vehicle exists (domain 0 = Carla samples only appear
    while a Carla vehicle actor is in the world). Spawns vehicle.audi.a2 if
    needed. Returns (actor_or_None, message)."""
    try:
        import carla
    except Exception as e:  # carla python package not installed
        return None, "carla python module not available (%s)" % e
    last = None
    deadline = time.time() + wait
    while time.time() < deadline:
        try:
            client = carla.Client("127.0.0.1", carla_port)
            client.set_timeout(10.0)
            world = client.get_world()
            existing = list(world.get_actors().filter("vehicle.*"))
            if existing:
                return None, "existing Carla vehicle id=%d" % existing[0].id
            bp = world.get_blueprint_library().filter("vehicle.audi.a2")[0]
            for sp in world.get_map().get_spawn_points():
                veh = world.try_spawn_actor(bp, sp)
                if veh is not None:
                    return veh, "spawned Carla vehicle id=%d" % veh.id
            return None, "no spawn point accepted a vehicle"
        except Exception as e:
            last = e
            time.sleep(1.0)
    return None, "Carla API not reachable on port %d (%s)" % (carla_port, last)


def main():
    ap = argparse.ArgumentParser(description="OpenHUTB sensor-fusion unified outlet (5560) test")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--zmq-port", type=int, default=5560)
    ap.add_argument("--carla-port", type=int, default=2000,
                    help="Carla RPC port used to spawn a vehicle when none exists (CI uses 3654)")
    ap.add_argument("--no-carla-spawn", action="store_true",
                    help="do not try to spawn a Carla vehicle")
    ap.add_argument("--wait", type=float, default=60.0,
                    help="seconds to wait for the first sample (the simulator may still be starting)")
    ap.add_argument("--duration", type=float, default=10.0,
                    help="seconds of samples to collect after the first sample")
    ap.add_argument("--min-samples", type=int, default=50)
    args = ap.parse_args()

    # 0) the Carla domain needs a Carla vehicle actor to exist -> spawn one if needed
    spawned_veh = None
    if not args.no_carla_spawn:
        spawned_veh, carla_msg = ensure_carla_vehicle(args.carla_port, wait=args.wait)
        print("carla vehicle      : %s" % carla_msg)

    endpoint = "tcp://%s:%d" % (args.host, args.zmq_port)
    ctx = zmq.Context()
    sock = ctx.socket(zmq.SUB)
    sock.setsockopt(zmq.LINGER, 0)
    sock.connect(endpoint)
    sock.setsockopt(zmq.SUBSCRIBE, b"")
    print("subscribing to %s ..." % endpoint)

    poller = zmq.Poller()
    poller.register(sock, zmq.POLLIN)

    samples = []
    parse_errors = []

    # 1) wait for the first sample (the simulator may still be starting)
    t_wait_end = time.time() + args.wait
    while time.time() < t_wait_end:
        if poller.poll(200):
            raw = sock.recv()
            try:
                rec = json.loads(raw.decode("utf-8"))
            except Exception as e:
                parse_errors.append(str(e))
                continue
            if isinstance(rec, dict):
                samples.append(rec)
                break
            parse_errors.append("record is not a JSON object")

    if not samples:
        sock.close(0)
        ctx.term()
        if spawned_veh is not None:
            try:
                spawned_veh.destroy()
            except Exception:
                pass
        print("FAIL: no samples received from %s within %.0f s." % (endpoint, args.wait))
        print("      Check: SensorFusion.Enabled = true in settings.json and the simulator is running.")
        return 1

    # 2) collect for --duration seconds
    t_end = time.time() + args.duration
    while time.time() < t_end:
        if poller.poll(200):
            raw = sock.recv()
            try:
                rec = json.loads(raw.decode("utf-8"))
            except Exception as e:
                parse_errors.append(str(e))
                continue
            if isinstance(rec, dict):
                samples.append(rec)
            else:
                parse_errors.append("record is not a JSON object")

    sock.close(0)
    ctx.term()

    if spawned_veh is not None:
        try:
            spawned_veh.destroy()
        except Exception:
            pass

    # ---- evaluate ----
    problems = []
    domain_counts = {}
    type_counts = {}
    bad_fields = 0
    bad_examples = []
    t_prev = None
    t_decreases = 0
    f_prev = None
    f_decreases = 0
    frames = []
    ts = []

    for s in samples:
        d = s.get("domain")
        if isinstance(d, int) and not isinstance(d, bool):
            domain_counts[d] = domain_counts.get(d, 0) + 1
        st = s.get("sensor_type")
        if isinstance(st, int) and not isinstance(st, bool):
            type_counts[st] = type_counts.get(st, 0) + 1
        probs = validate_sample(s)
        if probs:
            bad_fields += 1
            if len(bad_examples) < 3:
                bad_examples.append(probs[0])
        t = s.get("t_sim")
        if _is_number(t):
            ts.append(t)
            if t_prev is not None and t < t_prev:
                t_decreases += 1
            t_prev = t
        fr = s.get("frame")
        if isinstance(fr, int) and not isinstance(fr, bool):
            frames.append(fr)
            if f_prev is not None and fr < f_prev:
                f_decreases += 1
            f_prev = fr

    if len(samples) < args.min_samples:
        problems.append("too few samples: %d < %d" % (len(samples), args.min_samples))
    missing_domains = [d for d in REQUIRED_DOMAINS if domain_counts.get(d, 0) == 0]
    if missing_domains:
        problems.append("missing domain(s): " + ", ".join("%d(%s)" % (d, DOMAIN_NAMES[d]) for d in missing_domains))
    if bad_fields:
        problems.append("%d sample(s) with missing/invalid fields (e.g. %s)" % (bad_fields, "; ".join(bad_examples)))
    if t_decreases:
        problems.append("t_sim decreased %d time(s) - unified clock is not monotonic" % t_decreases)
    if f_decreases:
        problems.append("frame decreased %d time(s)" % f_decreases)
    if parse_errors:
        problems.append("%d unparseable record(s) (e.g. %s)" % (len(parse_errors), parse_errors[0]))

    print("")
    print("=== Sensor-fusion unified outlet test (%s) ===" % endpoint)
    print("samples collected : %d  (window %.1f s)" % (len(samples), args.duration))
    print("domains           : " + ", ".join(
        "%d=%s:%d" % (d, DOMAIN_NAMES.get(d, "?"), domain_counts.get(d, 0)) for d in sorted(domain_counts)))
    print("sensor types      : " + ", ".join("%d:%d" % (k, v) for k, v in sorted(type_counts.items())))
    if frames:
        print("frame range       : %d .. %d" % (min(frames), max(frames)))
    if ts:
        print("t_sim range       : %.6f .. %.6f  (%.3f s)" % (min(ts), max(ts), max(ts) - min(ts)))
    print("sample[0]         : " + json.dumps(samples[0], ensure_ascii=False)[:200])

    if problems:
        print("checks            : FAIL")
        for p in problems:
            print("  - " + p)
        print("RESULT: FAIL")
        return 1

    print("checks            : PASS (fields complete, 3 domains present, t_sim monotonic, frame monotonic)")
    print("RESULT: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
