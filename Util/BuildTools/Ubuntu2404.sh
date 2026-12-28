#! /bin/bash
# Ubuntu 24.04 构建适配（由 Environment.sh 统一 source，其它系统不受影响）
#
# 24.04 的系统工具链与 UE4 4.26 自带工具链不兼容：
#   - 系统 clang 找不到引擎自带的 libc++10 头文件，且系统 libc++ 是 18 版；
#   - 引擎自带的 ld（bfd 2.30）读不了 glibc 2.39 的 .relr.dyn 段；
#   - 系统 libstdc++ / libc++18 与插件使用的 libc++10 的 ABI 不一致。
# 因此 24.04 上统一改用引擎自带 clang / ld.lld / libc++，具体分支见各构建脚本。
#
# 这里只做版本识别和路径定义，不修改任何文件；需要在 CI 里做的一次性准备
# （mono、clang 包装、ld 替换）放在 Util/BuildTools/CI.sh 的 prepare 里。

HUTB_UBUNTU_2404=0
if [ -r /etc/os-release ]; then
  . /etc/os-release
  if [ "${ID:-}" = "ubuntu" ] && [ "${VERSION_ID:-}" = "24.04" ]; then
    HUTB_UBUNTU_2404=1
  fi
fi

if [ "${HUTB_UBUNTU_2404}" = "1" ]; then
  : "${UE4_ROOT:=$HOME/UnrealEngine_4.26}"
  # 引擎自带的 clang 10 与 sysroot
  HUTB_UE4_SDK="${UE4_ROOT}/Engine/Extras/ThirdPartyNotUE/SDKs/HostLinux/Linux_x64/v17_clang-10.0.1-centos7/x86_64-unknown-linux-gnu"
  HUTB_UE4_BIN="${HUTB_UE4_SDK}/bin"
  # 引擎自带的 libc++10
  HUTB_LIBCXX_INC="${UE4_ROOT}/Engine/Source/ThirdParty/Linux/LibCxx/include/c++/v1"
  HUTB_LIBCXX_LIB="${UE4_ROOT}/Engine/Source/ThirdParty/Linux/LibCxx/lib/Linux/x86_64-unknown-linux-gnu"
fi
