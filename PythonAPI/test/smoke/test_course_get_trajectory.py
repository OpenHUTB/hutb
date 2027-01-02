# Copyright (c) 2025 Computer Vision Center (CVC) at the Universitat Autonoma de
# Barcelona (UAB).
#
# This work is licensed under the terms of the MIT license.
# For a copy, see <https://opensource.org/licenses/MIT>.

import os
import subprocess
import sys
import time

from . import SmokeTest

TRAJECTORY_DIR = os.path.abspath(os.path.join(
    os.path.dirname(__file__), "..", "..", "course", "trajectory_tracking"))
SCRIPT_TIMEOUT = 120
# 与默认的 8000 错开：同一个 job 里前面的模拟器/TM 尚未完全释放 8000 时会
# 报 "trying to create rpc server for traffic manager ... bind error"。
TM_PORT = "8100"
MAX_ATTEMPTS = 2


class TestCourseGetTrajectory(SmokeTest):
    def test_get_trajectory(self):
        print("TestCourseGetTrajectory.test_get_trajectory")
        script = os.path.join(TRAJECTORY_DIR, "get_trajectory.py")

        # get_trajectory.py 生成交通流后常驻循环，跑满超时被 kill 视为通过；
        # 提前退出则要求退出码为 0，否则把输出带进断言方便定位。
        output_text = "no output"
        for attempt in range(MAX_ATTEMPTS):
            proc = subprocess.Popen(
                [sys.executable, script, "--port", "3654", "--tm-port", TM_PORT],
                cwd=TRAJECTORY_DIR,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT)
            try:
                output, _ = proc.communicate(timeout=SCRIPT_TIMEOUT)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.communicate()
                return
            output_text = output.decode(errors="replace")[-2000:] if output else "no output"
            if proc.returncode == 0:
                return
            # TM 端口被上一个模拟器占用属于环境抖动，等端口释放后重试一次
            if attempt + 1 < MAX_ATTEMPTS and "bind error" in output_text:
                print("traffic manager bind error, retrying...")
                time.sleep(10)
                continue
            break
        self.assertEqual(proc.returncode, 0, output_text)
