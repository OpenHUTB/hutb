#!/usr/bin/env python3
"""通过 ZMQ 让 URLab 里的 G1 人形机器人走起来。

控制链路与 send_gains.py 相同：URLab 插件把状态发布在 tcp://127.0.0.1:5555，
并在 tcp://127.0.0.1:5556 接收控制消息；tcp://127.0.0.1:5557 周期性地广播
执行器列表（actuator_list，用于发现关节名对应的执行器 ID）。

步态策略使用仓库自带的 AMO 策略（URLab_Bridge/RoboJuDo/assets/models/g1/amo/），
本脚本只依赖 torch / numpy / pyzmq，不需要安装 RoboJuDo 或启动完整的
URLab_Bridge 环境：

    pip install torch --index-url https://download.pytorch.org/whl/cpu
    pip install numpy pyzmq

用法：
    python3 PythonAPI/examples/mujoco/walk_g1.py
    python3 PythonAPI/examples/mujoco/walk_g1.py --duration 30
    python3 PythonAPI/examples/mujoco/walk_g1.py --vx 0.5 --vy 0 --turn 0
    python3 PythonAPI/examples/mujoco/walk_g1.py \
        --state-endpoint tcp://127.0.0.1:5655 \
        --control-endpoint tcp://127.0.0.1:5656 \
        --info-endpoint tcp://127.0.0.1:5657

默认端口可以用 URLAB_ZMQ_STATE_PORT / URLAB_ZMQ_CONTROL_PORT /
URLAB_ZMQ_INFO_PORT 环境变量覆盖（与插件使用的环境变量一致）。

说明：
- 打包版 G1 的网格没有 CPU 数据，碰撞体退化为轴对齐包围盒；实测在这种
  近似模型下 AMO 策略自带的关节增益（G1AmoDoF）比较容易失稳。本脚本统一
  发送 Kp=300 / Kv=5 的 PD 增益（与自动创建的 UMjPDController 默认值一致），
  并叠加航向与横向的位置反馈，在打包版和编辑器网格碰撞模型上都能稳定直行。
- 默认 --vx 0.8 是策略观察里的归一化前进指令（[-1, 1]）。打包版粗碰撞
  模型上实际速度约为 0.2 m/s，编辑器网格模型上约 0.3 m/s。
- 脚本会自动从 actuator_list 和状态流中识别 G1 的前缀（例如
  g1_29dof_rev_1_3）和关节/执行器映射，无需手动写死。
"""

import argparse
import json
import math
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
DEFAULT_MODEL_DIR = (REPO_ROOT / "Unreal" / "CarlaUE4" / "Plugins" /
                     "UnrealRoboticsLab" / "URLab_Bridge" / "RoboJuDo" /
                     "assets" / "models" / "g1" / "amo")


def endpoint_from_env(env_name, default_port):
    port = os.environ.get(env_name) or str(default_port)
    return "tcp://127.0.0.1:%s" % port


# ---------------------------------------------------------------------------
# MJCF / RoboJuDo 配置解析（纯逻辑，单元测试不需要 torch / numpy / zmq）
# ---------------------------------------------------------------------------

def load_joint_names(xml_path):
    """按 <actuator> 声明顺序读取 29 个执行器对应的关节名。"""
    root = ET.parse(xml_path).getroot()
    names = [child.attrib["joint"]
             for act in root.iter("actuator") for child in act
             if "joint" in child.attrib]
    if not names:
        sys.exit("No joint actuators found in %s" % xml_path)
    return names


def load_torque_limits(xml_path):
    """读取每个关节的 actuatorfrcrange，返回 {关节名: 力矩上限}。"""
    root = ET.parse(xml_path).getroot()
    limits = {}
    for joint in root.iter("joint"):
        name = joint.attrib.get("name")
        rng = joint.attrib.get("actuatorfrcrange")
        if not name or not rng:
            continue
        lo, hi = [float(v) for v in rng.split()]
        limits[name] = max(abs(lo), abs(hi))
    return limits


