#! /bin/bash

# 打印脚本的参数（为了调试）
# Print script params (debug purpose)
echo "$(basename $0) [Batch params]: $*"

# ==============================================================================
# -- Parse arguments -----------------------------------------------------------
# ==============================================================================

DOC_STRING="Run unit tests."

USAGE_STRING=$(cat <<- END
Usage: $0 [-h|--help] [--gdb] [--xml] [--gtest_args=ARGS] [--python-version=VERSION]

Then either ran all the tests

    [--all]

Or choose one or more of the following

    [--libcarla-release] [--libcarla-debug] [--smoke] [--air] [--vr] [--mujoco] [--upload]
    [--python-api] [--benchmark] [--debug]

You can also set the command-line arguments passed to GTest on a ".gtest"
config file in the Carla project main folder. E.g.

    # Contents of ${CARLA_ROOT_FOLDER}/.gtest
    gtest_shuffle
    gtest_filter=misc*
END
)

IS_DEBUG=false
GDB=
XML_OUTPUT=false
GTEST_ARGS=
LIBCARLA_RELEASE=false
LIBCARLA_DEBUG=false
SMOKE_TESTS=false
VR_TESTS=false
PYTHON_API=false
RUN_BENCHMARK=false
AIR_TESTS=false
MUJOCO_PD_PACKAGED_TESTS=false
MEASURE_TIME=true
UPLOAD_DOWNLOAD=false

# 线上 CI 与线下本机使用不同端口段，避免同机并行时互相抢占 / 互杀：
#   CI（GITHUB_ACTIONS=true）  ：CARLA 3754 / URLAB ZMQ 5755-5757 / 相机 5758 / AirSim 42551
#   线下本机默认                ：CARLA 3654 / URLAB ZMQ 5555-5557 / 相机 5558 / AirSim 41451
#   线下并行检查（with-hdd4-check.sh）：CARLA 3655 / URLAB ZMQ 5655-5657 / 相机 5658 / AirSim 41551
# 下面所有端口都可用同名环境变量显式覆盖。
if [ "${GITHUB_ACTIONS:-}" = "true" ] || [ "${HUTB_CI_PORTS:-0}" = "1" ]; then
  _DEFAULT_CARLA_RPC_PORT=3754
  _DEFAULT_ZMQ_STATE_PORT=5755
  _DEFAULT_ZMQ_CONTROL_PORT=5756
  _DEFAULT_ZMQ_INFO_PORT=5757
  _DEFAULT_ZMQ_CAMERA_PORT=5758
  _DEFAULT_AIRSIM_RPC_PORT=42551
else
  _DEFAULT_CARLA_RPC_PORT=3654
  _DEFAULT_ZMQ_STATE_PORT=5555
  _DEFAULT_ZMQ_CONTROL_PORT=5556
  _DEFAULT_ZMQ_INFO_PORT=5557
  _DEFAULT_ZMQ_CAMERA_PORT=5558
  _DEFAULT_AIRSIM_RPC_PORT=41451
fi
CARLA_RPC_PORT="${CARLA_RPC_PORT:-${_DEFAULT_CARLA_RPC_PORT}}"
URLAB_ZMQ_STATE_PORT="${URLAB_ZMQ_STATE_PORT:-${MUJOCO_ZMQ_STATE_PORT:-${_DEFAULT_ZMQ_STATE_PORT}}}"
URLAB_ZMQ_CONTROL_PORT="${URLAB_ZMQ_CONTROL_PORT:-${MUJOCO_ZMQ_CONTROL_PORT:-${_DEFAULT_ZMQ_CONTROL_PORT}}}"
URLAB_ZMQ_INFO_PORT="${URLAB_ZMQ_INFO_PORT:-${MUJOCO_ZMQ_INFO_PORT:-$((URLAB_ZMQ_CONTROL_PORT + 1))}}"
MUJOCO_ZMQ_STATE_PORT="${URLAB_ZMQ_STATE_PORT}"
MUJOCO_ZMQ_CONTROL_PORT="${URLAB_ZMQ_CONTROL_PORT}"
MUJOCO_ZMQ_INFO_PORT="${URLAB_ZMQ_INFO_PORT}"
URLAB_ZMQ_CAMERA_PORT="${URLAB_ZMQ_CAMERA_PORT:-${_DEFAULT_ZMQ_CAMERA_PORT}}"
AIRSIM_RPC_PORT="${AIRSIM_RPC_PORT:-${_DEFAULT_AIRSIM_RPC_PORT}}"
export CARLA_RPC_PORT MUJOCO_ZMQ_STATE_PORT MUJOCO_ZMQ_CONTROL_PORT MUJOCO_ZMQ_INFO_PORT
export URLAB_ZMQ_STATE_PORT URLAB_ZMQ_CONTROL_PORT URLAB_ZMQ_INFO_PORT URLAB_ZMQ_CAMERA_PORT
export AIRSIM_RPC_PORT

OPTS=`getopt -o h --long help,gdb,xml,gtest_args:,all,libcarla-release,libcarla-debug,python-api,smoke,air,vr,mujoco,upload,debug,benchmark,python-version:, -n 'parse-options' -- "$@"`

eval set -- "$OPTS"

source $(dirname "$0")/Environment.sh

