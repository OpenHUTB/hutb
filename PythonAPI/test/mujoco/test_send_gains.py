#!/usr/bin/env python3
"""send_gains.py 的离线单元测试。

被测脚本：PythonAPI/examples/mujoco/send_gains.py

运行方式：
    cd PythonAPI/test/mujoco && python3 -m unittest -v test_send_gains
    （或仓库根目录执行 make check.mujoco，会遍历各 Python 版本）

这些用例只验证纯逻辑（MJCF 关节名解析、空列表报错、--help 输出），
不需要启动 UE/CARLA 仿真，也不需要 libzmq / mujoco：
被测脚本把 libzmq 的加载推迟到了 main() 内部，所以 import 它是安全的。
"""

import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

# 本文件位于 PythonAPI/test/mujoco/，往上 3 层正好是仓库根目录。
REPO_ROOT = Path(__file__).resolve().parents[3]
# 被测脚本的绝对路径。examples/ 不是 Python 包，不能直接 import，只能按路径加载。
SCRIPT_PATH = REPO_ROOT / "PythonAPI" / "examples" / "mujoco" / "send_gains.py"


def load_module():
    """按文件路径导入被测脚本，返回模块对象。

    examples/mujoco/ 没有 __init__.py，脚本也不在 sys.path 上，所以用
    importlib.util 从路径加载。"urlab_send_gains" 只是模块名，起什么都不影响。
    """
    spec = importlib.util.spec_from_file_location("urlab_send_gains", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class SendGainsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # 模块只加载一次，所有用例共享，避免重复执行 import。
        cls.mod = load_module()

    def test_load_joint_names(self):
        """只提取 <actuator> 下 <motor> 条目的 joint 属性。

        非 motor 条目（如 <general tendon=...>）没有 joint 属性，必须跳过；
        提取顺序应与 XML 中的声明顺序一致。
        """
        xml = (
            "<mujoco><actuator>"
            "<motor joint='left_hip'/>"
            "<motor joint='right_hip'/>"
            "<general tendon='t'/>"
            "</actuator></mujoco>"
        )
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "model.xml"
            path.write_text(xml, encoding="utf-8")
            self.assertEqual(
                self.mod.load_joint_names(path), ["left_hip", "right_hip"]
            )

    def test_load_joint_names_empty_exits(self):
        """没有任何可控关节时，脚本应报错退出，而不是带着空列表继续。"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "model.xml"
            path.write_text("<mujoco><actuator/></mujoco>", encoding="utf-8")
            with self.assertRaises(SystemExit):
                self.mod.load_joint_names(path)

    def test_help_runs(self):
        """用子进程跑 --help，验证 CLI 能正常启动。

        sys.executable 保证用的是当前解释器：make check.mujoco 会遍历
        3.7~3.14，每个版本都能顺带验证脚本的语法和 argparse 兼容性。
        """
        result = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--help"],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--kp", result.stdout)
        self.assertIn("--match", result.stdout)


if __name__ == "__main__":
    unittest.main()
