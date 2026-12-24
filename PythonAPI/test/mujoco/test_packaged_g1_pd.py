#!/usr/bin/env python3
"""打包级 G1 自动 PD 回归测试。

由 Check.sh --mujoco 在打包后的 CarlaUE4 启动、默认
Town10 地图加载完成后运行：

    python -m unittest -v test_packaged_g1_pd

不依赖 carla Python 包，也不启动 UE；只通过 ZMQ 5555 观察 base_z，
不发送 set_gains，验证 G1 出生后由自动创建的 PD 控制器直接站稳。
"""

import re
import subprocess
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SEND_GAINS = REPO_ROOT / "PythonAPI" / "examples" / "mujoco" / "send_gains.py"


class TestPackagedG1PD(unittest.TestCase):
    def _observe(self, seconds):
        cmd = [
            sys.executable,
            str(SEND_GAINS),
            "--observe-only",
            "--duration", str(seconds),
            "--match", "g1",
        ]
        proc = subprocess.run(
            cmd, capture_output=True, text=True, timeout=seconds + 60
        )
        zs = [
            float(m.group(1))
            for m in re.finditer(r"base_z\s*=\s*([0-9.]+)", proc.stdout)
        ]
        if not zs:
            self.fail(
                "没有收到 G1 的 base_z 遥测。\n"
                "检查：\n"
                "  1. 打包服务器是否加载了测试地图，且 AAMjManager 已自动开始；\n"
                "  2. 5555/5556 端口是否被占用；\n"
                "  3. 地图里是否有 AAMjManager 和 G1。\n"
                f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"
            )
        return zs, proc

    def test_packaged_g1_pd_stands(self):
        # 不发送 set_gains：验证自动创建 PD 后的默认增益就能让 G1 从出生姿态站稳。
        zs, _ = self._observe(8)

        start_z = zs[0]
        end_z = sum(zs[-3:]) / len(zs[-3:])
        drop = start_z - end_z
        print(
            f"G1 base_z: start={start_z:.3f} end={end_z:.3f} drop={drop:.3f}"
        )

        # G1 站立时 pelvis 高度约 0.79~0.81 m，倒地后约 0.20 m。
        # 只判断 drop 会漏掉“测试开始前就已经倒地并躺平”的情况，必须同时看绝对高度。
        self.assertGreater(
            min(start_z, end_z), 0.55,
            f"G1 没有站在地面上（base_z 过低，已倒地/坍缩）："
            f"start={start_z:.3f}, end={end_z:.3f}, drop={drop:.3f}"
        )
        self.assertLess(
            drop, 0.15,
            f"G1 出生后没有站稳：start={start_z:.3f}, end={end_z:.3f}, "
            f"drop={drop:.3f}"
        )


if __name__ == "__main__":
    unittest.main()