# CI 使用独立的 AirSim 端口配置（42551/42552），避免和本机编辑器的 41451 冲突；
# 本地可由 with-hdd4-check.sh 设置 AIRSIM_SETTINGS 指向自己的 settings.json。
if [ -z "${AIRSIM_SETTINGS:-}" ] && { [ "${GITHUB_ACTIONS:-}" = "true" ] || [ "${HUTB_CI_PORTS:-0}" = "1" ]; } ; then
  _CI_AIRSIM_SETTINGS="${CARLA_BUILD_TOOLS_FOLDER}/AirSim_settings_ci.json"
  if [ -f "${_CI_AIRSIM_SETTINGS}" ] ; then
    AIRSIM_SETTINGS="${_CI_AIRSIM_SETTINGS}"
  fi
fi
export AIRSIM_SETTINGS="${AIRSIM_SETTINGS:-}"

if [ -f "${CARLA_ROOT_FOLDER}/.gtest" ]; then
  GTEST_ARGS=`sed -e 's/#.*$//g' ${CARLA_ROOT_FOLDER}/.gtest | sed -e '/^[[:space:]]*$/!s/^/--/g' | sed -e ':a;N;$!ba;s/\n/ /g'`
fi

# 与 Windows Check.bat 对齐：默认测试 hutb_3.14 ~ hutb_3.7 全部版本
PY_VERSION_LIST=3.14,3.13,3.12,3.11,3.10,3.9,3.8,3.7

while [[ $# -gt 0 ]]; do
  case "$1" in
    --gdb )
      GDB="gdb --args";
      shift ;;
    --xml )
      XML_OUTPUT=true;
      # Create the folder for the test-results
      mkdir -p "${CARLA_TEST_RESULTS_FOLDER}"
      shift ;;
    --gtest_args )
      GTEST_ARGS="$2";
      shift 2 ;;
    --all )
      # 与 Check.bat 对齐：完整端到端流程
      # (上传/下载发行包 → 启动 CarlaUE4 → 装测试依赖与包内 whl → 单测 + smoke)
      # LIBCARLA_RELEASE=true;
      # LIBCARLA_DEBUG=true;
      PYTHON_API=true;
      SMOKE_TESTS=true;
      AIR_TESTS=true;
      VR_TESTS=true;
      MUJOCO_PD_PACKAGED_TESTS=true;
      UPLOAD_DOWNLOAD=true;
      shift ;;
    --libcarla-release )
      LIBCARLA_RELEASE=true;
      shift ;;
    --libcarla-debug )
      LIBCARLA_DEBUG=true;
      shift ;;
    --smoke )
      SMOKE_TESTS=true;
      shift ;;
    --air )
      AIR_TESTS=true;
      shift ;;
    --vr )
      VR_TESTS=true;
      shift ;;
    --upload )
      UPLOAD_DOWNLOAD=true;
      shift ;;
    --debug )
      IS_DEBUG=true;
      shift ;;
    --python-api )
      PYTHON_API=true;
      shift ;;
    --mujoco )
      MUJOCO_PD_PACKAGED_TESTS=true;
      shift ;;
    --benchmark )
      LIBCARLA_RELEASE=true;
      RUN_BENCHMARK=true;
      GTEST_ARGS="--gtest_filter=benchmark*";
      shift ;;
    --python-version )
      PY_VERSION_LIST="$2"
      shift 2 ;;
    -h | --help )
      echo "$DOC_STRING"
      echo -e "$USAGE_STRING"
      exit 1
      ;;
    * )
      shift ;;
  esac
done

# 优先使用环境中的Python系统，以便构建的wheel文件与Boost库所匹配的Python版本一致。
export PATH=/usr/bin:/bin:$PATH

if ! { ${LIBCARLA_RELEASE} || ${LIBCARLA_DEBUG} || ${PYTHON_API} || ${SMOKE_TESTS} || ${AIR_TESTS} || ${VR_TESTS} || ${MUJOCO_PD_PACKAGED_TESTS} || ${UPLOAD_DOWNLOAD}; }; then
  fatal_error "Nothing selected to be done."
fi

# 将逗号分隔的字符串转换为元素的数组
# IFS="," —— 临时给本条命令改分隔符
# read —— 读一行，按 IFS 切字段
# -r —— 不让 read 处理反斜杠转义
# IFS="," read    -a a <<< "$s"   # 无 -r → a=(a,b)，\ 被当转义吃掉，逗号没切开
# IFS="," read -r -a a <<< "$s"   # 有 -r → a=(a\ b)，原样保留
# -a 表示赋给索引数组（下标 0 开始）而不是普通变量。
IFS="," read -r -a PY_VERSION_LIST <<< "${PY_VERSION_LIST}"

# 衡量测试的总时间
T_START_OVERALL=$(date +%s)

# ==============================================================================
# -- Download Content need it by the tests -------------------------------------
# ==============================================================================

if { ${LIBCARLA_RELEASE} || ${LIBCARLA_DEBUG}; }; then

  CONTENT_TAG=0.1.4

  mkdir -p ${LIBCARLA_TEST_CONTENT_FOLDER}
  pushd "${LIBCARLA_TEST_CONTENT_FOLDER}" >/dev/null

  if [ "$(get_git_repository_version)" != "${CONTENT_TAG}" ]; then
    pushd .. >/dev/null
    rm -Rf ${LIBCARLA_TEST_CONTENT_FOLDER}
    git clone -b ${CONTENT_TAG} https://github.com/carla-simulator/opendrive-test-files.git ${LIBCARLA_TEST_CONTENT_FOLDER}
    popd >/dev/null
  fi

  popd >/dev/null

