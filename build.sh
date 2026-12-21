#!/bin/bash

# -e: 出错退出; -u: 未定义变量报错; -o pipefail: 管道中任一命令失败即失败
# 调试时可在命令行追加: bash -x build.sh ...
set -euo pipefail

# 引入源码版本/校验/下载/解包定义（sources.sh 与本脚本同目录）
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/sources.sh"

ARCH=x86_64
CRT=${1:-ucrt}
UARCH=${2:-v2}

JOBS=${JOBS:-$(nproc 2>/dev/null || echo 4)}

EXTRA_CRT_ARGS=""
EXTRA_GCC_ARGS=""
BINUTILS_EXTRA=""
GDB_EXTRA=""
GCC_ARCH_ARGS=""
GCC_OPT_FLAGS="-O2"

if [ "${CRT}" == "ucrt" ]; then
  EXTRA_CRT_ARGS="--with-default-msvcrt=ucrt"
elif [ "${CRT}" == "msvcrt" ]; then
  EXTRA_CRT_ARGS="--with-default-msvcrt=msvcrt-os"
else
  echo "Unsupported CRT: ${CRT} (use ucrt|msvcrt)" >&2
  exit 1
fi

if [ "${UARCH}" == "v2" ]; then
  EXTRA_CRT_ARGS="${EXTRA_CRT_ARGS} --disable-lib32"
  EXTRA_GCC_ARGS="--enable-seh-exceptions"
  BINUTILS_EXTRA="--enable-64-bit-bfd"
  GDB_EXTRA="--enable-64-bit-bfd"
  GCC_ARCH_ARGS='--with-arch=x86-64-v2 --with-tune=generic'
  GCC_OPT_FLAGS="-O2"
elif [ "${UARCH}" == "v3" ]; then
  EXTRA_CRT_ARGS="${EXTRA_CRT_ARGS} --disable-lib32"
  EXTRA_GCC_ARGS="--enable-seh-exceptions"
  BINUTILS_EXTRA="--enable-64-bit-bfd"
  GDB_EXTRA="--enable-64-bit-bfd"
  GCC_ARCH_ARGS='--with-arch=x86-64-v3 --with-tune=generic'
  GCC_OPT_FLAGS="-O3"
else
  echo "Unsupported UARCH: ${UARCH} (use v2|v3)" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# 核心组件缓存 key：只包含核心组件版本和影响 core 产物的参数
# GDB/CMake/Ninja/Make 的版本变化不影响此 key
# ---------------------------------------------------------------------------
CORE_BUILD_ID="$(cat <<EOF | sha256sum | cut -d' ' -f1
GCC=${GCC_VERSION}
BINUTILS=${BINUTILS_VERSION}
MINGW=${MINGW_VERSION}
GMP=${GMP_VERSION}
MPFR=${MPFR_VERSION}
MPC=${MPC_VERSION}
ISL=${ISL_VERSION}
ZSTD=${ZSTD_VERSION}
EXPAT=${EXPAT_VERSION}
XXHASH=${XXHASH_VERSION}
CRT=${CRT}
UARCH=${UARCH}
GCC_OPT_FLAGS=${GCC_OPT_FLAGS}
EOF
)"

# ---------------------------------------------------------------------------
# 工具软件缓存 key：只包含 GDB/CMake/Ninja/Make 的版本和影响其产物的参数
# 核心组件变化不影响此 key
# ---------------------------------------------------------------------------
TOOLS_BUILD_ID="$(cat <<EOF | sha256sum | cut -d' ' -f1
GDB=${GDB_VERSION}
CMAKE=${CMAKE_VERSION}
NINJA=${NINJA_VERSION}
MAKE=${MAKE_VERSION}
CCACHE=${CCACHE_VERSION}
CRT=${CRT}
UARCH=${UARCH}
EOF
)"

NAME=${ARCH}-${GCC_VERSION}-${MINGW_VERSION}-posix-seh-${CRT}-${UARCH}
TARGET=${ARCH}-w64-mingw32

# 统一 mkdir + pushd 模式
function pushd_build()
{
  mkdir -p "$1" && pushd "$1"
}