def split_amo_joints(all_joints):
    """把 29 自由度关节序列拆成 AMO 观察(23) / 动作(15) 的顺序。

    AMO 训练时没有手腕关节：去掉 6 个 wrist 关节后正好是 23 个观察关节，
    前 15 个（双腿 12 + 腰 3）是策略输出动作的关节。
    """
    obs_joints = [name for name in all_joints if "wrist" not in name]
    if len(obs_joints) != 23 or len(obs_joints[:15]) != 15:
        sys.exit("Unexpected joint set for AMO policy: %d obs joints (need 23)"
                 % len(obs_joints))
    return obs_joints, obs_joints[:15]


def command_remap(command, new_range, old_range=None):
    """与 RoboJuDo util_func.command_remap 相同的分段线性映射（带死区）。"""
    if old_range is None:
        old_range = [-1.0, 0.0, 1.0]
    old_min, old_mid, old_max = old_range
    new_min, new_mid, new_max = new_range
    if abs((command - old_mid) / (old_max - old_min)) < 0.02:
        return float(new_mid)
    if command < old_mid:
        scale = (new_mid - new_min) / (old_mid - old_min)
    else:
        scale = (new_max - new_mid) / (old_max - old_mid)
    return float(new_mid + (command - old_mid) * scale)


def quat_to_euler(quat):
    """xyzw 四元数 -> (roll, pitch, yaw)，与 RoboJuDo quatToEuler 一致。"""
    qx, qy, qz, qw = quat
    roll = math.atan2(2.0 * (qw * qx + qy * qz),
                      1.0 - 2.0 * (qx * qx + qy * qy))
    sinp = 2.0 * (qw * qy - qz * qx)
    if abs(sinp) >= 1.0:
        pitch = math.copysign(math.pi / 2.0, sinp)
    else:
        pitch = math.asin(sinp)
    yaw = math.atan2(2.0 * (qw * qz + qx * qy),
                     1.0 - 2.0 * (qy * qy + qz * qz))
    return [roll, pitch, yaw]


def quat_yaw(quat):
    x, y, z, w = quat
    return math.atan2(2.0 * (w * z + x * y), 1.0 - 2.0 * (y * y + z * z))


def align_quat_yaw(quat, yaw0):
    """去掉初始偏航：q_aligned = Rz(-yaw0) * q。输入输出均为 xyzw。"""
    x, y, z, w = quat
    ix, iy = 0.0, 0.0
    iz = -math.sin(yaw0 / 2.0)
    iw = math.cos(yaw0 / 2.0)
    return [
        iw * x + ix * w + iy * z - iz * y,
        iw * y - ix * z + iy * w + iz * x,
        iw * z + ix * y - iy * x + iz * w,
        iw * w - ix * x - iy * y - iz * z,
    ]


def align_xy(dx, dy, yaw0):
    """把位移 (dx, dy) 旋转到初始偏航坐标系：Rz(-yaw0) * [dx, dy]。"""
    c = math.cos(yaw0)
    s = math.sin(yaw0)
    return c * dx + s * dy, -s * dx + c * dy


# ---------------------------------------------------------------------------
# AMO 策略推理（对应 RoboJuDo robojudo/policy/amo_policy.py）
# ---------------------------------------------------------------------------

