#! /bin/bash
# CI 入口脚本（GitHub Actions 只调用这里，构建逻辑全部放在仓库中）
#
# 设计约束：
#   1) yml 里只保留调用，不写临时路径（${{ github.workspace }} 每次都不一样）；
#   2) 不写死用户名/绝对路径，引擎位置默认 $HOME/UnrealEngine_4.26；
#   3) 需要传给后续 step 的变量通过 $GITHUB_ENV 传递。
#
# 子命令：
#   fix-flags  20.04 job：抹掉 C# 里的 MSVC 参数 /wd4103 并清理 UBT 缓存
#   prepare    24.04 job：mono / clang 包装 / ld.lld，并导出 UE4_ROOT、LDSHARED 等
#   mode       24.04 job：判断 full / fast
#   clean      24.04 job：按 mode 清空或复用已有产物
#   setup      24.04 job：setup.sh + make setup
#   editor     24.04 job：编译 CarlaUE4Editor
#   content    24.04 job：full 全部通过后，把新拉的 Content 同步为缓存
#   package    24.04 job：Shipping 预构建 → 重编 Editor → 打包
#   check      24.04 job：跑 PythonAPI / smoke / vr / air 测试

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

source "$ROOT/Util/BuildTools/Ubuntu2404.sh"

set_env() {
  if [ -n "${GITHUB_ENV:-}" ]; then
    echo "$1=$2" >> "$GITHUB_ENV"
  else
    export "$1=$2"
  fi
}

# ---------------------------------------------------------------------------
# 20.04：/wd4103 是 MSVC 专用参数，clang 会把它当成 -w d4103，
# 这里直接从 .cs 源里抹掉（24.04 由 prepare 里的 clang 包装过滤，不动源码）
# ---------------------------------------------------------------------------
fix_flags() {
  : "${UE4_ROOT:?请先导出 UE4_ROOT}"

  echo "=== 正在抹除 C# 脚本中的 Windows 专属忽略警告参数 (/wd4103) ==="
  find "$UE4_ROOT/Engine/Source/Programs/UnrealBuildTool" -type f -name "*.cs" -exec sed -i 's#-wd4103##g' {} +
  find "$UE4_ROOT/Engine/Source/Programs/UnrealBuildTool" -type f -name "*.cs" -exec sed -i 's#/wd4103##g' {} +

  find "$ROOT" -type f -name "*.cs" -exec sed -i 's#-wd4103##g' {} +
  find "$ROOT" -type f -name "*.cs" -exec sed -i 's#/wd4103##g' {} +

  echo "=== 正在强制重新编译虚幻引擎构建工具 (UBT) ==="
  rm -f "$UE4_ROOT/Engine/Binaries/DotNET/UnrealBuildTool.exe"
  ( cd "$UE4_ROOT" && ./GenerateProjectFiles.sh )

  echo "=== 正在物理清空被污染的 Intermediate 缓存 ==="
  rm -rf "$UE4_ROOT/Engine/Intermediate/Build/Linux/B4D820EA"
  rm -rf "$ROOT/Unreal/CarlaUE4/Intermediate"
}