# 运行命令并把输出写入日志；失败时打印日志尾部并退出
function run_logged()
{
  local log="$1"; shift
  echo ">>> $* (log: ${log})"
  if ! "$@" >"${log}" 2>&1; then
    echo "!!! failed: $*" >&2
    echo "----- tail of ${log} -----" >&2
    tail -n 100 "${log}" >&2
    exit 1
  fi
}

# by default place output in current folder
OUTPUT="${OUTPUT:-$(pwd)}"

# place where source code is downloaded & unpacked
SOURCE="$(pwd)/source"

# place where build for specific target is done
BUILD="$(pwd)/build-${CRT}/${TARGET}"

# place where bootstrap compiler is built
BOOTSTRAP="$(pwd)/bootstrap-${CRT}/${TARGET}"

# place where build dependencies are installed
PREFIX="$(pwd)/prefix-${CRT}/${TARGET}"

# final installation folder
FINAL="$(pwd)/${NAME}"

# 日志目录 (供 run_logged 使用, 也供 CI 失败时上传)
LOG_DIR="$(pwd)/logs/${UARCH}-${CRT}"
mkdir -p "${LOG_DIR}"

# 下载并解包全部源码到 SOURCE
download_all "${SOURCE}"

# 无论是否跳过 cross 阶段，交叉编译器都必须在 PATH 中
export PATH="${BOOTSTRAP}/bin:${PATH}"

# ---------------------------------------------------------------------------
# 阶段 A + B: bootstrap 交叉编译器 + 交叉依赖库
# ---------------------------------------------------------------------------
CROSS_STAMP="${PREFIX}/.cross-complete"
CROSS_READY=0
if [ -f "${CROSS_STAMP}" ] \
   && [ "$(cat "${CROSS_STAMP}")" = "${CORE_BUILD_ID}" ] \
   && [ -x "${BOOTSTRAP}/bin/${TARGET}-gcc" ] \
   && [ -d "${PREFIX}/lib" ]; then
  echo ">>> cross toolchain already built (core id match), skipping bootstrap + dependencies"
  CROSS_READY=1
fi

if [ "${CROSS_READY}" -eq 0 ]; then

pushd_build "${BUILD}/x-binutils"
run_logged "${LOG_DIR}/x-binutils-configure.log" \
  "${SOURCE}/binutils-${BINUTILS_VERSION}/configure" \
  --prefix="${BOOTSTRAP}"                        \
  --with-sysroot="${BOOTSTRAP}"                  \
  --target="${TARGET}"                           \
  --disable-plugins                              \
  --disable-nls                                  \
  --disable-shared                               \
  --enable-static                                \
  --disable-multilib                             \
  --disable-werror                               \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/x-binutils.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/x-binutils-install.log" make install
popd

pushd_build "${BUILD}/x-mingw-w64-headers"
run_logged "${LOG_DIR}/x-headers-configure.log" \
  "${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-headers/configure" \
  --prefix="${BOOTSTRAP}"                                           \
  --host="${TARGET}"                                                \
  --with-default-win32-winnt=0x0A00                                 \
  ${EXTRA_CRT_ARGS}
run_logged "${LOG_DIR}/x-headers.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/x-headers-install.log" make install
ln -sTf "${BOOTSTRAP}" "${BOOTSTRAP}/mingw"
popd

pushd_build "${BUILD}/x-gcc"
run_logged "${LOG_DIR}/x-gcc-configure.log" \
  "${SOURCE}/gcc-${GCC_VERSION}/configure" \
  --prefix="${BOOTSTRAP}"                \
  --with-sysroot="${BOOTSTRAP}"          \
  --target="${TARGET}"                   \
  --enable-static                        \
  --disable-shared                       \
  --disable-lto                          \
  --disable-nls                          \
  --disable-multilib                     \
  --disable-werror                       \
  --disable-libgomp                      \
  --enable-tls                           \
  --enable-languages=c,c++               \
  --enable-threads=posix                 \
  --enable-checking=release              \
  --enable-large-address-aware           \
  --enable-libstdcxx-threads             \
  --disable-libstdcxx-pch                \
  --disable-libstdcxx-verbose            \
  --disable-bootstrap                    \
  CFLAGS="${GCC_OPT_FLAGS}"              \
  CXXFLAGS="${GCC_OPT_FLAGS}"            \
  LDFLAGS="-static"                      \
  ${EXTRA_GCC_ARGS}