AMO_DEFAULT_POS = [
    -0.1, 0.0, 0.0, 0.3, -0.2, 0.0,
    -0.1, 0.0, 0.0, 0.3, -0.2, 0.0,
    0.0, 0.0, 0.0,
    0.5, 0.0, 0.2, 0.3,
    0.5, 0.0, -0.2, 0.3,
]
# [vel_y, ang_z, vel_x, height] 的映射，顺序与 G1AmoPolicyCfg.commands_map 一致。
AMO_COMMANDS_MAP = [
    [-1.0, 0.0, 1.0],
    [0.2, 0.0, -0.2],
    [0.8, 0.0, -0.8],
    [0.3, 0.75, 0.9],
]
AMO_FREQ = 50.0
AMO_CONTROL_DT = 1.0 / AMO_FREQ
AMO_ACTION_SCALE = 0.25
AMO_GAIT_FREQ = 1.3
AMO_HISTORY_LEN = 10
AMO_EXTRA_HISTORY_LEN = 25
AMO_N_PROPRIO = 93
AMO_N_DEMO_DOF = 8
AMO_OBS_DIM = 1043          # 93 prop + 17 demo + 3 priv + 10 * 93 history
AMO_EXTRA_HIST_DIM = 2325   # 25 * 93

# 统一的 PD 增益：打包版碰撞体退化为 AABB 时，AMO 自带增益容易失稳。
PD_KP = 300.0
PD_KV = 5.0


def _jit_load(torch, path, device):
    """兼容不同 torch 版本加载 TorchScript：新版移除了 torch.jit.load。"""
    load = getattr(torch.jit, "load", None)
    if load is None:
        from torch.jit import _serialization
        load = _serialization.load
    return load(str(path), map_location=device)


