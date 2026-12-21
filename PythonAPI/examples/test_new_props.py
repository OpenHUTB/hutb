#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
HUTB 新增 33 种道具（static.prop.*）独立测试脚本 —— 不依赖 mcp，只用 carla PythonAPI。

用途：
  1. 检查 33 个新道具蓝图是否已在 CARLA 蓝图库中注册（world.get_blueprint_library().find）。
  2. 逐个尝试 spawn，记录成功/失败、异常文本、包围盒尺寸（判断网格是否真的加载）。
  3. 对照组：生成若干内置旧道具，判断是「只有新道具失败」还是「所有 static.prop 都失败」。
  4. 网格回退探测：用 static.prop.mesh + mesh_path 直接加载同一路径的 UStaticMesh，
     判断失败是否因为打包版本里缺少该网格资产（LoadObject 失败）。
  5. 可选 --install-dir：直接检查打包安装目录里的 Default.Package.json / Paks / 日志。

  （本脚本位于 PythonAPI/examples/test_new_props.py，对应 Content 仓库
   Carla/Config/Default.Package.json 中的 33 个自定义静态道具。）

用法（先启动 HUTB 服务端，再运行；在仓库根目录执行）：
  python PythonAPI/examples/test_new_props.py
  python PythonAPI/examples/test_new_props.py --host 127.0.0.1 --port 2000
  python PythonAPI/examples/test_new_props.py --install-dir "D:\\hutb\\UE4Carla\\0.9.16"   # 可省略
  python PythonAPI/examples/test_new_props.py --only static.prop.dog                       # 只测名字含该子串的

打包版（setup.bat -p 后）预期：33 个定义存在且全部生成成功、包围盒非 0；
若出现 "Unknown error while trying to spawn actor"，请检查
Unreal/CarlaUE4/Config/DefaultGame.ini 中的 +DirectoriesToAlwaysCook=(Path="/Game/Carla/Static/Props")。

