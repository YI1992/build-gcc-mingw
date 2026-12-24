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
# 核心组件缓存 key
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

NAME=${ARCH}-${GCC_VERSION}-${MINGW_VERSION}-posix-seh-${CRT}-${UARCH}
TARGET=${ARCH}-w64-mingw32

function pushd_build()
{
  mkdir -p "$1" && pushd "$1"
}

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

OUTPUT="${OUTPUT:-$(pwd)}"
SOURCE="$(pwd)/source"
BUILD="$(pwd)/build-${CRT}/${TARGET}"
BOOTSTRAP="$(pwd)/bootstrap-${CRT}/${TARGET}"
PREFIX="$(pwd)/prefix-${CRT}/${TARGET}"
FINAL="$(pwd)/${NAME}"
LOG_DIR="$(pwd)/logs/${UARCH}-${CRT}"
mkdir -p "${LOG_DIR}"

download_all "${SOURCE}"

export PATH="${BOOTSTRAP}/bin:${PATH}"

# ---------------------------------------------------------------------------
# 阶段 A + B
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

echo "${CORE_BUILD_ID}" > "${CROSS_STAMP}"
echo ">>> cross toolchain build complete"

fi

# ---------------------------------------------------------------------------
# 阶段 C 核心部分
# ---------------------------------------------------------------------------
FINAL_CORE_STAMP="${FINAL}/.final-core-complete"
FINAL_CORE_READY=0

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

echo "${CORE_BUILD_ID}" > "${FINAL_CORE_STAMP}"
echo ">>> final core build complete"

fi

# ---------------------------------------------------------------------------
# 阶段 C 工具部分：按组缓存
# GDB 单独一组，CMake 单独一组，Ninja+Make+ccache 一组
# ---------------------------------------------------------------------------

# ---- GDB ----
GDB_BUILD_ID="$(cat <<EOF | sha256sum | cut -d' ' -f1
GDB=${GDB_VERSION}
CRT=${CRT}
UARCH=${UARCH}
EOF
)"
GDB_STAMP="${FINAL}/.gdb-complete"
GDB_READY=0
if [ -f "${GDB_STAMP}" ] \
   && [ "$(cat "${GDB_STAMP}")" = "${GDB_BUILD_ID}" ] \
   && [ -x "${FINAL}/bin/gdb.exe" ]; then
  echo ">>> gdb already built (id match), skipping"
  GDB_READY=1
fi

if [ "${GDB_READY}" -eq 0 ]; then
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
find . \( -name 'gdb.exe' -o -name 'gdbserver.exe' \) -print0 | \
  xargs -0 -r -I{} cp {} "${FINAL}/bin/"
popd
echo "${GDB_BUILD_ID}" > "${GDB_STAMP}"
echo ">>> gdb build complete"
fi

# ---- CMake ----
CMAKE_BUILD_ID="$(cat <<EOF | sha256sum | cut -d' ' -f1
CMAKE=${CMAKE_VERSION}
CRT=${CRT}
UARCH=${UARCH}
EOF
)"
CMAKE_STAMP="${FINAL}/.cmake-complete"
CMAKE_READY=0
if [ -f "${CMAKE_STAMP}" ] \
   && [ "$(cat "${CMAKE_STAMP}")" = "${CMAKE_BUILD_ID}" ] \
   && [ -x "${FINAL}/bin/cmake.exe" ]; then
  echo ">>> cmake already built (id match), skipping"
  CMAKE_READY=1
fi

if [ "${CMAKE_READY}" -eq 0 ]; then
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
echo "${CMAKE_BUILD_ID}" > "${CMAKE_STAMP}"
echo ">>> cmake build complete"
fi

# ---- Ninja + Make + ccache ----
MISC_BUILD_ID="$(cat <<EOF | sha256sum | cut -d' ' -f1
NINJA=${NINJA_VERSION}
MAKE=${MAKE_VERSION}
CCACHE=${CCACHE_VERSION}
CRT=${CRT}
UARCH=${UARCH}
EOF
)"
MISC_STAMP="${FINAL}/.misc-complete"
MISC_READY=0
if [ -f "${MISC_STAMP}" ] \
   && [ "$(cat "${MISC_STAMP}")" = "${MISC_BUILD_ID}" ] \
   && [ -x "${FINAL}/bin/ninja.exe" ] \
   && [ -x "${FINAL}/bin/mingw32-make.exe" ] \
   && [ -x "${FINAL}/bin/ccache.exe" ]; then
  echo ">>> ninja/make/ccache already built (id match), skipping"
  MISC_READY=1
