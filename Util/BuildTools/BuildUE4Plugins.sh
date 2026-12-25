#! /bin/bash
DOC_STRING="Download StreetMapUE4 Plugin."

USAGE_STRING=$(cat <<- END
Usage: $0 [-h|--help]

commands

    [--clean]    Clean intermediate files.
    [--rebuild]  Clean and rebuild both configurations.
END
)

REMOVE_INTERMEDIATE=false
BUILD_STREETMAP=false
GIT_PULL=true
CURRENT_STREETMAP_COMMIT=260273d6b7c3f28988cda31fd33441de7e272958
STREETMAP_BRANCH=master
STREETMAP_REPO=https://github.com/carla-simulator/StreetMap.git

# build air plugin
BUILD_AIR=true
GIT_PULL=true
AIR_BRANCH=main
AIR_REPO=https://github.com/OpenHUTB/air.git
ROOT_PATH="$(pwd)"
CARLA_PLUGINS_PATH="$ROOT_PATH/Unreal/CarlaUE4/Plugins"
CARLA_STREETMAP_PLUGINS_PATH="$CARLA_PLUGINS_PATH/StreetMap"

AIR_PLUGIN_PATH="$CARLA_PLUGINS_PATH/AirSim"
AIR_BUILD_PATH="$ROOT_PATH/Build/AirSim"

CONTENT_PATH="$ROOT_PATH/Unreal/CarlaUE4/Content"

OPTS=`getopt -o h --long build,rebuild,clean,chrono,chrono-path: -n 'parse-options' -- "$@"`

eval set -- "$OPTS"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rebuild )
      REMOVE_INTERMEDIATE=true;
      BUILD_STREETMAP=true;
      shift ;;
    --build )
      BUILD_STREETMAP=true;
      shift ;;
    --no-pull )
      GIT_PULL=false
      shift ;;
    --clean )
      REMOVE_INTERMEDIATE=true;
      shift ;;
    --chrono )
      shift ;;
    --chrono-path )
      shift 2 ;;
    -h | --help )
      echo "$DOC_STRING"
      echo "$USAGE_STRING"
      exit 1
      ;;
    * )
      shift ;;
  esac
done

source $(dirname "$0")/Environment.sh

if ! { ${REMOVE_INTERMEDIATE} || ${BUILD_STREETMAP}; }; then
 BUILD_SREETMAP=true 
 # fatal_error "Nothing selected to be done."
fi

# ==============================================================================
# -- Clean intermediate files --------------------------------------------------
# ==============================================================================

if ${REMOVE_INTERMEDIATE} ; then

  log "Cleaning intermediate files and folders."

  UE4_INTERMEDIATE_FOLDERS="Binaries Build Intermediate DerivedDataCache"

  pushd "${CARLAUE4_STREETMAP_FOLDER}" >/dev/null

  rm -Rf ${UE4_INTERMEDIATE_FOLDERS}

  popd >/dev/null

fi

# ==============================================================================
# -- Build library -------------------------------------------------------------
# ==============================================================================

# download assets 

if [[ ! -d "$CONTENT_PATH" ]]; then
 echo "$FILE_N Content directory: \"$CONTENT_PATH\""

 if [[ -d "$CACHE_DIR/Content" ]]; then
   # <==> xcopy /q /Y /S /I
   cp -a "$CACHE_DIR/Content/." "$CONTENT_PATH/"
 else
   git clone https://OpenHUTB:T8w6TYB_r71gGTP3A02B@git.code.tencent.com/OpenHUTB/Content.git "$CONTENT_PATH"
   cd "$CONTENT_PATH"
   git lfs pull
 fi

else
 echo "$FILE_N Content directory already exists: \"$CONTENT_PATH\", executing git pull."
 if [ "${HUTB_CONTENT_CACHE:-0}" = "1" ]; then
   # CI 里 Content 是指向本机共享缓存的软链，不能被 git 改动
   echo "  Content 使用共享缓存，跳过 git 拉取"
 elif [ -d "$CONTENT_PATH/.git" ]; then
   cd "$CONTENT_PATH"
   git fetch --all
   git reset --hard origin/master
   git pull
   git lfs pull
 else
   # 不是独立 git 仓库：直接执行 git reset --hard 会破坏主仓库的工作区
   echo "  Content 已存在但不是独立 git 仓库，跳过 git 拉取"
 fi
fi