run_logged "${LOG_DIR}/x-gcc.log" make -j"${JOBS}" all-gcc
run_logged "${LOG_DIR}/x-gcc-install-gcc.log" make install-gcc
popd

pushd_build "${BUILD}/x-mingw-w64-crt"
run_logged "${LOG_DIR}/x-crt-configure.log" \
  "${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-crt/configure" \
  --prefix="${BOOTSTRAP}"                                       \
  --with-sysroot="${BOOTSTRAP}"                                 \
  --host="${TARGET}"                                            \
  --disable-dependency-tracking                                 \
  LDFLAGS="-static"                                             \
  --enable-warnings=0                                           \
  ${EXTRA_CRT_ARGS}
run_logged "${LOG_DIR}/x-crt.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/x-crt-install.log" make install
popd

pushd_build "${BUILD}/x-mingw-w64-winpthreads"
# 注意: winpthreads 的 configure 不认识 --with-default-msvcrt, 不传 EXTRA_CRT_ARGS
run_logged "${LOG_DIR}/x-winpthreads-configure.log" \
  "${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-libraries/winpthreads/configure" \
  --prefix="${BOOTSTRAP}"                    \
  --with-sysroot="${BOOTSTRAP}"              \
  --host="${TARGET}"                         \
  --disable-dependency-tracking              \
  --enable-static                            \
  --disable-shared                           \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/x-winpthreads.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/x-winpthreads-install.log" make install
popd

pushd "${BUILD}/x-gcc"
run_logged "${LOG_DIR}/x-gcc-all.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/x-gcc-all-install.log" make install
popd

pushd_build "${BUILD}/zstd"
run_logged "${LOG_DIR}/zstd-configure.log" \
  cmake "${SOURCE}/zstd-${ZSTD_VERSION}/build/cmake" \
  -G Ninja                                       \
  -DCMAKE_BUILD_TYPE=Release                     \
  -DCMAKE_SYSTEM_NAME=Windows                    \
  -DCMAKE_INSTALL_PREFIX="${PREFIX}"             \
  -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER      \
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY       \
  -DCMAKE_C_COMPILER="${TARGET}-gcc"             \
  -DCMAKE_CXX_COMPILER="${TARGET}-g++"           \
  -DCMAKE_EXE_LINKER_FLAGS="-s"                  \
  -DZSTD_BUILD_STATIC=ON                         \
  -DZSTD_BUILD_SHARED=OFF                        \
  -DZSTD_BUILD_PROGRAMS=OFF                      \
  -DZSTD_BUILD_CONTRIB=OFF                       \
  -DZSTD_BUILD_TESTS=OFF
run_logged "${LOG_DIR}/zstd.log" ninja -j"${JOBS}"
run_logged "${LOG_DIR}/zstd-install.log" ninja install
popd

pushd_build "${BUILD}/gmp"
run_logged "${LOG_DIR}/gmp-configure.log" \
  "${SOURCE}/gmp-${GMP_VERSION}/configure" \
  --prefix="${PREFIX}"                   \
  --host="${TARGET}"                     \
  --disable-shared                       \
  --enable-static                        \
  --enable-fat                           \
  CC="${TARGET}-gcc"                     \
  LDFLAGS="-static"                      \
  CFLAGS="-O2 -std=gnu17"
run_logged "${LOG_DIR}/gmp.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/gmp-install.log" make install
popd

pushd_build "${BUILD}/mpfr"
run_logged "${LOG_DIR}/mpfr-configure.log" \
  "${SOURCE}/mpfr-${MPFR_VERSION}/configure" \
  --prefix="${PREFIX}"                     \
  --host="${TARGET}"                       \
  --disable-shared                         \
  --enable-static                          \
  LDFLAGS="-static"                        \
  --with-gmp-build="${BUILD}/gmp"
run_logged "${LOG_DIR}/mpfr.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/mpfr-install.log" make install
popd

pushd_build "${BUILD}/mpc"
run_logged "${LOG_DIR}/mpc-configure.log" \
  "${SOURCE}/mpc-${MPC_VERSION}/configure" \
  --prefix="${PREFIX}"                   \
  --host="${TARGET}"                     \
  --disable-shared                       \
  --enable-static                        \
  LDFLAGS="-static"                      \
  --with-gmp="${PREFIX}"                 \
  --with-mpfr="${PREFIX}"