退出码：0 = 33 个新道具全部生成成功；1 = 有失败；2 = 连接/环境错误。
"""

import argparse
import glob
import io
import json
import os
import sys

try:
    sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="replace",
                                  line_buffering=True)
    sys.stderr = io.TextIOWrapper(sys.stderr.buffer, encoding="utf-8", errors="replace",
                                  line_buffering=True)
except Exception:
    pass

try:
    import carla
except Exception as exc:  # noqa: BLE001
    print("[FATAL] 无法 import carla: {}".format(exc))
    print("        请在能 import carla 的 Python 环境运行（与 demo_props.py 相同环境）。")
    sys.exit(2)

# ---------------------------------------------------------------------------
# 33 个新道具（来自 Content 仓库 Carla/Config/Default.Package.json，
# 蓝图 ID = "static.prop." + name.lower()，由 MakePropDefinition/FillIdAndTags 生成）
# ---------------------------------------------------------------------------
NEW_PROPS = [
    ("static.prop.baby_model_tangxia", "/Game/Carla/Static/Props/baby/SM_Model_tangxia.SM_Model_tangxia"),
    ("static.prop.baby_model_zhanli", "/Game/Carla/Static/Props/baby/SM_Model_zhanli.SM_Model_zhanli"),
    ("static.prop.baby_model_zuozi", "/Game/Carla/Static/Props/baby/SM_Model_zuozi.SM_Model_zuozi"),
    ("static.prop.cargo_tricycle_vehicle_lahuosanlun", "/Game/Carla/Static/Props/cargo_tricycle/SM_vehicle_lahuosanlun.SM_vehicle_lahuosanlun"),
    ("static.prop.cat_model_catlying", "/Game/Carla/Static/Props/cat/SM_Model_CatLying.SM_Model_CatLying"),
    ("static.prop.cat_model_catstand", "/Game/Carla/Static/Props/cat/SM_Model_CatStand.SM_Model_CatStand"),
    ("static.prop.cement_mixer_vehicle_shuiniguanche", "/Game/Carla/Static/Props/cement_mixer/SM_vehicle_shuiniguanche.SM_vehicle_shuiniguanche"),
    ("static.prop.chicken_model_chickenlying", "/Game/Carla/Static/Props/chicken/SM_Model_ChickenLying.SM_Model_ChickenLying"),
    ("static.prop.chicken_model_chickenstand", "/Game/Carla/Static/Props/chicken/SM_Model_ChickenStand.SM_Model_ChickenStand"),
    ("static.prop.courier_tricycle_vehicle_kuaidisanlun", "/Game/Carla/Static/Props/courier_tricycle/SM_vehicle_kuaidisanlun.SM_vehicle_kuaidisanlun"),
    ("static.prop.cow_model_cowlying", "/Game/Carla/Static/Props/cow/SM_Model_CowLying.SM_Model_CowLying"),
    ("static.prop.cow_model_cowstand", "/Game/Carla/Static/Props/cow/SM_Model_CowStand.SM_Model_CowStand"),
    ("static.prop.crane_vehicle__qizhongji", "/Game/Carla/Static/Props/crane/SM_vehicle__qizhongji.SM_vehicle__qizhongji"),
    ("static.prop.delivery_vehicle_3d66_com_jci54550650959", "/Game/Carla/Static/Props/delivery_vehicle/SM_3d66_com_JCI54550650959.SM_3d66_com_JCI54550650959"),
    ("static.prop.delivery_vehicle_vehicle_zidongpeisongwuliuche", "/Game/Carla/Static/Props/delivery_vehicle/SM_vehicle_zidongpeisongwuliuche.SM_vehicle_zidongpeisongwuliuche"),
    ("static.prop.dog_model_doglying", "/Game/Carla/Static/Props/dog/SM_Model_DogLying.SM_Model_DogLying"),
    ("static.prop.dog_model_dogstand", "/Game/Carla/Static/Props/dog/SM_Model_DogStand.SM_Model_DogStand"),
    ("static.prop.engineering_truck_vehicle_gongchengche", "/Game/Carla/Static/Props/engineering_truck/SM_vehicle_gongchengche.SM_vehicle_gongchengche"),
    ("static.prop.garbage_truck_vehicle_lajiqingyunche", "/Game/Carla/Static/Props/garbage_truck/SM_vehicle_lajiqingyunche.SM_vehicle_lajiqingyunche"),
    ("static.prop.harvester_vehicle_shougeji", "/Game/Carla/Static/Props/harvester/SM_vehicle_shougeji.SM_vehicle_shougeji"),
    ("static.prop.long_cargo_truck_vehicle_lachaochanghuowu", "/Game/Carla/Static/Props/long_cargo_truck/SM_vehicle_lachaochanghuowu.SM_vehicle_lachaochanghuowu"),
    ("static.prop.pig_model_piglying", "/Game/Carla/Static/Props/pig/SM_Model_PigLying.SM_Model_PigLying"),
    ("static.prop.pig_model_pigstand", "/Game/Carla/Static/Props/pig/SM_Model_PigStand.SM_Model_PigStand"),
    ("static.prop.road_sweeper_vehicle__lumianqingsaoche", "/Game/Carla/Static/Props/road_sweeper/SM_vehicle__lumianqingsaoche.SM_vehicle__lumianqingsaoche"),
    ("static.prop.sheep_model_sheeplying", "/Game/Carla/Static/Props/sheep/SM_Model_SheepLying.SM_Model_SheepLying"),
    ("static.prop.sheep_model_sheepstand", "/Game/Carla/Static/Props/sheep/SM_Model_SheepStand.SM_Model_SheepStand"),
    ("static.prop.sprinkler_truck_vehicle_sashuiche", "/Game/Carla/Static/Props/sprinkler_truck/SM_vehicle_sashuiche.SM_vehicle_sashuiche"),
    ("static.prop.tree_truck_vehicle_lashuhuoche", "/Game/Carla/Static/Props/tree_truck/SM_vehicle_lashuhuoche.SM_vehicle_lashuhuoche"),
    ("static.prop.tricycle_overturned_cefansanlunche", "/Game/Carla/Static/Props/tricycle_overturned/SM_cefansanlunche.SM_cefansanlunche"),
    ("static.prop.tricycle_raincoat_vehicle_chuanyuyijiashiyuan", "/Game/Carla/Static/Props/tricycle_raincoat/SM_vehicle_chuanyuyijiashiyuan.SM_vehicle_chuanyuyijiashiyuan"),
    ("static.prop.tricycle_sanlunche", "/Game/Carla/Static/Props/tricycle/SM_sanlunche.SM_sanlunche"),
    ("static.prop.tricycle_umbrella_vehicle_sanlunchedayusanjiashiyuan", "/Game/Carla/Static/Props/tricycle_umbrella/SM_vehicle_sanlunchedayusanjiashiyuan.SM_vehicle_sanlunchedayusanjiashiyuan"),
    ("static.prop.wide_cargo_truck_vehicle_lachaokuanhuowu", "/Game/Carla/Static/Props/wide_cargo_truck/SM_vehicle_lachaokuanhuowu.SM_vehicle_lachaokuanhuowu"),
]

NEW_IDS = set(p[0] for p in NEW_PROPS)

# 旧道具 id -> 网格路径（用于网格回退探测时做对照；取内置 Default.Package.json 中的条目）
KNOWN_OLD_PATHS = {
    "static.prop.atm": "/Game/Carla/Static/Static/SM_Atm.SM_Atm",
    "static.prop.barrel": "/Game/Carla/Static/Dynamic/Trash/SM_Barrel.SM_Barrel",
    "static.prop.barbeque": "/Game/Carla/Static/Dynamic/Garden/SM_Barbecue.SM_Barbecue",
    "static.prop.bench01": "/Game/Carla/Static/Static/SM_Bench01.SM_Bench01",
}


def bbox_size(actor):
    """返回 actor 包围盒尺寸 (x, y, z)，单位米；取不到返回 (0, 0, 0)。"""
    try:
        ext = actor.bounding_box.extent
        return (ext.x * 2.0, ext.y * 2.0, ext.z * 2.0)
    except Exception:  # noqa: BLE001
        return (0.0, 0.0, 0.0)


def fmt_size(size):
    return "{:.2f}x{:.2f}x{:.2f}m".format(size[0], size[1], size[2])


def find_blueprint(lib, blueprint_id):
    """返回 (blueprint, error_text)。"""
    try:
        bp = lib.find(blueprint_id)
    except Exception as exc:  # noqa: BLE001
        return None, "{}: {}".format(type(exc).__name__, exc)
    if bp is None:
        return None, "find() 返回 None"
    return bp, ""


def try_spawn(world, bp, tf):
    """先 try_spawn_actor，失败后再用 spawn_actor 捕获服务端异常文本。返回 (actor, err)。"""
    try:
        actor = world.try_spawn_actor(bp, tf)
    except Exception as exc:  # noqa: BLE001
        return None, "try_spawn_actor 异常 {}: {}".format(type(exc).__name__, exc)
    if actor is not None:
        return actor, ""
    try:
        actor = world.spawn_actor(bp, tf)
        if actor is not None:
            return actor, ""
        return None, "spawn_actor 返回 None"
    except Exception as exc:  # noqa: BLE001
        return None, "{}: {}".format(type(exc).__name__, exc)


def spawn_with_candidates(world, bp, candidates, ref_tf=None):
    """
    依次在候选变换上尝试生成。
    candidates: [(transform, label), ...]
    返回 dict: {actor, label, err, tf}
    """
    ordered = list(candidates)
    if ref_tf is not None:
        ordered = [ref_tf] + [c for c in candidates if c[1] != ref_tf[1]]
    last_err = ""
    for tf, label in ordered:
        actor, err = try_spawn(world, bp, tf)
        if actor is not None:
            return {"actor": actor, "label": label, "err": "", "tf": tf}
        last_err = err or last_err
    return {"actor": None, "label": "", "err": last_err, "tf": None}


def destroy_quiet(actor):
    if actor is None:
        return
    try:
        actor.destroy()
    except Exception:  # noqa: BLE001
        pass


def test_mesh_fallback(lib, world, mesh_path, tf):
    """
    用内置 static.prop.mesh 蓝图 + mesh_path 属性直接生成。
    返回 dict: {ok, size, err}
    """
    try:
        bp = lib.find("static.prop.mesh")
    except Exception as exc:  # noqa: BLE001
        return {"ok": False, "size": (0.0, 0.0, 0.0), "err": "找不到 static.prop.mesh: {}".format(exc)}
    if bp is None:
        return {"ok": False, "size": (0.0, 0.0, 0.0), "err": "static.prop.mesh 不存在"}
    try:
        bp.set_attribute("mesh_path", mesh_path)
    except Exception as exc:  # noqa: BLE001
        return {"ok": False, "size": (0.0, 0.0, 0.0), "err": "set_attribute('mesh_path') 失败: {}".format(exc)}
    actor, err = try_spawn(world, bp, tf)
    if actor is None:
        return {"ok": False, "size": (0.0, 0.0, 0.0), "err": err}
    size = bbox_size(actor)
    destroy_quiet(actor)
    return {"ok": True, "size": size, "err": ""}


def collect_candidates(world, lift):
    """从地图 spawn_points 取最多 3 个点，每个点先原位置、再抬高 lift 米。"""
    candidates = []
    try:
        points = world.get_map().get_spawn_points()
    except Exception:  # noqa: BLE001
        points = []
    chosen = []
    if points:
        for i in (0, len(points) // 2, len(points) - 1):
            if 0 <= i < len(points) and points[i] not in chosen:
                chosen.append(points[i])
    if not chosen:
        chosen = [carla.Transform(carla.Location(0.0, 0.0, 2.0))]
    for idx, sp in enumerate(chosen):
        candidates.append((sp, "spawn_point[{}] 原位置".format(idx)))
        lifted = carla.Transform(
            carla.Location(sp.location.x, sp.location.y, sp.location.z + lift), sp.rotation)
        candidates.append((lifted, "spawn_point[{}] 抬高{:.1f}m".format(idx, lift)))
    return candidates


# ---------------------------------------------------------------------------
# 可选：检查打包安装目录
# ---------------------------------------------------------------------------
def _locate_carla_root(install_dir):
    """在 install_dir 下寻找含 Carla/Config 或 Content 的 CarlaUE4 根目录。"""
    probes = [
        install_dir,
        os.path.join(install_dir, "CarlaUE4"),
        os.path.join(install_dir, "WindowsNoEditor", "CarlaUE4"),
        os.path.join(install_dir, "WindowsNoEditor"),
    ]
    probes += glob.glob(os.path.join(install_dir, "*", "CarlaUE4"))
    probes += glob.glob(os.path.join(install_dir, "*", "*", "CarlaUE4"))
    for p in probes:
        if os.path.isdir(p) and (
                os.path.isdir(os.path.join(p, "Content")) or
                os.path.isdir(os.path.join(p, "Carla"))):
            return p
    return None


def check_install_dir(install_dir):
    print("\n---- 5) 打包安装目录检查: {} ----".format(install_dir))
    if not os.path.isdir(install_dir):
        print("[WARN] 目录不存在，跳过：{}".format(install_dir))
        return
    root = _locate_carla_root(install_dir)
    if root is None:
        print("[WARN] 未在 {} 下找到 CarlaUE4 安装根目录，跳过".format(install_dir))
        return
    print("[目录] CarlaUE4 根目录: {}".format(root))

    json_paths = []
    for rel in (os.path.join("Content", "Carla", "Config", "Default.Package.json"),
                os.path.join("Carla", "Config", "Default.Package.json")):
        p = os.path.join(root, rel)
        if os.path.isfile(p):
            json_paths.append(p)
    if not json_paths:
        print("[JSON] 未找到散文件 Default.Package.json（Carla/Config 可能未被 staged 为散文件）")
    for jp in json_paths:
        try:
            with open(jp, "r", encoding="utf-8") as f:
                data = json.load(f)
            names = set()
            for item in data.get("props", []):
                names.add("static.prop." + str(item.get("name", "")).lower())
            hit = len(names & NEW_IDS)
            print("[JSON] {}: props={}，命中新道具 {}/33".format(jp, len(names), hit))
            if hit < 33:
                print("       [提示] 打包版本里的 Default.Package.json 缺少 {} 条新道具定义（"
                      "说明打包用的 Content 不是更新后的版本）".format(33 - hit))
        except Exception as exc:  # noqa: BLE001
            print("[JSON] 解析失败 {}: {}".format(jp, exc))

    props_dir = os.path.join(root, "Content", "Carla", "Static", "Props")
    print("[文件] Content/Carla/Static/Props 目录 {} 存在={}（打包版里通常应为 False，内容在 pak 内）".format(
        props_dir, os.path.isdir(props_dir)))

    paks_dir = os.path.join(root, "Content", "Paks")
    if os.path.isdir(paks_dir):
        paks = []
        for f in os.listdir(paks_dir):
            fp = os.path.join(paks_dir, f)
            if os.path.isfile(fp):
                paks.append((f, os.path.getsize(fp)))
        if paks:
            print("[PAK] Content/Paks 文件：")
            for name, size in sorted(paks):
                print("      {:40s} {:>12,d} bytes".format(name, size))
        else:
            print("[PAK] Content/Paks 为空")
    else:
        print("[PAK] 没有 Content/Paks 目录（可能不是 pak 安装版）")

    log_path = os.path.join(root, "Saved", "Logs", "CarlaUE4.log")
    if os.path.isfile(log_path):
        try:
            with open(log_path, "r", encoding="utf-8", errors="replace") as f:
                lines = f.readlines()
            hits = [ln.rstrip() for ln in lines
                    if ("static.prop" in ln) or ("Failed to spawn actor" in ln)
                    or ("ActorSpawnResult" in ln)]
            print("[LOG] {}: 共 {} 行，相关行 {} 条，最后 8 条：".format(log_path, len(lines), len(hits)))
            for ln in hits[-8:]:
                print("      " + ln[:240])
        except Exception as exc:  # noqa: BLE001
            print("[LOG] 读取失败 {}: {}".format(log_path, exc))
    else:
        print("[LOG] 未找到 {}（启动服务端后才会生成）".format(log_path))


# ---------------------------------------------------------------------------
def main():
    parser = argparse.ArgumentParser(description="HUTB 新增 33 种道具独立测试脚本（不依赖 mcp）")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=2000)
    parser.add_argument("--timeout", type=float, default=10.0)
    parser.add_argument("--lift", type=float, default=1.0, help="失败后抬高重试的高度（米），默认 1.0")
    parser.add_argument("--only", default="", help="只测试 id 包含该子串的道具")
    parser.add_argument("--max-controls", type=int, default=6)
    parser.add_argument("--no-control", action="store_true", help="不测试对照组（旧道具）")
    parser.add_argument("--no-mesh-fallback", action="store_true", help="不做 static.prop.mesh 网格回退探测")
    parser.add_argument("--install-dir", default="", help="可选：打包版安装目录，用于检查 JSON/Paks/日志")
    args = parser.parse_args()

    print("=" * 78)
    print(" HUTB 新道具独立测试脚本 test_new_props.py（不通过 mcp，仅 carla PythonAPI）")
    print("=" * 78)

    # 连接
    print("[连接] {}:{} ...".format(args.host, args.port))
    try:
        client = carla.Client(args.host, args.port)
        client.set_timeout(args.timeout)
        world = client.get_world()
    except Exception as exc:  # noqa: BLE001
        print("[FATAL] 连接 CARLA 服务端失败: {}: {}".format(type(exc).__name__, exc))
        print("        请确认服务端已启动且端口正确。")
        return 2

    try:
        print("[连接] client={} server={}".format(client.get_client_version(), client.get_server_version()))
    except Exception:  # noqa: BLE001
        pass
    try:
        print("[世界] 地图={}  spawn_points={}".format(
            world.get_map().name, len(world.get_map().get_spawn_points())))
    except Exception as exc:  # noqa: BLE001
        print("[世界] 读取地图信息失败: {}".format(exc))

    lib = world.get_blueprint_library()
    try:
        all_props = lib.filter("static.prop.*")
        old_ids = sorted(set(bp.id for bp in all_props) - NEW_IDS)
    except Exception as exc:  # noqa: BLE001
        print("[WARN] filter('static.prop.*') 失败: {}".format(exc))
        all_props, old_ids = [], []
    print("[蓝图库] 库中 static.prop.* 共 {} 个（其中内置旧道具 {} 个）".format(
        len(all_props), len(old_ids)))

    targets = [(i, p) for (i, p) in NEW_PROPS if (not args.only) or (args.only.lower() in i.lower())]
    print("[计划] 本次测试 {} 个新道具".format(len(targets)))

    candidates = collect_candidates(world, args.lift)
    ref_tf = candidates[0]
    print("[候选点] {}".format("; ".join("{} @ ({:.1f},{:.1f},{:.1f})".format(
        lb, tf.location.x, tf.location.y, tf.location.z) for tf, lb in candidates[:4])))

    # ---- 1) 蓝图定义检查 ----
    print("\n---- 1) 蓝图定义检查 ----")
    blueprint_map = {}
    not_found = []
    for bid, _path in targets:
        bp, err = find_blueprint(lib, bid)
        if bp is None:
            not_found.append((bid, err))
            print("[FAIL] {:<62s} {}".format(bid, err))
        else:
            blueprint_map[bid] = bp
            print("[OK  ] {:<62s} id={}".format(bid, getattr(bp, "id", bid)))
    print("[小结] 定义存在 {}/{}，缺失 {}".format(len(blueprint_map), len(targets), len(not_found)))

    # ---- 2) 生成测试 ----
    print("\n---- 2) 生成测试（逐个 spawn -> 读包围盒 -> destroy）----")
    results = {}
    for bid, path in targets:
        bp = blueprint_map.get(bid)
        if bp is None:
            results[bid] = {"ok": False, "err": "蓝图定义不存在", "size": (0.0, 0.0, 0.0),
                            "label": "", "path": path}
            print("[SKIP] {:<62s} 蓝图定义不存在".format(bid))
            continue
        res = spawn_with_candidates(world, bp, candidates)
        if res["actor"] is not None:
            size = bbox_size(res["actor"])
            loc = res["actor"].get_location()
            destroy_quiet(res["actor"])
            results[bid] = {"ok": True, "err": "", "size": size, "label": res["label"], "path": path}
            flag = "OK  " if max(size) > 0.01 else "WARN"
            extra = "" if max(size) > 0.01 else "  <-- 生成成功但包围盒为 0，网格未加载"
            print("[{}] {:<62s} {} @ ({:.1f},{:.1f},{:.1f}) [{}]{}".format(
                flag, bid, fmt_size(size), loc.x, loc.y, loc.z, res["label"], extra))
        else:
            results[bid] = {"ok": False, "err": res["err"], "size": (0.0, 0.0, 0.0),
                            "label": "", "path": path}
            print("[FAIL] {:<62s} {}".format(bid, res["err"]))

    new_ok = [b for b, r in results.items() if r["ok"]]
    new_fail = [b for b, r in results.items() if not r["ok"]]
    print("[小结] 生成成功 {}/{}，失败 {}".format(len(new_ok), len(results), len(new_fail)))

    # ---- 3) 对照组：内置旧道具 ----
    control_results = []
    if not args.no_control and old_ids:
        print("\n---- 3) 对照组：内置旧道具（验证共性链路：蓝图工厂/生成点是否正常）----")
        preferred = [i for i in ("static.prop.atm", "static.prop.barrel", "static.prop.bench01") if i in old_ids]
        others = [i for i in old_ids if i not in preferred]
        control_ids = (preferred + others)[:args.max_controls]
        for cid in control_ids:
            bp, err = find_blueprint(lib, cid)
            if bp is None:
                print("[FAIL] {:<62s} {}".format(cid, err))
                control_results.append((cid, False, err))
                continue
            # 先在 ref_tf（与新道具相同的第一个候选点）试，再退到其它候选点
            res = spawn_with_candidates(world, bp, candidates, ref_tf=ref_tf)
            if res["actor"] is not None:
                size = bbox_size(res["actor"])
                destroy_quiet(res["actor"])
                control_results.append((cid, True, ""))
                print("[OK  ] {:<62s} {} [{}]".format(cid, fmt_size(size), res["label"]))
            else:
                control_results.append((cid, False, res["err"]))
                print("[FAIL] {:<62s} {}".format(cid, res["err"]))
        ok_n = sum(1 for _, ok, _ in control_results if ok)
        print("[小结] 对照组成功 {}/{}".format(ok_n, len(control_results)))
    elif not args.no_control:
        print("\n---- 3) 对照组：库中没有旧的 static.prop.* 可作对照 ----")

    # ---- 4) 网格回退探测 ----
    mesh_probe = {}
    if not args.no_mesh_fallback and (new_fail or not_found):
        print("\n---- 4) 网格回退探测：static.prop.mesh + mesh_path（验证网格资产是否在包内可加载）----")
        probe_tf = candidates[min(1, len(candidates) - 1)][0]  # 抬高后的点，避开碰撞干扰
        # 先探测一个已知旧网格做对照
        for cid, cpath in list(KNOWN_OLD_PATHS.items())[:2]:
            pr = test_mesh_fallback(lib, world, cpath, probe_tf)
            if pr["ok"]:
                loaded = max(pr["size"]) > 0.01
                print("[旧对照] {:<58s} {} 网格{}".format(cid, fmt_size(pr["size"]),
                                                     "已加载" if loaded else "为空(未加载)"))
            else:
                print("[旧对照] {:<58s} 探测失败: {}".format(cid, pr["err"]))
        for bid in (new_fail + [b for b, _ in not_found]):
            path = results.get(bid, {}).get("path") or dict(targets).get(bid, "")
            pr = test_mesh_fallback(lib, world, path, probe_tf)
            mesh_probe[bid] = pr
            if pr["ok"]:
                loaded = max(pr["size"]) > 0.01
                print("[{}] {:<62s} {} 网格{}".format(
                    "网格存在" if loaded else "网格缺失", bid, fmt_size(pr["size"]),
                    "已加载" if loaded else "为空(LoadObject 拿不到 UStaticMesh)"))
            else:
                print("[探测失败] {:<62s} {}".format(bid, pr["err"]))

    # 可选安装目录检查
    if args.install_dir:
        check_install_dir(args.install_dir)

    # ---- 汇总与结论 ----
    print("\n" + "=" * 78)
    print(" 汇总")
    print("=" * 78)
    print("新道具：定义存在 {}/{}；生成成功 {}/{}；失败 {}".format(
        len(blueprint_map), len(targets), len(new_ok), len(results), len(new_fail)))
    if new_fail:
        print("失败清单：")
        for bid in new_fail:
            print("  - {:<62s} {}".format(bid, results[bid]["err"]))
    if control_results:
        ok_n = sum(1 for _, ok, _ in control_results if ok)
        print("对照组（旧道具）：成功 {}/{}".format(ok_n, len(control_results)))
    if mesh_probe:
        missing_mesh = [b for b, pr in mesh_probe.items() if pr["ok"] and max(pr["size"]) <= 0.01]
        loaded_mesh = [b for b, pr in mesh_probe.items() if pr["ok"] and max(pr["size"]) > 0.01]
        print("网格回退探测：网格已加载 {} 个，网格缺失 {} 个".format(len(loaded_mesh), len(missing_mesh)))

    print("\n---- 自动诊断 ----")
    if not results or not new_fail and not not_found:
        print(">> 33 个新道具全部生成成功，且包围盒非 0，无需处理。")
    elif len(not_found) == len(targets):
        print(">> 所有新道具蓝图定义都不存在：打包版本加载的 Default.Package.json 里没有这 33 条，")
        print("   或打包版本 Content/Carla/Config 未随包（AlwaysStageAsUFS）落地。")
    elif new_fail and control_results:
        control_ok = sum(1 for _, ok, _ in control_results if ok)
        if control_ok > 0:
            missing_mesh = [b for b, pr in mesh_probe.items() if pr["ok"] and max(pr["size"]) <= 0.01]
            if missing_mesh:
                print(">> 内置旧道具可正常生成，新道具定义存在但 spawn 报 UnknownError，且网格回退探测显示")
                print("   新网格包围盒为 0（LoadObject 拿不到 UStaticMesh）。")
                print("   结论：新 33 个道具的 SM 网格/材质资产没有被 cook 进打包版本（pak 内不存在）。")
                print("   原因链：DefaultGame.ini 中 bCookAll=False 且 DirectoriesToAlwaysCook 不含")
                print("   /Game/Carla/Static/Props，新资产又没被任何已 cook 的地图引用 -> BuildCookRun 跳过它们；")
                print("   而 Carla/Config 通过 DirectoriesToAlwaysStageAsUFS 以散文件进包，所以")
                print("   Default.Package.json 生效、find() 成功，但 PropFactory 生成时取不到网格 -> 空 actor -> UnknownError。")
                print("   修复方向（确认后再改）：在 Unreal/CarlaUE4/Config/DefaultGame.ini 增加")
                print("   +DirectoriesToAlwaysCook=(Path=\"/Game/Carla/Static/Props\") 后重新 setup.bat -p。")
            else:
                print(">> 内置旧道具可生成，新道具失败；请看上面「网格回退探测」的具体结果：")
                print("   - 新网格已加载但道具仍失败：可能是 spawn 点碰撞（尝试加大 --lift）或 DefinitionsMap 键不匹配；")
                print("   - 网格缺失：资产未进包（见上面 cook 建议）。")
        else:
            print(">> 新道具和内置旧道具都生成失败：问题在公共链路，而不是新资产本身。")
            print("   可能：1) spawn 点碰撞（试 --lift 2.0 或 --lift 3.0）；")
            print("         2) PropFactory 蓝图未随包 cook 或 DefinitionsMap 为空；")
            print("         3) 请查看服务端日志（--install-dir 可带出日志相关行）。")
    elif new_fail:
        print(">> 部分新道具失败，请查看失败清单与网格回退探测结果。")

    print("=" * 78)
    all_ok = (len(results) == len(targets)) and (not new_fail) and (not not_found)
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