if ${BUILD_STREETMAP} ; then
  log "Downloading STREETMAP plugin."
  if ${GIT_PULL} ; then
    if [ ! -d ${CARLAUE4_STREETMAP_FOLDER} ] ; then
      git clone -b ${STREETMAP_BRANCH} ${STREETMAP_REPO} ${CARLAUE4_STREETMAP_FOLDER}
    fi
    cd ${CARLAUE4_STREETMAP_FOLDER}
    # HEAD 已在目标 commit 就不联网：服务器出口对 github.com 偶发 DNS 劫持，
    # 一次 fetch 失败就会让整个 job 失败，而插件 commit 是固定的
    if [ "$(git rev-parse HEAD 2>/dev/null)" = "${CURRENT_STREETMAP_COMMIT}" ]; then
      log "StreetMap already at ${CURRENT_STREETMAP_COMMIT}, skipping fetch."
    else
      git fetch || { sleep 10; git fetch; } || { sleep 30; git fetch; } || true
      git checkout ${CURRENT_STREETMAP_COMMIT} || true
    fi
  fi
fi

# ==============================================================================
# -- Build airsim -------------------------------------------------------------
# ==============================================================================

if [ "$BUILD_AIR" = "true" ]; then
    if [ -d "$AIR_BUILD_PATH/Unreal/Plugins/AirSim" ]; then
        cd "$AIR_BUILD_PATH"
        git fetch --all
        git reset --hard origin/$AIR_BRANCH
        git pull
    else 
        echo "Air cache directory: $CACHE_DIR/AirSim"
        if [ -d "$CACHE_DIR/AirSim" ]; then
           cp -a "$CACHE_DIR/AirSim" "$AIR_BUILD_PATH"
        else 
           git clone -b "$AIR_BRANCH" "$AIR_REPO" "$AIR_BUILD_PATH"
	      fi
    fi
    cd "$AIR_BUILD_PATH"
    echo "Current dir: $(pwd)"

    # 资产优先用 dependencies_u（工蜂）里的缓存，避免每次从 GitHub 慢速下载。
    # 预先解压出 SUV/v1.2.0 目录后，AirSim 的 setup.sh 会跳过下载分支。
    CAR_ASSETS_CACHE="$ROOT_PATH/Build/dependencies/Plugins/car_assets.zip"
    SUV_TARGET="$AIR_BUILD_PATH/Unreal/Plugins/AirSim/Content/VehicleAdv/SUV/v1.2.0"
    if [ ! -d "$SUV_TARGET" ] && [ -f "$CAR_ASSETS_CACHE" ]; then
        echo "Using cached car_assets.zip: $CAR_ASSETS_CACHE"
        if ! unzip -q "$CAR_ASSETS_CACHE" -d "$AIR_BUILD_PATH/Unreal/Plugins/AirSim/Content/VehicleAdv"; then
            echo "Warning: failed to unzip $CAR_ASSETS_CACHE, falling back to download"
            rm -rf "$SUV_TARGET"
        fi
    fi
    
    # Build AirSim
    # read -p "press enter to continue ..."
    if [ "${HUTB_UBUNTU_2404:-0}" = "1" ]; then
      # 24.04：AirSim 默认用 g++/libstdc++，与 UE4 插件使用的 libc++ 的 ABI 不兼容，
      # 改成引擎自带 clang + libc++ + sysroot
      export CFLAGS="-stdlib=libc++ -isystem ${HUTB_LIBCXX_INC} --sysroot=${HUTB_UE4_SDK}"
      export CXXFLAGS="${CFLAGS}"
      export LDFLAGS="-stdlib=libc++ -L${HUTB_LIBCXX_LIB} --sysroot=${HUTB_UE4_SDK}"
      sed -i -e "s|^export CC=.*|export CC=\"${HUTB_UE4_BIN}/clang\"|" \
             -e "s|^export CXX=.*|export CXX=\"${HUTB_UE4_BIN}/clang++\"|" setup.sh
      sed -i "s|export CC=.*|export CC=\"${HUTB_UE4_BIN}/clang\"|g; s|export CXX=.*|export CXX=\"${HUTB_UE4_BIN}/clang++\"|g" build.sh
    fi
    # 绕过代理，以解决通过代理失败的外部下载（例如 gitlab.com SSL）问题
    env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY ./setup.sh
    if [ "${HUTB_UBUNTU_2404:-0}" = "1" ]; then
      # 24.04：MavLinkTest 用 libc++ 链接时找不到 -lc++，CI 不需要它
      sed -i 's|^add_subdirectory("MavLinkTest")|# MavLinkTest disabled in CI (libc++ link failure)|' \
        "$AIR_BUILD_PATH/cmake/MavLinkCom/CMakeLists.txt" || true
    fi
    ./build.sh 
    # cp -a 在目标已存在时会拷成 AirSim/AirSim/（套娃），且跨 run / 多次调用存在竞态；
    # 改为镜像同步：目标中多出来的文件（含嵌套目录）一律删除，结果始终与源一致
    mkdir -p "$AIR_PLUGIN_PATH"
    # Binaries/Intermediate/Saved 是 UE 编译产物（AirSim 源码里没有），必须排除在镜像删除之外，
    # 否则会删掉 libUE4Editor-AirSim.so，打包 cook 时报 Unable to load module 'AirSim'
    # （20.04 的 make package 与 24.04 的 UPLOAD=true 都会踩到）。
    rsync -a --delete \
      --exclude='/Binaries/' \
      --exclude='/Intermediate/' \
      --exclude='/Saved/' \
      "$AIR_BUILD_PATH/Unreal/Plugins/AirSim/" "$AIR_PLUGIN_PATH/"

    if [ "${HUTB_UBUNTU_2404:-0}" = "1" ]; then
      # 24.04：AirSim.Build.cs 的 rpclib 去重与异常运行时统一
      python3 - "$CARLA_PLUGINS_PATH/AirSim/Source/AirSim.Build.cs" <<'PY'