fi

# ==============================================================================
# -- Run LibCarla tests --------------------------------------------------------
# ==============================================================================

if ${LIBCARLA_DEBUG} ; then

  if ${XML_OUTPUT} ; then
    EXTRA_ARGS="--gtest_output=xml:${CARLA_TEST_RESULTS_FOLDER}/libcarla-debug.xml"
  else
    EXTRA_ARGS=
  fi

  log "Running LibCarla.server unit tests (debug)."
  echo "Running: ${GDB} libcarla_test_server_debug ${GTEST_ARGS} ${EXTRA_ARGS}"
  LD_LIBRARY_PATH=${LIBCARLA_INSTALL_SERVER_FOLDER}/lib ${GDB} ${LIBCARLA_INSTALL_SERVER_FOLDER}/test/libcarla_test_server_debug ${GTEST_ARGS} ${EXTRA_ARGS}

  log "Running LibCarla.client unit tests (debug)."
  echo "Running: ${GDB} libcarla_test_client_debug ${GTEST_ARGS} ${EXTRA_ARGS}"
  ${GDB} ${LIBCARLA_INSTALL_CLIENT_FOLDER}/test/libcarla_test_client_debug ${GTEST_ARGS} ${EXTRA_ARGS}

fi

if ${LIBCARLA_RELEASE} ; then

  if ${XML_OUTPUT} ; then
    EXTRA_ARGS="--gtest_output=xml:${CARLA_TEST_RESULTS_FOLDER}/libcarla-release.xml"
  else
    EXTRA_ARGS=
  fi

  log "Running LibCarla.server unit tests (release)."
  echo "Running: ${GDB} libcarla_test_server_release ${GTEST_ARGS} ${EXTRA_ARGS}"
  LD_LIBRARY_PATH=${LIBCARLA_INSTALL_SERVER_FOLDER}/lib ${GDB} ${LIBCARLA_INSTALL_SERVER_FOLDER}/test/libcarla_test_server_release ${GTEST_ARGS} ${EXTRA_ARGS}

  if ! { ${RUN_BENCHMARK} ; }; then

    log "Running LibCarla.client unit tests (release)."
    echo "Running: ${GDB} libcarla_test_client_release ${GTEST_ARGS} ${EXTRA_ARGS}"
    ${GDB} ${LIBCARLA_INSTALL_CLIENT_FOLDER}/test/libcarla_test_client_release ${GTEST_ARGS} ${EXTRA_ARGS}

  fi

fi

# ==============================================================================
# -- Upload / download distribution package ------------------------------------
# ==============================================================================

# 发行包版本目录名：git 短哈希（工作区有改动时带 -dirty 后缀，与打包脚本一致）
CARLA_VERSION=$(get_git_repository_version)

# 发行包安装目录。
INSTALLATION_DIR=${INSTALLATION_DIR:-${CARLA_BUILD_FOLDER}}

if ${UPLOAD_DOWNLOAD} ; then

  # 下载器脚本（Windows 的 hutb_downloader.exe 即它的 pyinstaller 打包版）
  DOWNLOADER="${CARLA_UTIL_FOLDER}/download_from_git.py"
  DOWNLOADER_PY=$(get_conda_env_python 3.8)

  # download_from_git.py 依赖 gitpython（bat 侧的依赖被 pyinstaller 打包进 exe 了，
  # 这里直接跑脚本，需保证运行环境里有，缺了补装）
  ${DOWNLOADER_PY} -c "import git" 2>/dev/null || ${DOWNLOADER_PY} -m pip install -q gitpython

  # 上传：download_from_git.py 用 cwd 推导扫描目录（cwd/../Build/UE4Carla），
  # 必须在 Util 下运行 —— cwd/.. 才是仓库根，扫到 ${INSTALLATION_DIR}/UE4Carla。
  pushd "${CARLA_UTIL_FOLDER}" >/dev/null
    log "Uploading distribution package..."
    ${DOWNLOADER_PY} "${DOWNLOADER}" -u release_ubuntu
  popd >/dev/null

fi

# ==============================================================================
# -- Locate CarlaUE4 packaged build --------------------------------------------
# ==============================================================================

# 打包产物可能在多个位置：
# 1) Windows 式布局  Build/UE4Carla/<version>/（Package.bat 的直接输出目录）
# 2) 下载解压目录    Util/dist/hutb/UE4Carla/<version>/
# 3) Package.sh 布局 Dist/CARLA_<version>/ 与 Dist/CARLA_<config>_<version>/
#    （默认 config=Shipping，如 Dist/CARLA_Shipping_<version>，tar.gz 解压后）
if ${IS_DEBUG} ; then
  PACKAGE_ROOTS=("${INSTALLATION_DIR}/UE4Carla/debug")
else
  PACKAGE_ROOTS=(
    "${INSTALLATION_DIR}/UE4Carla/${CARLA_VERSION}"
    "${CARLA_UTIL_FOLDER}/dist/hutb/UE4Carla/${CARLA_VERSION}"
    "${CARLA_DIST_FOLDER}/CARLA_${CARLA_VERSION}"
    "${CARLA_DIST_FOLDER}"/CARLA_*_"${CARLA_VERSION}"
  )