run_logged "${LOG_DIR}/mpc.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/mpc-install.log" make install
popd

pushd_build "${BUILD}/isl"
run_logged "${LOG_DIR}/isl-configure.log" \
  "${SOURCE}/isl-${ISL_VERSION}/configure" \
  --prefix="${PREFIX}"                   \
  --host="${TARGET}"                     \
  --disable-shared                       \
  --enable-static                        \
  LDFLAGS="-static"                      \
  --with-gmp-prefix="${PREFIX}"
run_logged "${LOG_DIR}/isl.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/isl-install.log" make install
popd

pushd_build "${BUILD}/expat"
run_logged "${LOG_DIR}/expat-configure.log" \
  "${SOURCE}/expat-${EXPAT_VERSION}/configure" \
  --prefix="${PREFIX}"                       \
  --host="${TARGET}"                         \
  --disable-shared                           \
  --enable-static                            \
  --without-examples                         \
  --without-tests                            \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/expat.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/expat-install.log" make install
popd

pushd_build "${BUILD}/xxHash"
run_logged "${LOG_DIR}/xxHash-configure.log" \
  cmake "${SOURCE}/xxHash-${XXHASH_VERSION}/build/cmake" \
  -G Ninja                                       \
  -DCMAKE_BUILD_TYPE=Release                     \
  -DCMAKE_SYSTEM_NAME=Windows                    \
  -DCMAKE_INSTALL_PREFIX="${PREFIX}"             \
  -DCMAKE_C_COMPILER="${TARGET}-gcc"             \
  -DCMAKE_CXX_COMPILER="${TARGET}-g++"           \
  -DCMAKE_EXE_LINKER_FLAGS="-s"                  \
  -DXXHASH_BUILD_XXHSUM=OFF                      \
  -DBUILD_SHARED_LIBS=OFF                        \
  -DDISPATCH=ON
run_logged "${LOG_DIR}/xxHash.log" ninja -j"${JOBS}"
run_logged "${LOG_DIR}/xxHash-install.log" ninja install
popd

# 标记 cross 阶段完成（写入 CORE_BUILD_ID，供下次校验）
echo "${CORE_BUILD_ID}" > "${CROSS_STAMP}"
echo ">>> cross toolchain build complete"

fi

# ---------------------------------------------------------------------------
# 阶段 C 核心部分: final binutils / mingw headers+crt / gcc / winpthreads
# ---------------------------------------------------------------------------
FINAL_CORE_STAMP="${FINAL}/.final-core-complete"
FINAL_CORE_READY=0

# 同时接受无后缀和 .exe 后缀的 gcc
if [ -f "${FINAL_CORE_STAMP}" ] \
   && [ "$(cat "${FINAL_CORE_STAMP}")" = "${CORE_BUILD_ID}" ] \
   && { [ -x "${FINAL}/bin/${TARGET}-gcc" ] || [ -x "${FINAL}/bin/${TARGET}-gcc.exe" ]; }; then
  echo ">>> final core already built (core id match), skipping binutils/mingw/gcc"
  FINAL_CORE_READY=1
fi

if [ "${FINAL_CORE_READY}" -eq 0 ]; then

pushd_build "${BUILD}/binutils"
run_logged "${LOG_DIR}/binutils-configure.log" \
  "${SOURCE}/binutils-${BINUTILS_VERSION}/configure" \
  --prefix="${FINAL}"                              \
  --with-sysroot="${FINAL}"                        \
  --host="${TARGET}"                               \
  --target="${TARGET}"                             \
  --enable-lto                                   \
  --disable-shared                               \
  --enable-static                                \
  --enable-plugins                               \
  --disable-nls                                  \
  --disable-multilib                             \
  --disable-werror                               \
  --with-gmp="${PREFIX}"                         \
  --with-mpfr="${PREFIX}"                        \
  --with-mpc="${PREFIX}"                         \
  --with-isl="${PREFIX}"                         \
  --with-zstd="${PREFIX}"                        \
  ${BINUTILS_EXTRA}                              \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/binutils.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/binutils-install.log" make install