class AmoPolicy:
    """URLab/Unreal 下运行 G1 AMO 策略所需的最小推理实现。"""

    def __init__(self, model_dir, device="cpu"):
        import numpy as np
        import torch

        self.np = np
        self.torch = torch
        self.device = device

        # 模型前向很小，多线程在 CPU 高负载（同时跑 UE 仿真）时反而会拖慢到
        # 几十毫秒，破坏 50Hz 控制周期。
        try:
            torch.set_num_threads(1)
            torch.set_num_interop_threads(1)
        except RuntimeError:
            torch.set_num_threads(1)

        model_dir = Path(model_dir)
        policy_file = model_dir / "amo_jit.pt"
        adapter_file = model_dir / "adapter_jit.pt"
        norm_file = model_dir / "adapter_norm_stats.pt"
        for path in (policy_file, adapter_file, norm_file):
            if not path.is_file():
                sys.exit("AMO model file not found: %s" % path)

        self.model = _jit_load(torch, policy_file, device)
        self.model.eval()
        if device == "cpu":
            # AMO 的 jit 模型内部硬编码了 torch.device("cuda:0") 的 zeros，
            # 与 RoboJuDo AMOPolicy 一样在 CPU 上把它改写为 cpu。
            for node in self.model.graph.nodes():
                if node.kind() == "prim::Constant" and \
                        "value" in node.attributeNames():
                    value = node.output().toIValue()
                    if isinstance(value, torch.device):
                        node.removeAttribute("value")
                        node.s_("value", "cpu")

        self.adapter = _jit_load(torch, adapter_file, device)
        self.adapter.eval()
        try:
            stats = torch.load(str(norm_file), map_location=device,
                               weights_only=False)
        except TypeError:
            stats = torch.load(str(norm_file), map_location=device)
        self.input_mean = torch.as_tensor(
            stats["input_mean"], dtype=torch.float32, device=device)
        self.input_std = torch.as_tensor(
            stats["input_std"], dtype=torch.float32, device=device)
        self.output_mean = torch.as_tensor(
            stats["output_mean"], dtype=torch.float32, device=device)
        self.output_std = torch.as_tensor(
            stats["output_std"], dtype=torch.float32, device=device)

        self.default_dof_pos = np.asarray(AMO_DEFAULT_POS, dtype=np.float64)
        self.reset()

    def reset(self):
        np = self.np
        self.last_action = np.zeros(15, dtype=np.float32)
        self.proprio_history = [np.zeros(AMO_N_PROPRIO, dtype=np.float32)
                                for _ in range(AMO_HISTORY_LEN)]
        self.extra_history = [np.zeros(AMO_N_PROPRIO, dtype=np.float32)
                              for _ in range(AMO_EXTRA_HISTORY_LEN)]
        self.gait_cycle = np.array([0.25, 0.25], dtype=np.float64)
        self.cmd = np.zeros(8, dtype=np.float64)
        self.cmd[0:4] = [mapping[1] for mapping in AMO_COMMANDS_MAP]

    def warmup(self):
        """先跑一次空推理，避免第一帧才初始化 torch 导致控制晚发几十毫秒。"""
        np = self.np
        torch = self.torch
        zero_obs = np.zeros(AMO_OBS_DIM, dtype=np.float32)
        zero_hist = np.zeros(AMO_EXTRA_HIST_DIM, dtype=np.float32)
        with torch.no_grad():
            self.adapter(torch.zeros((1, 12), dtype=torch.float32,
                                     device=self.device))
            self.model(torch.from_numpy(zero_obs).unsqueeze(0).to(self.device),
                       torch.from_numpy(zero_hist).unsqueeze(0).to(self.device))
        self.reset()

    def set_command(self, left_x, left_y, right_x):
        """与 AMOPolicy._get_commands 的 JoystickCtrl 分支一致。"""
        self.cmd = self.np.zeros(8, dtype=self.np.float64)
        self.cmd[0:4] = [mapping[1] for mapping in AMO_COMMANDS_MAP]
        self.cmd[0] = command_remap(left_y, AMO_COMMANDS_MAP[0])
        self.cmd[1] = command_remap(right_x, AMO_COMMANDS_MAP[1])
        self.cmd[2] = command_remap(left_x, AMO_COMMANDS_MAP[2])

    def get_observation(self, dof_pos, dof_vel, base_quat, base_ang_vel):
        """构造 1043 维观察，步骤与 AMOPolicy.get_observation 一致。"""
        np = self.np
        torch = self.torch

        dof_pos = np.asarray(dof_pos, dtype=np.float64)
        dof_vel = np.asarray(dof_vel, dtype=np.float64)
        rpy = quat_to_euler(base_quat)

        in_place_stand = bool(np.all(np.abs(self.cmd[0:3]) < 0.1))
        dyaw = -self.cmd[1]
        dyaw = float(np.remainder(dyaw + math.pi, 2.0 * math.pi) - math.pi)
        gait_obs = np.sin(self.gait_cycle * 2.0 * math.pi)

        adapter_input = np.concatenate([self.cmd[3:7], dof_pos[15:]])
        adapter_input = torch.as_tensor(adapter_input, dtype=torch.float32,
                                        device=self.device).unsqueeze(0)
        adapter_input = ((adapter_input - self.input_mean) /
                         (self.input_std + 1e-8))
        with torch.no_grad():
            adapter_output = self.adapter(adapter_input)
            adapter_output = (adapter_output * self.output_std +
                              self.output_mean)
        adapter_output = adapter_output.cpu().numpy().squeeze()

        last_action_full = np.concatenate([
            self.last_action,
            (dof_pos - self.default_dof_pos)[-AMO_N_DEMO_DOF:] /
            AMO_ACTION_SCALE,
        ])
        obs_prop = np.concatenate([
            np.asarray(base_ang_vel, dtype=np.float64) * 0.25,
            rpy[:2],
            np.array([math.sin(dyaw), math.cos(dyaw)]),
            dof_pos - self.default_dof_pos,
            dof_vel * 0.05,
            last_action_full,
            gait_obs,
            adapter_output,
        ])
        obs_priv = np.zeros(3, dtype=np.float64)
        obs_hist = np.array(self.proprio_history).flatten()

        obs_demo = np.zeros(17, dtype=np.float64)
        obs_demo[:AMO_N_DEMO_DOF] = dof_pos[15:]
        obs_demo[AMO_N_DEMO_DOF] = self.cmd[0]
        obs_demo[AMO_N_DEMO_DOF + 1] = self.cmd[2]
        obs_demo[AMO_N_DEMO_DOF + 3] = self.cmd[4]
        obs_demo[AMO_N_DEMO_DOF + 4] = self.cmd[5]
        obs_demo[AMO_N_DEMO_DOF + 5] = self.cmd[6]
        obs_demo[AMO_N_DEMO_DOF + 6:AMO_N_DEMO_DOF + 9] = 0.75 + self.cmd[3]

        self.proprio_history.append(obs_prop.astype(np.float32))
        self.proprio_history.pop(0)
        self.extra_history.append(obs_prop.astype(np.float32))
        self.extra_history.pop(0)

        self.gait_cycle = np.remainder(
            self.gait_cycle + AMO_CONTROL_DT * AMO_GAIT_FREQ, 1.0)
        near_cycle = (abs(self.gait_cycle[0] - 0.25) < 0.05,
                      abs(self.gait_cycle[1] - 0.25) < 0.05)
        if in_place_stand and (near_cycle[0] or near_cycle[1]):
            self.gait_cycle = np.array([0.25, 0.25])
        if (not in_place_stand) and near_cycle[0] and near_cycle[1]:
            self.gait_cycle = np.array([0.25, 0.75])

        obs = np.concatenate([obs_prop, obs_demo, obs_priv, obs_hist])
        return obs.astype(np.float32)

    def get_action(self, obs):
        """用 AMO TorchScript 模型推理一帧动作。

        obs: get_observation() 产出的 1043 维观察向量（含历史）。
        返回: 15 维关节位置偏移（弧度），顺序为 12 腿 + 3 腰。
        """
        np = self.np
        torch = self.torch
        # 观察转成 [1, 1043] 的 float32 batch 张量，模型按 batch 输入。
        obs_tensor = torch.from_numpy(np.asarray(obs)).float().unsqueeze(0)
        obs_tensor = obs_tensor.to(self.device)
        # 额外历史 [1, 25 * 93 = 2325]；get_observation 已把当前帧追加进
        # self.extra_history，所以这里包含最新一帧。
        extra_hist = np.array(self.extra_history).flatten().copy()
        extra_tensor = torch.from_numpy(
            extra_hist.astype(np.float32)).unsqueeze(0).to(self.device)
        # 只做前向推理，不求梯度；输出形状 [1, 15]，squeeze 成 (15,)。
        with torch.no_grad():
            raw_action = self.model(obs_tensor, extra_tensor)
            raw_action = raw_action.cpu().numpy().squeeze()
        # 限幅防止异常输出；保存的是未缩放的 raw_action，供下一帧
        # get_observation 里的 last_action_full 使用。
        raw_action = np.clip(raw_action, -40.0, 40.0)
        self.last_action = raw_action.astype(np.float32).copy()
        # 按 0.25 缩放后作为关节目标偏移，调用方会把它加到
        # AMO_DEFAULT_POS[:15] 上再发给 PD 控制器。
        return raw_action * AMO_ACTION_SCALE