fi

EXE_DIR=
PACKAGE_ROOT=
for ROOT in "${PACKAGE_ROOTS[@]}" ; do
  # 通配符未展开时跳过
  if [[ -f "${ROOT}/LinuxNoEditor/CarlaUE4.sh" ]] ; then
    PACKAGE_ROOT="${ROOT}"
    EXE_DIR="${ROOT}/LinuxNoEditor"
    break
  fi
done

if [[ -n "${EXE_DIR}" ]] ; then
  log "Using packaged build: ${EXE_DIR}"
else
  log "warning: packaged build not found — will skip packaged wheel install; simulator tests (smoke/air/vr) need it."
fi

EXE_PATH="${EXE_DIR}/CarlaUE4.sh"

# ==============================================================================
# -- Launch CarlaUE4 service for tests -----------------------------------------
# ==============================================================================

# 模拟器日志落到工作区外（Build/ 会被 CI 的 git clean 删掉），失败时可直接查看。
CHECK_LOG_DIR="${CHECK_LOG_DIR:-${HOME:-/tmp}/hutb_check_logs}"
mkdir -p "${CHECK_LOG_DIR}" 2>/dev/null || true
SERVER_LOG="${CHECK_LOG_DIR}/CarlaUE4_smoke_test_$(date +%Y%m%d_%H%M%S).log"
# 只保留最近 20 份，避免长期运行占满磁盘
ls -1t "${CHECK_LOG_DIR}"/CarlaUE4_smoke_test_*.log 2>/dev/null | tail -n +21 | xargs -r rm -f || true

# Ubuntu 24.04 的 NVIDIA 驱动在远程/无头环境用 Vulkan 会报 VK_ERROR_DEVICE_LOST，
# 必须强制用 OpenGL 渲染；其它系统保持原来的启动参数
HUTB_RENDER_FLAG=""
if [ "${HUTB_UBUNTU_2404:-0}" = "1" ]; then
  HUTB_RENDER_FLAG="-opengl"
fi

# 重启模拟器（杀掉旧的再起新的）。smoke 每个 Python 版本前都调用一次。
# 用后台方式启动服务，否则会卡住（对应 bat 的 start）。
# 防止启动时弹出 Choose Vehicle 导致服务卡住、smoke 测试失败（对应 bat 注释）。
# 杀掉模拟器：端口 + 工作区进程名双保险。
# 卡在 GPU 上的进程（D 状态）对 SIGTERM 无反应，必须 -9，并等端口真正释放，
# 否则下一个用例会 bind 失败，或者连到还没死透的旧进程继续超时。
function kill_unreal_service {
  fuser -k "${CARLA_RPC_PORT}/tcp" 2>/dev/null || true
  if [[ -n "${EXE_DIR}" ]] ; then
    pkill -9 -f "${EXE_DIR}/.*CarlaUE4-Linux-Shipping" 2>/dev/null || true
    pkill -9 -f "${EXE_DIR}/CarlaUE4.sh" 2>/dev/null || true
  else
    pkill -9 -f "CarlaUE4-Linux-Shipping" 2>/dev/null || true
  fi
  for _ in $(seq 1 30) ; do
    fuser -n tcp "${CARLA_RPC_PORT}" >/dev/null 2>&1 || return 0
    sleep 2
  done
  log "warning: ${CARLA_RPC_PORT} 端口 60 秒内未释放，可能有卡死的模拟器进程残留"
}