popd

pushd_build "${BUILD}/mingw-w64-headers"
run_logged "${LOG_DIR}/headers-configure.log" \
  "${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-headers/configure" \
  --prefix="${FINAL}/${TARGET}"                                   \
  --host="${TARGET}"                                              \
  --with-default-win32-winnt=0x0A00                               \
  ${EXTRA_CRT_ARGS}
run_logged "${LOG_DIR}/headers.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/headers-install.log" make install
ln -sTf "${FINAL}/${TARGET}" "${FINAL}/mingw"
popd

pushd_build "${BUILD}/mingw-w64-crt"
run_logged "${LOG_DIR}/crt-configure.log" \
  "${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-crt/configure" \
  --prefix="${FINAL}/${TARGET}"                               \
  --with-sysroot="${FINAL}/${TARGET}"                         \
  --host="${TARGET}"                                          \
  --disable-dependency-tracking                               \
  --enable-warnings=0                                         \
  LDFLAGS="-static"                                           \
  ${EXTRA_CRT_ARGS}
run_logged "${LOG_DIR}/crt.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/crt-install.log" make install
popd

pushd_build "${BUILD}/gcc"
run_logged "${LOG_DIR}/gcc-configure.log" \
  "${SOURCE}/gcc-${GCC_VERSION}/configure" \
  --prefix="${FINAL}"                  \
  --with-sysroot="${FINAL}"            \
  --target="${TARGET}"                 \
  --host="${TARGET}"                   \
  --disable-dependency-tracking        \
  --disable-nls                        \
  --disable-multilib                   \
  --disable-werror                     \
  --disable-shared                     \
  --enable-static                      \
  --enable-lto                         \
  --enable-tls                         \
  --enable-languages=c,c++,lto         \
  --enable-libgomp                     \
  --enable-threads=posix               \
  --enable-checking=release            \
  --enable-mingw-wildcard              \
  --enable-large-address-aware         \
  --enable-libstdcxx-threads           \
  --disable-libstdcxx-pch              \
  --disable-libstdcxx-verbose          \
  --disable-win32-registry             \
  ${GCC_ARCH_ARGS}                     \
  ${EXTRA_GCC_ARGS}                    \
  CFLAGS="${GCC_OPT_FLAGS}"            \
  CXXFLAGS="${GCC_OPT_FLAGS}"          \
  LDFLAGS="-static"                    \
  --with-gmp="${PREFIX}"               \
  --with-mpfr="${PREFIX}"              \
  --with-mpc="${PREFIX}"               \
  --with-isl="${PREFIX}"               \
  --with-zstd="${PREFIX}"
run_logged "${LOG_DIR}/gcc.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/gcc-install.log" make install
popd

pushd_build "${BUILD}/mingw-w64-winpthreads"
run_logged "${LOG_DIR}/winpthreads-configure.log" \
  "${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-libraries/winpthreads/configure" \
  --prefix="${FINAL}/${TARGET}"            \
  --with-sysroot="${FINAL}/${TARGET}"      \
  --host="${TARGET}"                       \
  --disable-dependency-tracking            \
  --disable-shared                         \
  --enable-static                          \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/winpthreads.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/winpthreads-install.log" make install
popd

# 标记 final core 完成（写入 CORE_BUILD_ID，供下次校验）
echo "${CORE_BUILD_ID}" > "${FINAL_CORE_STAMP}"
echo ">>> final core build complete"

fi

# ---------------------------------------------------------------------------
# 阶段 C 工具部分: GDB / Make / CMake / Ninja
# 工具软件版本不变时跳过，版本变化时重建
# ---------------------------------------------------------------------------
TOOLS_STAMP="${FINAL}/.tools-complete"
TOOLS_READY=0

if [ -f "${TOOLS_STAMP}" ] \
   && [ "$(cat "${TOOLS_STAMP}")" = "${TOOLS_BUILD_ID}" ] \
   && [ -x "${FINAL}/bin/gdb.exe" ]; then
  echo ">>> tools already built (tools id match), skipping gdb/make/cmake/ninja"
  TOOLS_READY=1
fi

if [ "${TOOLS_READY}" -eq 0 ]; then

