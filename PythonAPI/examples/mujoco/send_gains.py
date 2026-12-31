#!/usr/bin/env python3
"""通过 ZMQ 向 URLab 关节体发送 PD 增益。

URLab 的 ZMQ 控制订阅器（UZmqControlSubscriber）监听
tcp://127.0.0.1:5556，接收多帧消息：

    第 0 帧: "<关节体前缀>/set_gains "      （注意末尾有一个空格）
    第 1 帧: 以关节名为键的 JSON，例如
             {"left_hip_pitch_joint": {"kp": 300, "kv": 5, "torque_limit": 88}}

本工具会从 tcp://127.0.0.1:5555 的状态流中自动发现关节体前缀，
然后周期性地发送增益；因此编辑器在运行期间重启也能继续工作。

它通过 ctypes 调用 libzmq，所以在没有安装 pyzmq 时也能运行
（插件本身已经带了 libzmq）。如果你已经有带 pyzmq 的策略环境，
URLab_Bridge/src/urlab_policy/unreal_env.py::send_gains 是等价的库内接口。

用法：
    python3 PythonAPI/examples/mujoco/send_gains.py
    python3 PythonAPI/examples/mujoco/send_gains.py --kp 300 --kv 5 --limit 88
    python3 PythonAPI/examples/mujoco/send_gains.py --duration 30
    python3 PythonAPI/examples/mujoco/send_gains.py --match g1_29dof --xml /path/to/model.xml

默认针对 URLab_Bridge/RoboJuDo/assets 下的 G1 29 自由度模型。关节列表从
该 MJCF 的 <actuator> 条目中读取；如果需要覆盖，使用 --joints 参数。

自动化测试：make check.mujoco（打包版 G1 测试）
"""

import argparse
import ctypes as C
import json
import os
import struct
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
DEFAULT_XML = (REPO_ROOT / "Unreal" / "CarlaUE4" / "Plugins" /
               "UnrealRoboticsLab" / "URLab_Bridge" / "RoboJuDo" / "assets" /
               "robots" / "g1" / "g1_29dof_rev_1_0.xml")
DEFAULT_LIBZMQ = (REPO_ROOT / "Unreal" / "CarlaUE4" / "Plugins" /
                  "UnrealRoboticsLab" / "third_party" / "install" /
                  "libzmq" / "lib" / "libzmq.so.5")

STATE_ENDPOINT = f"tcp://127.0.0.1:{os.environ.get('URLAB_ZMQ_STATE_PORT', '5555')}"
CONTROL_ENDPOINT = f"tcp://127.0.0.1:{os.environ.get('URLAB_ZMQ_CONTROL_PORT', '5556')}"

ZMQ_PUB = 1
ZMQ_SUB = 2
ZMQ_SNDMORE = 2
ZMQ_DONTWAIT = 1
ZMQ_SUBSCRIBE = 6
ZMQ_RCVMORE = 13

# 在 main() 中加载，避免不带 libzmq 的环境（例如单元测试）导入失败。
lib = None


def load_libzmq():
    candidates = ("libzmq.so.5", "libzmq.so", str(DEFAULT_LIBZMQ))
    for soname in candidates:
        try:
            return C.CDLL(soname)
        except OSError:
            continue
    sys.exit(f"libzmq not found (tried {', '.join(candidates)})")


def load_joint_names(xml_path: Path):
    root = ET.parse(xml_path).getroot()
    names = [child.attrib["joint"]
             for act in root.iter("actuator") for child in act
             if "joint" in child.attrib]
    if not names:
        sys.exit(f"No joint actuators found in {xml_path}")
    return names


def recv_one(sock, buf):
    n = lib.zmq_recv(sock, C.cast(buf, C.c_void_p), len(buf) - 1, ZMQ_DONTWAIT)
    if n < 0:
        return None, None
    topic = buf.raw[:n].decode("utf-8", "replace")
    more = C.c_int(0)
    more_size = C.c_size_t(C.sizeof(more))
    lib.zmq_getsockopt(sock, ZMQ_RCVMORE, C.byref(more), C.byref(more_size))
    payload = b""
    if more.value:
        n2 = lib.zmq_recv(sock, C.cast(buf, C.c_void_p), len(buf), 0)
        if n2 >= 0:
            payload = buf.raw[:n2]
    return topic, payload