function restart_unreal_service {
  # $1: 额外的 UE 命令行参数（默认无）
  # $2: 启动后等待的端口（默认 CARLA RPC ${CARLA_RPC_PORT}；打包 MuJoCo 测试等 ZMQ state）
  # $3: 端口就绪后加载的地图（默认 Town03；MuJoCo 打包测试传空串，沿用默认 Town10HD）
  local EXTRA_ARGS="${1:-}"
  local WAIT_PORT="${2:-${CARLA_RPC_PORT}}"
  local LOAD_MAP="${3-Town03}"
  local AIRSIM_ARGS=""
  if [[ -n "${AIRSIM_SETTINGS:-}" && -f "${AIRSIM_SETTINGS}" ]]; then
    # 打包版 AirSim 只认命令行最后的 "--settings <文件>"（双横线+空格）
    AIRSIM_ARGS="--settings ${AIRSIM_SETTINGS}"
  fi
  # 杀掉占用 CARLA_RPC_PORT 端口的旧服务进程（对应 bat 的 netstat + taskkill），
  # 并等端口真正释放，避免下一个用例 bind 失败
  kill_unreal_service
  if ${MUJOCO_PD_PACKAGED_TESTS}; then
    fuser -k "${MUJOCO_ZMQ_STATE_PORT}/tcp" "${MUJOCO_ZMQ_CONTROL_PORT}/tcp" "${MUJOCO_ZMQ_INFO_PORT}/tcp" 2>/dev/null || true
  fi
  pushd "${EXE_DIR}" >/dev/null
    if ! ${IS_DEBUG} ; then
      log "Unreal service is launching with command: ${EXE_PATH} -RenderOffscreen ${HUTB_RENDER_FLAG} ${EXTRA_ARGS} --carla-rpc-port=${CARLA_RPC_PORT} --carla-streaming-port=0 -nosound ${AIRSIM_ARGS}"
      nohup ${EXE_PATH} -RenderOffscreen ${HUTB_RENDER_FLAG} ${EXTRA_ARGS} --carla-rpc-port=${CARLA_RPC_PORT} --carla-streaming-port=0 -nosound ${AIRSIM_ARGS} >>"${SERVER_LOG}" 2>&1 &
    else
      log "Unreal service is launching with command: ${EXE_PATH} ${EXTRA_ARGS} --carla-rpc-port=${CARLA_RPC_PORT} --carla-streaming-port=0 -nosound ${AIRSIM_ARGS}"
      nohup ${EXE_PATH} ${EXTRA_ARGS} --carla-rpc-port=${CARLA_RPC_PORT} --carla-streaming-port=0 -nosound ${AIRSIM_ARGS} >>"${SERVER_LOG}" 2>&1 &
    fi
  popd >/dev/null
  # 等测试端口就绪再开跑（对应 bat 的 timeout /t 10）
  for _ in $(seq 1 60) ; do
    # 谁占着 WAIT_PORT 端口。有进程占用 → 返回 0；没有 → 返回 1。
    fuser -n tcp "${WAIT_PORT}" >/dev/null 2>&1 && break
    sleep 2
  done
  sleep 5
  # 打包产物的默认地图是 Town10HD，命令行的地图参数会被 Carla 内部忽略；
  # 这里在端口就绪后显式加载 LOAD_MAP，与 smoke 用例的假定一致
  # （旧版一次性会话靠上一个用例 tearDown 里的 load_world("Town03") 隐式切回）。
  # LOAD_MAP 为空则跳过（MuJoCo 打包测试直接跑默认 Town10HD）。
  if [[ -n "${LOAD_MAP}" && -n "${CONDA_PY:-}" ]] ; then
    ${CONDA_PY} -c "import carla; c = carla.Client('127.0.0.1', ${CARLA_RPC_PORT}); c.set_timeout(60.0); c.load_world('${LOAD_MAP}')" \
      || log "warning: load_world(${LOAD_MAP}) failed"
  fi
}

if [[ -f "${EXE_PATH}" ]] ; then
  restart_unreal_service
else
  fatal_error "CarlaUE4.sh not found (looked under Build/UE4Carla/${CARLA_VERSION}, Util/dist/hutb/UE4Carla/${CARLA_VERSION} and Dist/CARLA_${CARLA_VERSION}). Build and package first, or set INSTALLATION_DIR."
fi

# ==============================================================================
# -- Install Python packages ---------------------------------------------------
# ==============================================================================

# 与 Check.bat:190-205 的 Install Python packages 段对齐：
# 测试依赖（含 nose2）由 check 自己装、每个版本只在这里装一次，
# 构建侧不负责（BuildPythonAPI 重建 conda 环境后靠这里补全）。
# 非 debug 时额外卸载 hutb 并安装“发行包”里的 whl（测试打包产物本身）。
if ! ${IS_DEBUG} ; then

  for PY_VERSION in ${PY_VERSION_LIST[@]} ; do
    CONDA_PY=$(get_conda_env_python ${PY_VERSION})
    MINOR="${PY_VERSION#3.}"

    log "Installing Python test requirements for Python ${PY_VERSION}."
    ${CONDA_PY} -m pip install -r "${CARLA_PYTHONAPI_ROOT_FOLDER}/test/requirements.txt" \
        -i http://mirrors.aliyun.com/pypi/simple --trusted-host mirrors.aliyun.com \
        || log "warning: failed to install test requirements for Python ${PY_VERSION}"

    # 打包版 G1 Python 行走测试依赖 torch / numpy / pyzmq。
    if ${MUJOCO_PD_PACKAGED_TESTS} ; then
      if ! ${CONDA_PY} -c "import torch" >/dev/null 2>&1 ; then
        log "Installing torch (CPU) for Python ${PY_VERSION}."
        if ! ${CONDA_PY} -m pip install --disable-pip-version-check torch \
            --index-url https://download.pytorch.org/whl/cpu ; then
          log "warning: torch install failed; retrying without proxy environment variables..."
          env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY \
              -u all_proxy -u ALL_PROXY \
              ${CONDA_PY} -m pip install --disable-pip-version-check torch \
              --index-url https://download.pytorch.org/whl/cpu \
              || log "warning: failed to install torch for Python ${PY_VERSION}"
        fi
      fi
      if ! ${CONDA_PY} -c "import numpy, zmq" >/dev/null 2>&1 ; then
        log "Installing numpy/pyzmq for Python ${PY_VERSION}."
        ${CONDA_PY} -m pip install --disable-pip-version-check numpy pyzmq \
            || log "warning: failed to install numpy/pyzmq for Python ${PY_VERSION}"
      fi
    fi

    # 包内 whl 命名含版本/平台标签。与 Check.bat 对齐：
    # Python 3.7 的 whl 带 cp37m 标签（cp3X-cp3Xm），其余版本为 cp3X-cp3X；
    # 版本号用通配符匹配（Windows 用 API_VERSION，Linux 侧无此变量）。
    if [[ "${PY_VERSION}" == "3.7" ]] ; then
      WHL=$(ls "${EXE_DIR}"/PythonAPI/carla/dist/hutb-*-cp3${MINOR}-cp3${MINOR}m-linux_x86_64.whl 2>/dev/null | head -1 || true)
    else
      WHL=$(ls "${EXE_DIR}"/PythonAPI/carla/dist/hutb-*-cp3${MINOR}-cp3${MINOR}-linux_x86_64.whl 2>/dev/null | head -1 || true)
    fi
    if [[ -n "${WHL}" ]] ; then
      log "Installing packaged wheel for Python ${PY_VERSION}: $(basename ${WHL})"
      # wheel 版本号不随构建变化（如 2.10.1），已装同版本时 pip install 会直接
      # 跳过，包内 whl 就没被真正测试到；先卸载保证每次都从发行包重新安装。
      ${CONDA_PY} -m pip uninstall --yes hutb || true
      ${CONDA_PY} -m pip install "${WHL}"
    else
      log "warning: no packaged wheel found for Python ${PY_VERSION}, using locally installed one."
    fi
  done