pushd_build "${BUILD}/gdb"
run_logged "${LOG_DIR}/gdb-configure.log" \
  "${SOURCE}/gdb-${GDB_VERSION}/configure" \
  --prefix="${FINAL}"                    \
  --host="${TARGET}"                     \
  --disable-werror                       \
  --disable-source-highlight             \
  --with-static-standard-libraries       \
  --with-libexpat-prefix="${PREFIX}"     \
  --with-gmp="${PREFIX}"                 \
  --with-mpfr="${PREFIX}"                \
  --with-isl="${PREFIX}"                 \
  --with-mpc="${PREFIX}"                 \
  --with-zstd="${PREFIX}"                \
  ${GDB_EXTRA}                           \
  CFLAGS="-O2"                           \
  CXXFLAGS="-O2 -D_WIN32_WINNT=0x0A00"   \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/gdb.log" make -j"${JOBS}"
# 不依赖 .libs 目录, 直接从构建树中查找
find . \( -name 'gdb.exe' -o -name 'gdbserver.exe' \) -print0 | \
  xargs -0 -r -I{} cp {} "${FINAL}/bin/"
popd

pushd_build "${BUILD}/make"
run_logged "${LOG_DIR}/make-configure.log" \
  "${SOURCE}/make-${MAKE_VERSION}/configure" \
  --prefix="${FINAL}"                      \
  --host="${TARGET}"                       \
  --program-prefix=mingw32-                \
  --disable-nls                            \
  --disable-rpath                          \
  --enable-case-insensitive-file-system    \
  LDFLAGS="-static"                        \
  CFLAGS="-O2 -std=gnu17"
run_logged "${LOG_DIR}/make.log" make -j"${JOBS}"
run_logged "${LOG_DIR}/make-install.log" make install
popd

pushd_build "${BUILD}/cmake"
run_logged "${LOG_DIR}/cmake-configure.log" \
  cmake "${SOURCE}/cmake-${CMAKE_VERSION}"       \
  -G Ninja                                       \
  -DCMAKE_BUILD_TYPE=Release                     \
  -DCMAKE_SYSTEM_NAME=Windows                    \
  -DCMAKE_INSTALL_PREFIX="${FINAL}"              \
  -DCMAKE_DATA_DIR=share/cmake-4                 \
  -DCMAKE_DOC_DIR=share/cmake-4/doc              \
  -DCMAKE_MAN_DIR=share/cmake-4/man              \
  -DCMAKE_INFO_DIR=share/cmake-4/info            \
  -DCMAKE_C_COMPILER="${TARGET}-gcc"             \
  -DCMAKE_CXX_COMPILER="${TARGET}-g++"           \
  -DCMAKE_RC_COMPILER="${TARGET}-windres"        \
  -DCMAKE_EXE_LINKER_FLAGS="-s"                  \
  -DCMAKE_BOOTSTRAP=ON                           \
  -DBUILD_TESTING=OFF
run_logged "${LOG_DIR}/cmake-build.log" ninja -j"${JOBS}"
run_logged "${LOG_DIR}/cmake-install.log" ninja install
popd

pushd_build "${BUILD}/ninja"
run_logged "${LOG_DIR}/ninja-configure.log" \
  cmake "${SOURCE}/ninja-${NINJA_VERSION}"       \
  -G Ninja                                       \
  -DCMAKE_BUILD_TYPE=Release                     \
  -DCMAKE_SYSTEM_NAME=Windows                    \
  -DCMAKE_INSTALL_PREFIX="${FINAL}"              \
  -DCMAKE_C_COMPILER="${TARGET}-gcc"             \
  -DCMAKE_CXX_COMPILER="${TARGET}-g++"           \
  -DCMAKE_EXE_LINKER_FLAGS="-s"                  \
  -DBUILD_TESTING=OFF
run_logged "${LOG_DIR}/ninja-build.log" ninja -j"${JOBS}"
run_logged "${LOG_DIR}/ninja-install.log" ninja install
popd

