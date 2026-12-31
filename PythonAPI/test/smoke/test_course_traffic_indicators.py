# Copyright (c) 2025 Computer Vision Center (CVC) at the Universitat Autonoma de
# Barcelona (UAB).
#
# This work is licensed under the terms of the MIT license.
# For a copy, see <https://opensource.org/licenses/MIT>.

import os
import subprocess
import sys

from . import SmokeTest

COURSE_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "course"))
SCRIPT_TIMEOUT = 90


class TestCourseTrafficIndicators(SmokeTest):
    def test_run(self):
        print("TestCourseTrafficIndicators.test_run")
        script = os.path.join(COURSE_DIR, "traffic_indicators.py")

        # traffic_indicators.py 是常驻循环，跑满超时被 kill 视为通过；
        # 提前退出则要求退出码为 0，否则把输出带进断言方便定位。
        proc = subprocess.Popen(
            [sys.executable, script, "--port",
             os.environ.get("CARLA_RPC_PORT", "3654")],
            cwd=COURSE_DIR,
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