import io, sys
p = sys.argv[1]
s = io.open(p, encoding='utf-8').read()
if 'rpclib 由 CarlaDependencies 提供' not in s:
    old = ('                LoadAirSimDependency(Target, "rpclib", "rpc");\n'
           '                break;\n\n            case CompileMode.CppCompileNoRpc:')
    new = ('                // rpclib 由 CarlaDependencies 提供（libc++ 版），避免两份 librpc.a 重复符号\n'
           '                // LoadAirSimDependency(Target, "rpclib", "rpc");\n'
           '                break;\n\n            case CompileMode.CppCompileNoRpc:')
    if old in s:
        s = s.replace(old, new, 1)
        print('AirSim.Build.cs：rpclib 去重已写入')
    else:
        print('警告：AirSim.Build.cs 的 rpclib 锚点未命中')
if '不再链接系统 libstdc++' not in s:
    # AirSim 在 Linux 分支强制 -lstdc++ -lsupc++，会把系统 libstdc++ 的
    # __cxa_throw/__cxa_rethrow 抢先绑定到 exe，而引擎其余代码用自带 libc++abi，
    # 两套异常运行时混用会让 Cesium 抛异常时 std::terminate。
    old2 = ('\t\t\t// needed when packaging\n'
            '\t\t\tPublicAdditionalLibraries.Add("stdc++");\n'
            '\t\t\tPublicAdditionalLibraries.Add("supc++");\n')
    new2 = ('\t\t\t// 24.04：不再链接系统 libstdc++/libsupc++，\n'
            '\t\t\t// 统一使用引擎自带 libc++abi，避免异常运行时混用\n')
    if old2 in s:
        s = s.replace(old2, new2, 1)
        print('AirSim.Build.cs：stdc++/supc++ 已移除')
    else:
        print('警告：AirSim.Build.cs 的 stdc++ 锚点未命中')
io.open(p, 'w', encoding='utf-8').write(s)
PY
      # UBT 会把链接命令缓存进 Makefile.bin，删掉才能按新的 Build.cs 重新生成
      find Unreal/CarlaUE4/Intermediate/Build/Linux -name 'Makefile.bin' -delete 2>/dev/null || true
    fi

    # Linux 区分大小写：AirSim 的 SensorFusionSubsystem.cpp 引用了
    # HAL/PlatformFileManager.h，UE4.26 实际头文件是 HAL/PlatformFilemanager.h
    for f in \
        "$AIR_PLUGIN_PATH/Source/SensorFusionSubsystem.cpp" \
        "$AIR_PLUGIN_PATH/AirSim/Source/SensorFusionSubsystem.cpp"; do
        if [ -f "$f" ]; then
            sed -i 's#HAL/PlatformFileManager.h#HAL/PlatformFilemanager.h#g' "$f"
        fi
    done
fi




log "StreetMap Success!"