def main():
    global lib

    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--kp", type=float, default=300.0,
                    help="位置增益（默认 300；G1 需要 >= 约 250）")
    ap.add_argument("--kv", type=float, default=5.0, help="速度增益（默认 5）")
    ap.add_argument("--limit", type=float, default=88.0,
                    help="每个关节的力矩上限，单位 Nm（默认 88）")
    ap.add_argument("--duration", type=float, default=0.0,
                    help="运行秒数；0 表示一直运行到 Ctrl+C（默认 0）")
    ap.add_argument("--match", default="g1_29dof",
                    help="用来选择关节体前缀的子串（默认 g1_29dof）")
    ap.add_argument("--xml", type=Path, default=DEFAULT_XML,
                    help="用于读取关节名的 MJCF（默认：自带的 G1 模型）")
    ap.add_argument("--joints", default="",
                    help="逗号分隔的关节名；覆盖 --xml")
    ap.add_argument("--state-endpoint", default=STATE_ENDPOINT)
    ap.add_argument("--control-endpoint", default=CONTROL_ENDPOINT)
    ap.add_argument("--rate", type=float, default=0.25,
                    help="两次 set_gains 消息之间的间隔秒数（默认 0.25）")
    ap.add_argument("--observe-only", action="store_true",
                    help="只订阅 base_z，不发送 set_gains")
    args = ap.parse_args()

    if args.joints:
        joints = [j.strip() for j in args.joints.split(",") if j.strip()]
    else:
        joints = load_joint_names(args.xml)

    gains = json.dumps({
        j: {"kp": args.kp, "kv": args.kv, "torque_limit": args.limit}
        for j in joints
    }).encode()
    print(f"joints: {len(joints)}  kp={args.kp} kv={args.kv} limit={args.limit}")

    lib = load_libzmq()
    lib.zmq_ctx_new.restype = C.c_void_p
    lib.zmq_socket.restype = C.c_void_p
    lib.zmq_socket.argtypes = [C.c_void_p, C.c_int]
    lib.zmq_connect.restype = C.c_int
    lib.zmq_connect.argtypes = [C.c_void_p, C.c_char_p]
    lib.zmq_setsockopt.restype = C.c_int
    lib.zmq_setsockopt.argtypes = [C.c_void_p, C.c_int, C.c_void_p, C.c_size_t]
    lib.zmq_send.restype = C.c_int
    lib.zmq_send.argtypes = [C.c_void_p, C.c_char_p, C.c_size_t, C.c_int]
    lib.zmq_recv.restype = C.c_int
    lib.zmq_recv.argtypes = [C.c_void_p, C.c_void_p, C.c_size_t, C.c_int]
    lib.zmq_getsockopt.restype = C.c_int
    lib.zmq_getsockopt.argtypes = [C.c_void_p, C.c_int, C.c_void_p,
                                   C.POINTER(C.c_size_t)]

    ctx = lib.zmq_ctx_new()
    sub = lib.zmq_socket(ctx, ZMQ_SUB)
    lib.zmq_connect(sub, args.state_endpoint.encode())
    lib.zmq_setsockopt(sub, ZMQ_SUBSCRIBE, C.cast(C.c_char_p(b""), C.c_void_p), 0)

    pub = lib.zmq_socket(ctx, ZMQ_PUB)
    lib.zmq_connect(pub, args.control_endpoint.encode())

    buf = C.create_string_buffer(65536)
    prefix = None
    last_send = 0.0
    last_status = 0.0
    t0 = time.monotonic()

    print(f"waiting for '{args.match}' state on {args.state_endpoint}")
    try:
        while args.duration <= 0 or time.monotonic() - t0 < args.duration:
            got_any = False
            while True:
                topic, payload = recv_one(sub, buf)
                if topic is None:
                    break
                got_any = True
                seg = topic.split("/", 1)[0]
                if args.match in seg and seg != prefix:
                    prefix = seg
                    print(f"[{time.monotonic() - t0:6.1f}s] articulation: {prefix}")
                if prefix and topic.startswith(prefix + "/base_state/") and len(payload) == 52:
                    z = struct.unpack("<13f", payload)[2]
                    now = time.monotonic()
                    if now - last_status >= 1.0:
                        print(f"[{now - t0:6.1f}s] base_z = {z:.3f} m  prefix={prefix}")
                        last_status = now

            now = time.monotonic()
            if prefix and not args.observe_only and now - last_send >= args.rate:
                topic = f"{prefix}/set_gains ".encode()
                lib.zmq_send(pub, topic, len(topic), ZMQ_SNDMORE)
                lib.zmq_send(pub, gains, len(gains), 0)
                last_send = now

            if not got_any:
                time.sleep(0.01)
    except KeyboardInterrupt:
        print("\ninterrupted")


if __name__ == "__main__":
    main()