# ---------------------------------------------------------------------------
# 24.04：一次性环境准备（幂等）
# ---------------------------------------------------------------------------
prepare() {
  if [ "${HUTB_UBUNTU_2404}" != "1" ]; then
    echo "[prepare] 当前不是 Ubuntu 24.04，跳过工具链适配"
    return 0
  fi

  : "${UE4_ROOT:=$HOME/UnrealEngine_4.26}"
  export UE4_ROOT
  set_env UE4_ROOT "$UE4_ROOT"

  [ -x "${HUTB_UE4_BIN}/clang++" ] || {
    echo "找不到引擎 clang++：${HUTB_UE4_BIN}" >&2
    exit 1
  }

  # 1) mono：依赖库 > 引擎自带 > 系统
  local engine_mono="$UE4_ROOT/Engine/Binaries/ThirdParty/Mono/Linux"
  local mono_src=""
  local cand
  for cand in "$ROOT/Build/dependencies/prerequisites/mono" "$HOME/ci-assets/mono"; do
    if [ -x "$cand/bin/mono" ]; then mono_src="$cand"; break; fi
  done
  if [ -n "$mono_src" ]; then
    echo "[mono] 使用依赖库 mono：$mono_src"
    mkdir -p "$engine_mono"
    local d
    for d in bin etc lib x86_64-unknown-linux-gnu; do
      [ -d "$mono_src/$d" ] || continue
      mkdir -p "$engine_mono/$d"
      cp -a "$mono_src/$d/." "$engine_mono/$d/"
    done
    chmod +x "$engine_mono"/bin/* 2>/dev/null || true
    set_env UE_USE_SYSTEM_MONO 0
  elif [ -x "$engine_mono/bin/mono" ]; then
    echo "[mono] 使用引擎自带 mono"
    set_env UE_USE_SYSTEM_MONO 0
  else
    echo "::warning::依赖库与引擎都没有可用 mono，回落系统 mono"
    set_env UE_USE_SYSTEM_MONO 1
  fi

  # 2) clang / clang++ 包装：丢弃 MSVC 参数与新版 sysconfig 带进来的不兼容参数。
  #    UBT 通过 @rsp 传参，/wd4103 会粘在 -MF 参数尾部（...cpp.d/wd4103），
  #    所以既要过滤命令行参数，也要清洗响应文件。
  #    注意不要在这里加 -fuse-ld=lld：UBT 编译时带 -Werror，
  #    未链接的编译命令会因 "argument unused" 直接失败。
  local c real
  for c in clang clang++; do
    real="${HUTB_UE4_BIN}/${c}.real"
    if grep -q 'hutb-ci wrapper' "${HUTB_UE4_BIN}/${c}" 2>/dev/null; then
      echo "[wrap] ${c} 已是 CI 包装，跳过"
      continue
    fi
    [ -f "$real" ] || { cp -f "$(readlink -f "${HUTB_UE4_BIN}/${c}")" "$real"; chmod +x "$real"; }
    cat > "${HUTB_UE4_BIN}/${c}" <<EOF
#!/bin/bash
# hutb-ci wrapper
args=()
for a in "\$@"; do
  case "\$a" in
    -fstack-clash-protection) ;;
    -mno-omit-leaf-frame-pointer) ;;
    /wd4103|-wd4103) ;;
    -MF*/wd4103) args+=("\${a%/wd4103}") ;;
    @*)
      f="\${a#@}"
      if [ -f "\$f" ] && grep -q 'wd4103' "\$f"; then
        g="\${f}.hutbci"
        sed 's#/wd4103##g; s#-wd4103##g' "\$f" > "\$g"
        args+=("@\$g")
      else
        args+=("\$a")
      fi ;;
    *) args+=("\$a") ;;
  esac
done
exec -a "$c" "$real" "\${args[@]}"
EOF
    chmod +x "${HUTB_UE4_BIN}/${c}"
    echo "[wrap] ${c} 已替换为包装"
  done

  # 3) 引擎自带的 ld 换成它自带的 lld：README 意义上的旧 ld 读不了
  #    Ubuntu 24.04 glibc 的 .relr.dyn，换掉后所有用引擎 clang 的链接都走 lld
  if [ ! -e "${HUTB_UE4_BIN}/x86_64-unknown-linux-gnu-ld.bfd.real" ]; then
    cp -f "${HUTB_UE4_BIN}/x86_64-unknown-linux-gnu-ld" \
          "${HUTB_UE4_BIN}/x86_64-unknown-linux-gnu-ld.bfd.real" 2>/dev/null || true
    ln -sfn "${HUTB_UE4_BIN}/ld.lld" "${HUTB_UE4_BIN}/x86_64-unknown-linux-gnu-ld"
    echo "[ld] 引擎 ld -> ld.lld"
  else
    echo "[ld] 已是 ld.lld，跳过"
  fi

  # 4) Python wheel 使用的链接器（distutils 读 LDSHARED / LDCXXSHARED）
  set_env LDSHARED "${HUTB_UE4_BIN}/clang++ -shared -fuse-ld=lld"
  set_env LDCXXSHARED "${HUTB_UE4_BIN}/clang++ -shared -fuse-ld=lld"

  # 5) 弱网重试：低于 1KB/s 持续 30s 就中断重试，避免 curl 默认死等
  git config --global http.lowSpeedLimit 1000
  git config --global http.lowSpeedTime 30

  "${HUTB_UE4_BIN}/clang++" --version | head -1
}