# ---------------------------------------------------------------------------
# ZMQ 控制循环
# ---------------------------------------------------------------------------

def _clamp(value, lo, hi):
    return lo if value < lo else hi if value > hi else value


def main():
    default_state = endpoint_from_env("URLAB_ZMQ_STATE_PORT", 5555)
    default_control = endpoint_from_env("URLAB_ZMQ_CONTROL_PORT", 5556)
    default_info = endpoint_from_env("URLAB_ZMQ_INFO_PORT", 5557)

    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--vx", type=float, default=0.8,
                    help="前进指令，范围 [-1, 1]（默认 0.8）")
    ap.add_argument("--vy", type=float, default=0.0,
                    help="横向指令，范围 [-1, 1]（默认 0）")
    ap.add_argument("--turn", type=float, default=0.0,
                    help="转向指令，范围 [-1, 1]（默认 0）")
    ap.add_argument("--steer-kp", type=float, default=10.0,
                    help="偏航保持反馈增益，乘到 yaw 偏差上（默认 10；0 关闭）")
    ap.add_argument("--lateral-kp", type=float, default=3.0,
                    help="横向位置保持反馈增益，乘到横向偏差上（默认 3；0 关闭）")
    ap.add_argument("--duration", type=float, default=0.0,
                    help="运行秒数；0 表示一直走到 Ctrl+C（默认 0）")
    ap.add_argument("--settle", type=float, default=0.5,
                    help="等待机身静止的秒数（默认 0.5）")
    ap.add_argument("--blend", type=float, default=1.0,
                    help="从当前姿态过渡到策略姿态的秒数（默认 1.0）")
    ap.add_argument("--fall-z", type=float, default=0.35,
                    help="机身高度低于该值时判定为摔倒并退出（默认 0.35 m）")
    ap.add_argument("--match", default="g1_29dof",
                    help="用来匹配关节体前缀的子串（默认 g1_29dof）")
    ap.add_argument("--xml", type=Path, default=DEFAULT_XML,
                    help="读取关节名和力矩上限的 MJCF（默认：自带的 G1 模型）")
    ap.add_argument("--model-dir", type=Path, default=DEFAULT_MODEL_DIR,
                    help="AMO 模型目录（默认：自带的 g1/amo 资产目录）")
    ap.add_argument("--device", default="cpu", choices=["cpu"],
                    help="推理设备（默认 cpu）")
    ap.add_argument("--state-endpoint", default=default_state)
    ap.add_argument("--control-endpoint", default=default_control)
    ap.add_argument("--info-endpoint", default=default_info)
    ap.add_argument("--timeout", type=float, default=10.0,
                    help="等待 actuator_list / 状态流的超时秒数（默认 10）")
    args = ap.parse_args()

    all_joints = load_joint_names(args.xml)
    if len(all_joints) != 29:
        sys.exit("Expected 29 G1 joints, got %d" % len(all_joints))
    torque_limits = load_torque_limits(args.xml)
    obs_joints, action_joints = split_amo_joints(all_joints)
    all_index = {name: i for i, name in enumerate(all_joints)}
    obs_idx = [all_index[name] for name in obs_joints]
    action_idx = [all_index[name] for name in action_joints]

    default_target = [0.0] * len(all_joints)
    for i, name in enumerate(obs_joints):
        default_target[all_index[name]] = AMO_DEFAULT_POS[i]

    # 必须在 torch 导入前设置，避免 OpenMP 线程抢占 CPU。
    os.environ.setdefault("OMP_NUM_THREADS", "1")
    try:
        import numpy as np
        import torch  # noqa: F401  (AmoPolicy 内部也会用到)
        import zmq
    except ImportError as exc:
        sys.exit("Missing Python package: %s\n"
                 "Install with:\n"
                 "  pip install torch --index-url "
                 "https://download.pytorch.org/whl/cpu\n"
                 "  pip install numpy pyzmq" % exc)

    policy = AmoPolicy(args.model_dir, device=args.device)
    policy.warmup()

    ctx = zmq.Context()
    info = ctx.socket(zmq.SUB)
    # 创建 SUB socket，连接 args.info_endpoint（默认 5557，
    # 可用参数或 URLAB_ZMQ_INFO_PORT 覆盖），订阅所有消息；
    info.connect(args.info_endpoint)
    info.setsockopt_string(zmq.SUBSCRIBE, "")
    info.setsockopt(zmq.RCVTIMEO, 500)

    prefix = None
    # 循环收 JSON，筛 type == "actuator_list"、robot 包含 
    # --match（默认 g1_29dof），取出 robot 前缀，并把 names 
    # 去掉前缀后与 ids 组成 name_to_id；
    name_to_id = {}
    start = time.monotonic()
    while time.monotonic() - start < args.timeout and not name_to_id:
        try:
            message = info.recv_string()
        except zmq.Again:
            continue
        try:
            data = json.loads(message)
        except ValueError:
            continue
        if data.get("type") != "actuator_list":
            continue
        robot = data.get("robot", "")
        if args.match not in robot:
            continue
        prefix = robot
        names = data.get("names", [])
        ids = data.get("ids", [])
        for name, actuator_id in zip(names, ids):
            # 超时或缺少任意关节则退出。
            short = name[len(prefix) + 1:] if name.startswith(prefix + "_") \
                else name
            name_to_id[short] = int(actuator_id)
        break
    info.close()
    if not name_to_id:
        sys.exit("No actuator_list matching '%s' on %s (timeout %.1fs)" %
                 (args.match, args.info_endpoint, args.timeout))
    missing = [name for name in all_joints if name not in name_to_id]
    if missing:
        sys.exit("Actuator list for '%s' is missing joints: %s" %
                 (prefix, ", ".join(missing)))
    print("articulation: %s (%d actuators)" % (prefix, len(name_to_id)))

    sub = ctx.socket(zmq.SUB)
    sub.connect(args.state_endpoint)
    sub.setsockopt_string(zmq.SUBSCRIBE, prefix + "/")
    sub.setsockopt(zmq.RCVTIMEO, 0)

    pub = ctx.socket(zmq.PUB)
    pub.connect(args.control_endpoint)
    time.sleep(0.2)

    # 与 auto PD 默认值一致的均匀增益。
    gains = {}
    for name in all_joints:
        gains[name] = {
            "kp": PD_KP,
            "kv": PD_KV,
            "torque_limit": float(torque_limits.get(name, 200.0)),
        }
    gains_payload = json.dumps(gains).encode()
    for _ in range(5):
        # 连发 5 次，topic 是 prefix + "/set_gains "（注意末尾空格），间隔 20ms。
        pub.send_string(prefix + "/set_gains ", zmq.SNDMORE)
        pub.send(gains_payload)
        time.sleep(0.02)

    jpos = {}
    jvel = {}
    seen = set()
    base = [None]

    def drain():
        # 读取所有 SUB 消息，更新 jpos / jvel / base / seen。
        while True:
            try:
                topic = sub.recv_string(zmq.NOBLOCK)
                payload = sub.recv(zmq.NOBLOCK)
            except zmq.Again:
                break
            if "/joint/" in topic and len(payload) == 16:
                name = topic.split("/joint/", 1)[1]
                if name in all_index:
                    _jid, pos, vel, _acc = struct.unpack("<Ifff", payload)
                    jpos[name] = pos
                    jvel[name] = vel
                    seen.add(name)
            elif "/base_state/" in topic and len(payload) == 52:
                base[0] = struct.unpack("<13f", payload)

    start = time.monotonic()
    while time.monotonic() - start < args.timeout:
        drain()
        if base[0] is not None and len(seen) == len(all_joints):
            break
        time.sleep(0.01)
    if base[0] is None or len(seen) < len(all_joints):
        sub.close()
        pub.close()
        ctx.term()
        sys.exit("Timed out waiting for G1 state on %s (%d/%d joints)" %
                 (args.state_endpoint, len(seen), len(all_joints)))

    settle_start = time.monotonic()
    while time.monotonic() - settle_start < args.settle:
        drain()
        time.sleep(0.01)

    pos0 = np.array(base[0][:3], dtype=np.float64)
    quat0 = np.array(base[0][3:7], dtype=np.float64)
    yaw0 = quat_yaw(quat0)
    init_qpos = np.array([jpos[name] for name in all_joints], dtype=np.float64)
    print("start base: pos=(%.3f, %.3f, %.3f) yaw=%.3f rad" %
          (pos0[0], pos0[1], pos0[2], yaw0))

    actuator_ids = [name_to_id[name] for name in all_joints]
    control_topic = prefix + "/control "
    control_buf = bytearray(4 + 8 * len(all_joints))
    struct.pack_into("<i", control_buf, 0, len(all_joints))

    def send_target(target_values):
        for j, actuator_id in enumerate(actuator_ids):
            struct.pack_into("<if", control_buf, 4 + 8 * j,
                             actuator_id, float(target_values[j]))
        pub.send_string(control_topic, zmq.SNDMORE)
        pub.send(control_buf)

    hold_target = np.array(default_target, dtype=np.float64)
    last_target = init_qpos.copy()
    policy.reset()
    dt = AMO_CONTROL_DT
    fall_z = args.fall_z
    exit_code = 0
    next_tick = time.monotonic()
    log_time = -1.0
    t_start = time.monotonic()

    try:
        while True:
            now = time.monotonic()
            elapsed = now - t_start
            if args.duration > 0 and elapsed >= args.duration:
                break
            drain()
            if base[0] is None:
                time.sleep(0.001)
                continue

            dof_pos = np.array([jpos[name] for name in obs_joints],
                               dtype=np.float64)
            dof_vel = np.array([jvel[name] for name in obs_joints],
                               dtype=np.float64)
            quat_raw = base[0][3:7]
            ang_vel = base[0][10:13]
            quat_aligned = align_quat_yaw(quat_raw, yaw0)
            rpy = quat_to_euler(quat_aligned)
            dx, dy, dz = base[0][0] - pos0[0], base[0][1] - pos0[1], \
                base[0][2] - pos0[2]
            dx_al, dy_al = align_xy(dx, dy, yaw0)

            # 给出速度指令，并叠加航向与横向位置反馈，得到最终的左右摇杆输入。
            rx = _clamp(args.turn + args.steer_kp * rpy[2], -1.0, 1.0)
            lx = _clamp(args.vy + args.lateral_kp * dy_al, -1.0, 1.0)
            policy.set_command(lx, args.vx, rx)
            obs = policy.get_observation(dof_pos, dof_vel, quat_aligned,
                                         ang_vel)
            action = policy.get_action(obs)

            target = np.array(default_target, dtype=np.float64)
            target[action_idx] = \
                np.asarray(AMO_DEFAULT_POS[:15], dtype=np.float64) + action
            if args.blend > 0.0 and elapsed < args.blend:
                alpha = elapsed / args.blend
                target = (1.0 - alpha) * init_qpos + alpha * target
            last_target = target
            send_target(target)

            if elapsed - log_time >= 0.5:
                log_time = elapsed
                print("t=%4.1f pos=(%+.3f,%+.3f,%+.3f) z=%.3f "
                      "rpy=(%+.2f,%+.2f,%+.2f) vx=%+.2f" %
                      (elapsed, dx_al, dy_al, dz, base[0][2],
                       rpy[0], rpy[1], rpy[2], base[0][7]))
            if base[0][2] < fall_z:
                print("G1 fell (base z=%.3f < %.3f); stop." %
                      (base[0][2], fall_z))
                exit_code = 1
                break

            next_tick += dt
            sleep_time = next_tick - time.monotonic()
            if sleep_time > 0:
                time.sleep(sleep_time)
            else:
                next_tick = time.monotonic()
    except KeyboardInterrupt:
        print("\ninterrupted")

    if exit_code == 0 and base[0] is not None:
        # 退出前把目标平滑放回 AMO 默认站姿，避免停在迈步姿态随后倒下。
        stop_start = time.monotonic()
        try:
            while time.monotonic() - stop_start < 0.8:
                drain()
                alpha = min(1.0, (time.monotonic() - stop_start) / 0.4)
                send_target((1.0 - alpha) * last_target + alpha * hold_target)
                time.sleep(AMO_CONTROL_DT)
        except KeyboardInterrupt:
            pass

    dx, dy, _ = (base[0][0] - pos0[0], base[0][1] - pos0[1],
                 base[0][2] - pos0[2])
    dx_al, dy_al = align_xy(dx, dy, yaw0)
    print("done: displacement=(%+.3f, %+.3f) m, height=%.3f m" %
          (dx_al, dy_al, base[0][2]))
    sub.close()
    pub.close()
    ctx.term()
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
