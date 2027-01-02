#!/usr/bin/env python3
"""打包级 G1 Python 行走回归测试。

由 Check.sh --mujoco 在打包后的 CarlaUE4 启动、Town10HD 地图加载完成后运行：

    python -m unittest -v test_packaged_g1_walk

测试进程本身只依赖标准库；实际行走由子进程运行 walk_g1.py 完成。
walk_g1.py 需要 torch / numpy / pyzmq，可用环境变量 MUJOCO_WALK_PYTHON
指定已安装这些依赖的 Python 解释器（未设置时使用当前解释器）。

测试从出生站姿出发，运行 walk_g1.py --vx 0.8 --duration 12，解析输出中的
最终位移和机身高度，验证 G1 没有摔倒且确实向前行走。
"""

import os
import re
import subprocess
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
WALK_G1 = REPO_ROOT / "PythonAPI" / "examples" / "mujoco" / "walk_g1.py"

DURATION = 12.0
MIN_FORWARD = 1.0       # 12 秒至少前进 1 米（打包版实测约 2.5~2.8 米）
MIN_HEIGHT = 0.55       # 站立/行走时骨盆高度约 0.75~0.81 米，倒地约 0.1~0.2 米


def _endpoint(prefix, default_port):
    """读取 MUJOCO_ZMQ_*_PORT 或 URLAB_ZMQ_*_PORT，返回本机 ZMQ 端点。"""
    for env_name in ("MUJOCO_ZMQ_%s_PORT" % prefix,
                     "URLAB_ZMQ_%s_PORT" % prefix):
        port = os.environ.get(env_name)
        if port:
            return "tcp://127.0.0.1:%s" % port
    return "tcp://127.0.0.1:%d" % default_port


class TestPackagedG1Walk(unittest.TestCase):
    def _walk_python(self):
        python = os.environ.get("MUJOCO_WALK_PYTHON") or sys.executable
        probe = subprocess.run(
            [python, "-c", "import torch, numpy, zmq"],
            capture_output=True, text=True, timeout=60,
        )
        if probe.returncode != 0:
            self.skipTest(
                "walk_g1.py 依赖不可用（%s）：请用 MUJOCO_WALK_PYTHON 指定已安装 "
                "torch/numpy/pyzmq 的 Python。\n%s" % (python, probe.stderr)
            )
        return python

    def test_packaged_g1_walks_forward(self):
        python = self._walk_python()
        state_endpoint = _endpoint("STATE", 5555)
        control_endpoint = _endpoint("CONTROL", 5556)
        info_endpoint = _endpoint("INFO", 5557)

        cmd = [
            python,
            str(WALK_G1),
            "--state-endpoint", state_endpoint,
            "--control-endpoint", control_endpoint,
            "--info-endpoint", info_endpoint,
            "--vx", "0.8",
            "--duration", str(int(DURATION)),
        ]
        try:
            proc = subprocess.run(
                cmd, capture_output=True, text=True, timeout=DURATION + 60
            )
        except subprocess.TimeoutExpired as exc:
            self.fail(
                "walk_g1.py 运行超时（%.0f 秒）。\nstdout:\n%s\nstderr:\n%s" %
                (DURATION + 60, exc.stdout or "", exc.stderr or "")
            )

        if proc.returncode != 0:
            self.fail(
                "walk_g1.py 未正常走完（returncode=%s）。\n"
                "检查打包服务器是否加载了 Town10HD、AAMjManager 和 G1，"
                "且 G1 处于出生站姿。\nstdout:\n%s\nstderr:\n%s" %
                (proc.returncode, proc.stdout, proc.stderr)
            )

        start = re.search(
            r"start base: pos=\([+-]?[0-9.]+,\s*[+-]?[0-9.]+,\s*"
            r"([+-]?[0-9.]+)\)", proc.stdout
        )
        done = re.search(
            r"done: displacement=\(([+-]?[0-9.]+),\s*([+-]?[0-9.]+)\) m, "
            r"height=([0-9.]+) m", proc.stdout
        )
        if start is None or done is None:
            self.fail(
                "无法从 walk_g1.py 输出解析起始高度或最终结果。\n"
                "stdout:\n%s\nstderr:\n%s" % (proc.stdout, proc.stderr)
            )

        start_z = float(start.group(1))
        dx, dy, end_z = (float(value) for value in done.groups())
        print(
            "G1 walk: start_z=%.3f displacement=(%+.3f, %+.3f) m height=%.3f m" %
            (start_z, dx, dy, end_z)
        )

        self.assertGreater(
            start_z, MIN_HEIGHT,
            "G1 起点不在站立高度（start_z=%.3f）："
            "测试前需要重新启动打包服务器/重置地图，让 G1 回到出生站姿。" %
            start_z
        )
        self.assertGreater(
            end_z, MIN_HEIGHT,
            "G1 行走结束时已倒地（height=%.3f）：\nstdout:\n%s" %
            (end_z, proc.stdout)
        )
        self.assertGreater(
            dx, MIN_FORWARD,
            "G1 没有明显向前行走（dx=%+.3f m，要求 > %.1f m）：\nstdout:\n%s" %
            (dx, MIN_FORWARD, proc.stdout)
        )


if __name__ == "__main__":
    unittest.main()