# ---------------------------------------------------------------------------
# 24.04：判断 full / fast
# ---------------------------------------------------------------------------
mode() {
  local content_cache="${HUTB_CI_CONTENT:-$HOME/ci-assets/Content}"
  local req="${MODE_REQUEST:-auto}"
  local m

  if [ -n "$req" ] && [ "$req" != "auto" ]; then
    m="$req"
    echo "[mode] 手动指定：$m"
  elif [ -d Build/dependencies ] && [ -d Build/UE4Carla ] && [ -d "$content_cache/.git" ]; then
    m=fast
    echo "[mode] 已有 Build/dependencies + Build/UE4Carla 且 Content 缓存在 -> fast"
  else
    m=full
    echo "[mode] 缺少成功产物（需 Build/dependencies + Build/UE4Carla + Content 缓存）-> full"
  fi

  ls -d Build/dependencies Build/UE4Carla 2>/dev/null || true
  [ -d "$content_cache/.git" ] && echo "  Content 缓存在：$content_cache" || echo "  Content 缓存缺失：$content_cache"
  set_env MODE "$m"
}

# ---------------------------------------------------------------------------
# 24.04：按 mode 清空或复用
# ---------------------------------------------------------------------------
clean() {
  : "${MODE:?请先执行 CI.sh mode}"

  if [ "$MODE" = "full" ]; then
    echo "[full] 清空依赖、构建产物与地图资源，全部重建"
    rm -rf Build/dependencies Build/AirSim Build/LibCarla Build/UE4Carla
    rm -rf Build/*-source Build/*-src Build/*-install Build/*-install-server
    rm -rf Unreal/CarlaUE4/Intermediate
    # 插件目录是未跟踪产物，clean: false 下会残留旧的嵌套拷贝，一并清掉
    rm -rf Unreal/CarlaUE4/Plugins/AirSim
    rm -rf "$UE4_ROOT/Engine/Intermediate/Build/Linux/B4D820EA"
    # 只删软链，不动共享缓存本体；Content 由 downloadplugins 重新 clone
    rm -rf Unreal/CarlaUE4/Content
    echo "[full] Content 将由 downloadplugins 重新 clone"
  else
    echo "[fast] 复用已有依赖与构建产物"
    rm -rf Build/*-source Build/*-src 2>/dev/null || true
    local content_cache="${HUTB_CI_CONTENT:-$HOME/ci-assets/Content}"
    if [ -d "$content_cache/.git" ] && \
       [ "$(readlink -f Unreal/CarlaUE4/Content 2>/dev/null)" != "$content_cache" ]; then
      rm -rf Unreal/CarlaUE4/Content
      ln -sfn "$content_cache" Unreal/CarlaUE4/Content
      echo "Content -> $content_cache"
    fi
    # 复用共享缓存时 BuildUE4Plugins.sh 不要再对该目录执行 git pull
    set_env HUTB_CONTENT_CACHE 1
  fi
}

# ---------------------------------------------------------------------------
# 24.04：setup
# ---------------------------------------------------------------------------
setup() {
  : "${UE4_ROOT:?请先执行 CI.sh prepare}"
  # 24.04 不 source setEnv64.sh：里面写死的 UE4_ROOT 是 20.04 的机器
  git update-index --skip-worktree Unreal/CarlaUE4/CarlaUE4.uproject || true
  ./setup.sh 2>&1 | tee /tmp/ci_setup_sh.log
  make setup ARGS="--chrono" 2>&1 | tee /tmp/ci_setup.log

  # 自检：插件若被二次拷贝会多出 AirSim/AirSim/，编译期看不出来，
  # 但 cook 加载模块时必然失败，这里提前几秒钟暴露
  if [ -d Unreal/CarlaUE4/Plugins/AirSim/AirSim ]; then
    echo "::error::AirSim 插件目录嵌套：Unreal/CarlaUE4/Plugins/AirSim/AirSim"
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# 24.04：编译 CarlaUE4Editor
# ---------------------------------------------------------------------------
editor() {
  : "${UE4_ROOT:?请先执行 CI.sh prepare}"

  # 清掉引擎与工程的中间缓存；不删除 UnrealBuildTool.exe：
  # 这台引擎上 GenerateProjectFiles 的产物只落在 obj/ 下，
  # 不会回填 Binaries/DotNET，删除后 UBT 直接不可用。
  rm -rf "$UE4_ROOT/Engine/Intermediate/Build/Linux/B4D820EA"
  rm -rf "$ROOT/Unreal/CarlaUE4/Intermediate"
  if [ ! -f "$UE4_ROOT/Engine/Binaries/DotNET/UnrealBuildTool.exe" ]; then
    local ubt_obj="$UE4_ROOT/Engine/Source/Programs/UnrealBuildTool/obj/Development/UnrealBuildTool.exe"
    [ -f "$ubt_obj" ] && cp -f "$ubt_obj" "$UE4_ROOT/Engine/Binaries/DotNET/"
  fi

  # 依赖/工具链参数可能变过，删掉 cmake 缓存文件强制重新生成
  rm -rf Build/LibCarla Build/LibCppToolChain.cmake
  # 限制并行度：本机 56 核时全开编译峰值约 84G，会触发 OOM 把 make 杀掉，
  # 表现为"编译其实已完成但 job 失败"（Linux.mk: ... 已杀死 → exit 2）
  make CarlaUE4Editor ARGS="--chrono -j$(( $(nproc) / 3 ))" 2>&1 | tee /tmp/ci_editor.log

  # 自检：cook 阶段 UE4Editor 要真正 dlopen 该模块，缺失会直接导致
  # “Unable to load module 'AirSim'” → Cook failed（约 3 小时后才暴露）
  local airsim_so="Unreal/CarlaUE4/Plugins/AirSim/Binaries/Linux/libUE4Editor-AirSim.so"
  if [ ! -f "$airsim_so" ]; then
    echo "::error::缺少 $airsim_so，cook 必然失败"
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# 24.04：Content 缓存同步（仅 full 全部验证通过后执行）
# full 模式会把 Content 重新拉到工作区（downloadplugins / Update.sh）；
# 成功后把这份新 Content 换成缓存真身（$HOME/ci-assets/Content），
# 工作区改为软链。失败时缓存保持上次验证通过的版本，后续 fast 直接复用。
# ---------------------------------------------------------------------------
content() {
  local cache="${HUTB_CI_CONTENT:-$HOME/ci-assets/Content}"
  local work="Unreal/CarlaUE4/Content"

  case "${1:-}" in
    sync)
      [ -d "$work/.git" ] || {
        echo "::error::工作区 Content 不是完整克隆：$work" >&2
        exit 1
      }
      mkdir -p "$(dirname "$cache")"
      if [ "$(stat -c %d "$work")" = "$(stat -c %d "$(dirname "$cache")")" ]; then
        # 同一文件系统：用 rename 秒级切换，不额外拷贝 88G
        rm -rf "${cache}.prev"
        [ -d "$cache" ] && mv "$cache" "${cache}.prev" || true
        mv "$work" "$cache"
        ln -sfn "$cache" "$work"
        rm -rf "${cache}.prev"
        echo "[content] 缓存已更新：$cache（$(git -C "$cache" rev-parse --short HEAD)）"
      else
        rsync -a --delete "$work/" "$cache/"
        echo "[content] 已通过 rsync 同步到 $cache"
      fi
      ;;
    *)
      echo "用法：$0 content sync" >&2
      exit 2 ;;
  esac
}

# ---------------------------------------------------------------------------
# 24.04：打包
# Package.sh 内部带 -build，会按 Shipping 再编一次；若打包前没有 Shipping
# 产物，这次重链会改动 AirSim 模块的 Binaries 目录，导致紧随其后的 cook
# （-ue4exe=UE4Editor）找不到 libUE4Editor-AirSim.so 而失败。
# 所以先单独把 Shipping 编好，再重编 Editor 补齐编辑器版模块；
# 之后 Package.sh 里的 -build 判定已最新、增量空转，不再动模块目录。
# ---------------------------------------------------------------------------
package() {
  : "${UE4_ROOT:?请先执行 CI.sh prepare}"

  local airsim_dir="Unreal/CarlaUE4/Plugins/AirSim/Binaries/Linux"

  echo "[package] 1/3 预构建 Shipping（只 build，不 cook）"
  "$UE4_ROOT/Engine/Build/BatchFiles/RunUAT.sh" BuildCookRun \
    -project="$ROOT/Unreal/CarlaUE4/CarlaUE4.uproject" \
    -build -clientconfig=Shipping -platform=Linux -targetplatform=Linux \
    -skipcook -skipstage -skiparchive -nocompileeditor -nop4 -utf8output \
    2>&1 | tee /tmp/ci_package_prebuild.log

  echo "[package] 2/3 重编 Editor，恢复编辑器版模块"
  make CarlaUE4Editor ARGS="--chrono -j$(( $(nproc) / 3 ))" 2>&1 | tee /tmp/ci_reeditor.log

  [ -f "$airsim_dir/libUE4Editor-AirSim.so" ] || {
    echo "::error::打包前缺少 Editor 版 AirSim 模块：$airsim_dir/libUE4Editor-AirSim.so" >&2
    exit 1
  }

  echo "[package] 3/3 打包"
  if [ "${UPLOAD:-false}" = "true" ]; then
    taskset -c 0-5 make package ARGS="--chrono" 2>&1 | tee /tmp/ci_package.log
  else
    taskset -c 0-5 bash Util/BuildTools/Package.sh --no-zip 2>&1 | tee /tmp/ci_package.log
  fi
}

# ---------------------------------------------------------------------------
# 24.04：测试
# ---------------------------------------------------------------------------
check() {
  : "${PY_VER:?请先设置 PY_VER}"

  cleanup_sim() {
    # 只按 CI 端口清理，避免 pkill 误杀同机本地/其他任务的模拟器。
    local rpc_port="${CARLA_RPC_PORT:-$([ "${GITHUB_ACTIONS:-}" = "true" ] && echo 3754 || echo 3654)}"
    fuser -k 2000/tcp "${rpc_port}/tcp" 2>/dev/null || true
    sleep 1
  }

  # smoke 逐模块执行：每个模块前重启模拟器、单模块超时、连续超时提前终止。
  # 某些传感器用例会把模拟器主线程卡死（GameThread 等 RenderThread 超时），
  # 之前没有超时会一直挂到 3~4 小时后才被人工取消。
  export SMOKE_PER_MODULE=1
  export SMOKE_MODULE_TIMEOUT="${SMOKE_MODULE_TIMEOUT:-1200}"
  export SMOKE_ABORT_AFTER="${SMOKE_ABORT_AFTER:-3}"

  cleanup_sim
  make check.PythonAPI ARGS="--python-version=${PY_VER}" 2>&1 | tee /tmp/ci_check_pythonapi.log
  cleanup_sim
  make check.smoke ARGS="--python-version=${PY_VER}" 2>&1 | tee /tmp/ci_check_smoke.log
  cleanup_sim
  make check.vr ARGS="--python-version=${PY_VER}" 2>&1 | tee /tmp/ci_check_vr.log
  cleanup_sim
  make check.air ARGS="--python-version=${PY_VER}" 2>&1 | tee /tmp/ci_check_air.log
}

case "${1:-}" in
  fix-flags) fix_flags ;;
  prepare)   prepare ;;
  mode)      mode ;;
  clean)     clean ;;
  setup)     setup ;;
  editor)    editor ;;
  content)   content "${2:-}" ;;
  package)   package ;;
  check)     check ;;
  *)
    echo "用法：$0 {fix-flags|prepare|mode|clean|setup|editor|content|package|check}" >&2
    exit 2 ;;
esac
