# Copyright (c) 2025 Computer Vision Center (CVC) at the Universitat Autonoma de
# Barcelona (UAB).
#
# This work is licensed under the terms of the MIT license.
# For a copy, see <https://opensource.org/licenses/MIT>.

import os
import subprocess
import sys

from . import SmokeTest

TRAJECTORY_DIR = os.path.abspath(os.path.join(
    os.path.dirname(__file__), "..", "..", "course", "trajectory_tracking"))
SCRIPT_TIMEOUT = 120


class TestCourseGetTrajectory(SmokeTest):
    def test_get_trajectory(self):
        print("TestCourseGetTrajectory.test_get_trajectory")
        script = os.path.join(TRAJECTORY_DIR, "get_trajectory.py")

        # get_trajectory.py 生成交通流后常驻循环，跑满超时被 kill 视为通过；
        # 提前退出则要求退出码为 0，否则把输出带进断言方便定位。
        proc = subprocess.Popen(
            [sys.executable, script, "--port", "3654"],
            cwd=TRAJECTORY_DIR,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT)
        try:
            output, _ = proc.communicate(timeout=SCRIPT_TIMEOUT)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.communicate()
            return
        self.assertEqual(
            proc.returncode, 0,
            output.decode(errors="replace")[-2000:] if output else "no output")