fi


# ==============================================================================
# -- Run Carla-Air example tests -----------------------------------------------
# ==============================================================================

if ${AIR_TESTS} ; then
  log "Running Carla-Air example tests..."
  pushd "${CARLA_PYTHONAPI_ROOT_FOLDER}/examples/air" >/dev/null
  for PY_VERSION in ${PY_VERSION_LIST[@]} ; do
    CONDA_PY=$(get_conda_env_python ${PY_VERSION})
    log "Running Carla-Air Python API for Python ${PY_VERSION} example tests."
    # 与 bat 相同跑 4 个脚本；失败即中止
    for SCRIPT in 01_hello_world.py 02_weather_control.py ; do
      ${CONDA_PY} ${SCRIPT} --port ${CARLA_RPC_PORT} || fatal_error "Carla-Air example test failed: ${SCRIPT} (Python ${PY_VERSION})."
    done
    log "Finished Carla-Air Python API for Python ${PY_VERSION} example tests."
  done
  popd >/dev/null
fi

# ==============================================================================
# -- Run packaged MuJoCo G1 PD tests -------------------------------------------
# ==============================================================================

if ${MUJOCO_PD_PACKAGED_TESTS} ; then
  log "Running packaged MuJoCo G1 PD tests..."
  SERVER_LOG="${CHECK_LOG_DIR}/CarlaUE4_mujoco_pd_packaged_$(date +%Y%m%d_%H%M%S).log"
  export MJ_SERVER_LOG="${SERVER_LOG}"
  ls -1t "${CHECK_LOG_DIR}"/CarlaUE4_mujoco_pd_packaged_*.log 2>/dev/null | tail -n +21 | xargs -r rm -f || true

  # 打包版默认打开 Town10HD；测试直接在该地图中运行，不需要切图（$3 传空）。
  restart_unreal_service "" "${CARLA_RPC_PORT}" ""

  # 等待地图加载后 AAMjManager 启动 ZMQ state 端口。
  for _ in $(seq 1 60) ; do
    fuser -n tcp "${MUJOCO_ZMQ_STATE_PORT}" >/dev/null 2>&1 && break
    sleep 2
  done
  sleep 2

  for PY_VERSION in "${PY_VERSION_LIST[@]}" ; do
    CONDA_PY=$(get_conda_env_python "${PY_VERSION}")
    log "Running packaged MuJoCo G1 PD tests for Python ${PY_VERSION}."
    pushd "${CARLA_PYTHONAPI_ROOT_FOLDER}/test/mujoco" >/dev/null
      if ! ${CONDA_PY} -m unittest -v test_packaged_g1_pd ; then
        popd >/dev/null
        fuser -k "${CARLA_RPC_PORT}/tcp" "${MUJOCO_ZMQ_STATE_PORT}/tcp" "${MUJOCO_ZMQ_CONTROL_PORT}/tcp" "${MUJOCO_ZMQ_INFO_PORT}/tcp" 2>/dev/null || true
        fatal_error "Packaged MuJoCo G1 PD tests failed (Python ${PY_VERSION}). Server log: ${MJ_SERVER_LOG}"
      fi
    popd >/dev/null
  done

  # 打包版 G1 Python 行走测试：每个有 torch/numpy/pyzmq 的 Python 版本各跑一次。
  WALK_PY_LIST=()
  WALK_VERSION_LIST=()
  if [[ -n "${MUJOCO_WALK_PYTHON:-}" ]] ; then
    if [[ -x "${MUJOCO_WALK_PYTHON}" ]] ; then
      WALK_PY_LIST+=("${MUJOCO_WALK_PYTHON}")
      WALK_VERSION_LIST+=("custom")
    else
      log "warning: MUJOCO_WALK_PYTHON is not executable: ${MUJOCO_WALK_PYTHON}"
    fi
  else
    for PY_VERSION in "${PY_VERSION_LIST[@]}" ; do
      CANDIDATE=$(get_conda_env_python "${PY_VERSION}" 2>/dev/null || true)
      if [[ -n "${CANDIDATE}" && -x "${CANDIDATE}" ]] && "${CANDIDATE}" -c "import torch, numpy, zmq" >/dev/null 2>&1 ; then
        WALK_PY_LIST+=("${CANDIDATE}")
        WALK_VERSION_LIST+=("${PY_VERSION}")
      else
        log "Skipping packaged MuJoCo G1 walk test for Python ${PY_VERSION}: torch/numpy/zmq not available."
      fi
    done
  fi

  if [[ ${#WALK_PY_LIST[@]} -eq 0 ]] ; then
    log "Skipping packaged MuJoCo G1 walk test: no Python interpreter with torch/numpy/zmq found (set MUJOCO_WALK_PYTHON)."
  else
    for WALK_IDX in "${!WALK_PY_LIST[@]}" ; do
      WALK_PY="${WALK_PY_LIST[$WALK_IDX]}"
      WALK_LABEL="${WALK_VERSION_LIST[$WALK_IDX]}"
      if [[ "${WALK_LABEL}" == "custom" ]] ; then
        log "Running packaged MuJoCo G1 walk test with ${WALK_PY}..."
      else
        log "Running packaged MuJoCo G1 walk test for Python ${WALK_LABEL} with ${WALK_PY}..."
      fi
      # 行走会移动 G1，每个版本前重启服务器确保从出生站姿开始。
      # $3 传空保持默认 Town10HD，避免 restart_unreal_service 默认加载 Town03。
      restart_unreal_service "" "${CARLA_RPC_PORT}" ""
      for _ in $(seq 1 60) ; do
        fuser -n tcp "${MUJOCO_ZMQ_STATE_PORT}" >/dev/null 2>&1 && break
        sleep 2
      done
      sleep 2
      pushd "${CARLA_PYTHONAPI_ROOT_FOLDER}/test/mujoco" >/dev/null
        if ! MUJOCO_WALK_PYTHON="${WALK_PY}" "${WALK_PY}" -m unittest -v test_packaged_g1_walk ; then
          popd >/dev/null
          fuser -k "${CARLA_RPC_PORT}/tcp" "${MUJOCO_ZMQ_STATE_PORT}/tcp" "${MUJOCO_ZMQ_CONTROL_PORT}/tcp" "${MUJOCO_ZMQ_INFO_PORT}/tcp" 2>/dev/null || true
          fatal_error "Packaged MuJoCo G1 walk test failed (Python ${WALK_LABEL}). Server log: ${MJ_SERVER_LOG}"
        fi
      popd >/dev/null
    done
  fi

  fuser -k "${CARLA_RPC_PORT}/tcp" "${MUJOCO_ZMQ_STATE_PORT}/tcp" "${MUJOCO_ZMQ_CONTROL_PORT}/tcp" "${MUJOCO_ZMQ_INFO_PORT}/tcp" 2>/dev/null || true
fi

# ==============================================================================
# -- Run Python API unit tests -------------------------------------------------
# ==============================================================================

pushd "${CARLA_PYTHONAPI_ROOT_FOLDER}/test/unit" >/dev/null

if ${XML_OUTPUT} ; then
  EXTRA_ARGS="-X"
else
  EXTRA_ARGS=
fi

if ${PYTHON_API} ; then

  for PY_VERSION in ${PY_VERSION_LIST[@]} ; do

    log "Running Python API for Python ${PY_VERSION} unit tests."

    # carla wheel 安装在 conda 环境 hutb_3.X 中，须用对应环境的 python 运行，
    # 否则系统 python3 找不到 carla 模块（ModuleNotFoundError）。
    # 测试依赖已在上方 Install Python packages 段统一安装（同 Check.bat）。
    # 与 Check.bat 对齐：每个版本只跑 test_transform 和 test_vehicle。
    CONDA_PY=$(get_conda_env_python ${PY_VERSION})
    ${CONDA_PY} -m nose2 ${EXTRA_ARGS} test_transform
    ${CONDA_PY} -m nose2 ${EXTRA_ARGS} test_vehicle

  done

  if ${XML_OUTPUT} ; then
    mv test-results.xml ${CARLA_TEST_RESULTS_FOLDER}/python-api-3.xml
  fi

fi

popd >/dev/null

# ==============================================================================
# -- Run smoke tests -----------------------------------------------------------
# ==============================================================================

pushd "${CARLA_PYTHONAPI_ROOT_FOLDER}/test" >/dev/null

T_START_DO_TEST=$(date +%s)

if ${SMOKE_TESTS} ; then
  smoke_list=`cat smoke_test_list.txt`

  # 单模块超时（秒）。重负载模块给更大预算，其余用默认值。
  # 参考健康状态耗时：collision_determinism 约 79 分钟、sensor_determinism 约 24 分钟。
  function smoke_timeout_for {
    case "$1" in
      smoke.test_collision_determinism) echo "${SMOKE_TIMEOUT_COLLISION:-5400}" ;;
      smoke.test_sensor_determinism)    echo "${SMOKE_TIMEOUT_SENSOR_DET:-3600}" ;;
      smoke.test_map|smoke.test_spawnpoints) echo "${SMOKE_TIMEOUT_MAP:-2400}" ;;
      smoke.test_lidar)                 echo "${SMOKE_TIMEOUT_LIDAR:-1800}" ;;
      *)                                echo "${SMOKE_MODULE_TIMEOUT:-900}" ;;
    esac
  }

  for PY_VERSION in ${PY_VERSION_LIST[@]} ; do
    log "Running smoke tests for Python ${PY_VERSION}."
    # 与单元测试一致：用 carla wheel 所在的 conda 环境 python 运行。
    # 测试依赖已在上方 Install Python packages 段统一安装（同 Check.bat）。
    CONDA_PY=$(get_conda_env_python ${PY_VERSION})
    if [ "${SMOKE_PER_MODULE:-0}" = "1" ] ; then
      # 逐模块跑：每个模块前重启模拟器，单模块超时，连续超时判定环境异常后终止。
      # 传感器类用例可能把模拟器主线程卡死（GameThread 等 RenderThread 超时），
      # 不设超时会一直挂到数小时后被人工取消。
      SMOKE_ABORT_AFTER="${SMOKE_ABORT_AFTER:-3}"
      SMOKE_SUMMARY="/tmp/ci_check_smoke_summary.log"
      : > "${SMOKE_SUMMARY}"
      consecutive_timeouts=0
      for SMOKE_MODULE in ${smoke_list} ; do
        restart_unreal_service
        MODULE_TIMEOUT=$(smoke_timeout_for "${SMOKE_MODULE}")
        log "smoke module ${SMOKE_MODULE} (timeout ${MODULE_TIMEOUT}s)"
        # -k 30：SIGTERM 后 30 秒仍未退出则 SIGKILL
        timeout -k 30 "${MODULE_TIMEOUT}" ${CONDA_PY} -m nose2 -v "${SMOKE_MODULE}"
        SMOKE_RC=$?
        if [ "${SMOKE_RC}" = "0" ] ; then
          echo "PASS    ${SMOKE_MODULE}" >> "${SMOKE_SUMMARY}"
          consecutive_timeouts=0
        elif [ "${SMOKE_RC}" = "124" ] ; then
          echo "TIMEOUT ${SMOKE_MODULE}" >> "${SMOKE_SUMMARY}"
          consecutive_timeouts=$((consecutive_timeouts + 1))
        else
          echo "FAIL(${SMOKE_RC}) ${SMOKE_MODULE}" >> "${SMOKE_SUMMARY}"
          consecutive_timeouts=0
        fi
        if [ "${consecutive_timeouts}" -ge "${SMOKE_ABORT_AFTER}" ] ; then
          log "连续 ${consecutive_timeouts} 个模块超时，判定模拟器环境异常，提前终止 smoke"
          break
        fi
      done
      log "smoke 结果汇总（${SMOKE_SUMMARY}）："
      cat "${SMOKE_SUMMARY}"
      if grep -qE "^(TIMEOUT|FAIL)" "${SMOKE_SUMMARY}" ; then
        fatal_error "smoke 存在失败或超时（详见 ${SMOKE_SUMMARY}）"
      fi
    else
      # 每个版本都用全新的模拟器进程
      restart_unreal_service
      ${CONDA_PY} -m nose2 -v ${smoke_list}
    fi
  done