fi

if [ "${MISC_READY}" -eq 0 ]; then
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

pushd_build "${BUILD}/ccache"
run_logged "${LOG_DIR}/ccache-configure.log" \
  cmake "${SOURCE}/ccache-${CCACHE_VERSION}"     \
  -G Ninja                                       \
  -DCMAKE_BUILD_TYPE=Release                     \
  -DCMAKE_SYSTEM_NAME=Windows                    \
  -DCMAKE_INSTALL_PREFIX="${FINAL}"              \
  -DCMAKE_INSTALL_SYSCONFDIR=lib/ccache          \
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

echo "${MISC_BUILD_ID}" > "${MISC_STAMP}"
echo ">>> ninja/make/ccache build complete"
fi

# 无条件写入 ccache.conf，确保内容与脚本定义一致
# cache_dir 由 ccache-env.sh 通过 CCACHE_DIR 指定（工具链父目录下的 opt/.ccache）
# base_dir 不预设，用户可按需设置 CCACHE_BASEDIR
CCACHE_CONF="${FINAL}/lib/ccache/ccache.conf"
mkdir -p "$(dirname "${CCACHE_CONF}")"
cat > "${CCACHE_CONF}" <<'EOF'
# ccache default configuration for this toolchain
# cache_dir is set via ccache-env.sh (CCACHE_DIR)
# base_dir is left unset; override with CCACHE_BASEDIR if needed

max_size = 5G
compression = true
debug = false
EOF
echo ">>> ccache.conf written to ${CCACHE_CONF}"

# 生成 ccache 环境脚本，让 ccache 读取本工具链的 ccache.conf 和缓存目录
# CCACHE_DIR 指向工具链父目录下的 opt/.ccache（与工具链目录平级）
CCACHE_ENV="${FINAL}/bin/ccache-env.sh"
cat > "${CCACHE_ENV}" <<'EOF'
#!/bin/sh
# Source this file to point ccache at this toolchain's config and cache dir:
#   . /path/to/toolchain/bin/ccache-env.sh
if [ -n "${BASH_SOURCE:-}" ]; then
  _ccache_env_self="${BASH_SOURCE[0]}"
else
  _ccache_env_self="$0"
fi
CCACHE_ENV_DIR="$(cd "$(dirname "${_ccache_env_self}")" && pwd)"
CCACHE_CONFIGPATH="${CCACHE_ENV_DIR}/../lib/ccache/ccache.conf"
CCACHE_DIR="${CCACHE_ENV_DIR}/../../opt/.ccache"
export CCACHE_CONFIGPATH CCACHE_DIR
unset _ccache_env_self
EOF
chmod +x "${CCACHE_ENV}"
echo ">>> ccache env script written to ${CCACHE_ENV}"

# ---------------------------------------------------------------------------
# 清理与打包
# ---------------------------------------------------------------------------
rm -rf "${FINAL}/bin/ld.bfd.exe" "${FINAL}/${TARGET}/bin/ld.bfd.exe"
rm -rf "${FINAL}/share/cmake-4/doc"     \
       "${FINAL}/share/cmake-4/man"     \
       "${FINAL}/share/cmake-4/Help"    \
       "${FINAL}/share/bash-completion" \
       "${FINAL}/share/emacs"           \
       "${FINAL}/share/vim"             \
       "${FINAL}/share/aclocal"         \
       "${FINAL}/share/info"            \
       "${FINAL}/share/man"

# 删除 libtool 元数据文件 .la —— Windows 下运行工具链不需要它们
find "${FINAL}" -type f -name '*.la' -delete

find "${FINAL}" -type f -name '*.exe' -print0 | \
  xargs -0 -r "${TARGET}-strip" --strip-unneeded

find "${FINAL}" -type f -name '*.dll' -print0 | \
  xargs -0 -r "${TARGET}-strip" --strip-unneeded

rm -f "${FINAL}/mingw"

SEVENZ="$(command -v 7zr || command -v 7za || command -v 7zz || command -v 7z || true)"
if [ -z "${SEVENZ}" ]; then
  echo "7z/7za/7zr/7zz not found, skipping archive creation" >&2
else
  "${SEVENZ}" a -mx9 -mqs=on -mmt=on "${OUTPUT}/${NAME}.7z" "${FINAL}" \
    -xr'!.*-complete'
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