pushd_build "${BUILD}/ccache"
run_logged "${LOG_DIR}/ccache-configure.log" \
  cmake "${SOURCE}/ccache-${CCACHE_VERSION}"     \
  -G Ninja                                       \
  -DCMAKE_BUILD_TYPE=Release                     \
  -DCMAKE_SYSTEM_NAME=Windows                    \
  -DCMAKE_INSTALL_PREFIX="${FINAL}"              \
  -DCMAKE_C_COMPILER="${TARGET}-gcc"             \
  -DCMAKE_CXX_COMPILER="${TARGET}-g++"           \
  -DCMAKE_EXE_LINKER_FLAGS="-s"                  \
  -DCMAKE_FIND_ROOT_PATH="${PREFIX}"             \
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY       \
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY       \
  -DCCACHE_DEV_MODE=OFF                          \
  -DDEPS=LOCAL                                   \
  -DREDIS_STORAGE_BACKEND=OFF                    \
  -DHTTP_STORAGE_BACKEND=OFF                     \
  -DSTATIC_LINK=ON                               \
  -DENABLE_TESTING=OFF                           \
  -DENABLE_DOCUMENTATION=OFF                     \
  -DENABLE_BENCHMARKS=OFF                        \
  -DENABLE_IPO=ON
run_logged "${LOG_DIR}/ccache-build.log" ninja -j"${JOBS}"
run_logged "${LOG_DIR}/ccache-install.log" ninja install
popd

# 标记 tools 完成（写入 TOOLS_BUILD_ID，供下次校验）
echo "${TOOLS_BUILD_ID}" > "${TOOLS_STAMP}"
echo ">>> tools build complete"

fi

# ---------------------------------------------------------------------------
# 清理与打包
# ---------------------------------------------------------------------------
# 有意保留 target-prefixed 的 binutils 包装 (如 ${TARGET}-ld 等),
# 仅删除不需要的 ld.bfd.exe 副本
rm -rf "${FINAL}/bin/ld.bfd.exe" "${FINAL}/${TARGET}/bin/ld.bfd.exe"
rm -rf "${FINAL}/share/cmake-4/doc"     \
       "${FINAL}/share/cmake-4/man"     \
       "${FINAL}/share/cmake-4/Help"    \
       "${FINAL}/share/bash-completion" \
       "${FINAL}/share/emacs"           \
       "${FINAL}/share/vim"             \
       "${FINAL}/share/aclocal"

# 仅 strip 可执行文件与 DLL; 不 strip .o/.a (可能破坏归档/调试信息)
find "${FINAL}" -type f -name '*.exe' -print0 | \
  xargs -0 -r "${TARGET}-strip" --strip-unneeded

find "${FINAL}" -type f -name '*.dll' -print0 | \
  xargs -0 -r "${TARGET}-strip" --strip-unneeded

rm -f "${FINAL}/mingw"

# 优先 7zr, 兼容只装了 7za/7zz/7z 的环境
# 排除缓存标记文件 .final-core-complete 和 .tools-complete,
# 它们只供下次构建判断跳过, 不应进入最终产物
SEVENZ="$(command -v 7zr || command -v 7za || command -v 7zz || command -v 7z || true)"
if [ -z "${SEVENZ}" ]; then
  echo "7z/7za/7zr/7zz not found, skipping archive creation" >&2
else
  "${SEVENZ}" a -mx9 -mqs=on -mmt=on "${OUTPUT}/${NAME}.7z" "${FINAL}" \
    -xr'!.final-core-complete' \
    -xr'!.tools-complete'
fi

if [[ -v GITHUB_OUTPUT ]]; then
  echo "GCC_VERSION=${GCC_VERSION}"             >>"${GITHUB_OUTPUT}"
  echo "MINGW_VERSION=${MINGW_VERSION}"         >>"${GITHUB_OUTPUT}"
  echo "GDB_VERSION=${GDB_VERSION}"             >>"${GITHUB_OUTPUT}"
  echo "BINUTILS_VERSION=${BINUTILS_VERSION}"   >>"${GITHUB_OUTPUT}"
  echo "MAKE_VERSION=${MAKE_VERSION}"           >>"${GITHUB_OUTPUT}"
  echo "UARCH=${UARCH}"                         >>"${GITHUB_OUTPUT}"
  echo "CRT=${CRT}"                             >>"${GITHUB_OUTPUT}"
  echo "ARCHIVE_NAME=${NAME}.7z"                >>"${GITHUB_OUTPUT}"
fi