fi

popd >/dev/null

T_END_DO_TEST=$(date +%s)
if ${MEASURE_TIME} && ${SMOKE_TESTS} ; then
  echo "$(basename $0) [TIME]: Running smoke test took $((T_END_DO_TEST - T_START_DO_TEST)) seconds."
fi

# ==============================================================================
# -- Run VR tests --------------------------------------------------------------
# ==============================================================================

T_START_DO_TEST=$(date +%s)

if ${VR_TESTS} ; then
  log "echo Testing VR..."
  pushd "${CARLA_PYTHONAPI_ROOT_FOLDER}/test" >/dev/null
  for PY_VERSION in ${PY_VERSION_LIST[@]} ; do
    CONDA_PY=$(get_conda_env_python ${PY_VERSION})
    log "Running VR tests for Python ${PY_VERSION}."
    # 等服务就绪（对应 bat 的 timeout /t 10）
    sleep 10
    log "Switch to VR mode..."
    ${CONDA_PY} ${CARLA_PYTHONAPI_ROOT_FOLDER}/util/config.py -p ${CARLA_RPC_PORT} --map "Town10HD?GAME=VR"
    ${CONDA_PY} ./function/test_VR_diagram_mode.py || fatal_error "VR test failed (Python ${PY_VERSION})."
  done
  popd >/dev/null
fi

T_END_DO_TEST=$(date +%s)
if ${MEASURE_TIME} && ${VR_TESTS} ; then
  echo "$(basename $0) [TIME]: Running VR test took $((T_END_DO_TEST - T_START_DO_TEST)) seconds."
fi

# ==============================================================================
# -- Kill CarlaUE4 service after tests -----------------------------------------
# ==============================================================================

# 等服务就绪再杀（对应 bat 的 timeout /t 10：等几秒让测试任务全部提交，
# 否则可能没有测试任务被杀掉）
sleep 10
log "Killing Unreal service process after test..."
fuser -k "${CARLA_RPC_PORT}/tcp" 2>/dev/null || true

T_END_OVERALL=$(date +%s)
if ${MEASURE_TIME} ; then
  echo "$(basename $0) [TIME]: Overall testing took $((T_END_OVERALL - T_START_OVERALL)) seconds."
fi

# ==============================================================================
# -- ...and we are done --------------------------------------------------------
# ==============================================================================

log "Success!"
