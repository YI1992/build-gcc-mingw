#!/bin/bash

# -e: 出错退出; -u: 未定义变量报错; -o pipefail: 管道中任一命令失败即失败
# 调试时可在命令行追加: bash -x build.sh ...
set -euo pipefail

ZSTD_VERSION=1.6.0
ZSTD_SHA256=2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8

GMP_VERSION=6.3.0
GMP_SHA256=a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898

MPFR_VERSION=4.2.2
MPFR_SHA256=b67ba0383ef7e8a8563734e2e889ef5ec3c3b898a01d00fa0a6869ad81c6ce01

MPC_VERSION=1.4.1
MPC_SHA256=91204cd32f164bd3b7c992d4a6a8ce6519511aadab30f78b6982d0bf8d73e931

ISL_VERSION=0.28
ISL_SHA256=3dc31b8e1b18329e42d5dfbf84dd55e15c59b61569a2ab246f61497d9592f727

EXPAT_VERSION=2.11.0
EXPAT_SHA256=61e7614b602201c28a189dafee78f5bceaee192bbde46a930752ff09cf5542fa

BINUTILS_VERSION=2.47
BINUTILS_SHA256=154ab23b60070e8f27013c22977f1129425d67d1e8acd6e13010e617811e4cff

GCC_VERSION=16.2.0
GCC_SHA256=e6738e29597f733270731aa90600f37ffdc045079dfc27ec7e8192cc81085c3e

MINGW_VERSION=14.0.0
MINGW_SHA256=6eaf921d9eb987d3820b364ea9775bc19b965ec81490b6fdd716526c28e1995c

GDB_VERSION=18.1
GDB_SHA256=cd9fc3fe2b47743840e42c1592d3d87f8302eb18639c0b8b4ba0898002e2348f

MAKE_VERSION=4.4.1
MAKE_SHA256=dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3

CMAKE_VERSION=4.5.1
CMAKE_SHA256=a79bf33cbe05686fdf79c2bbbcfe5e8e62ad16d3d540fa737cbedfeed41fb69e

NINJA_VERSION=1.13.2
NINJA_SHA256=974d6b2f4eeefa25625d34da3cb36bdcebe7fbce40f4c16ac0835fd1c0cbae17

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

NAME=${ARCH}-${GCC_VERSION}-${MINGW_VERSION}-posix-seh-${CRT}-${UARCH}
TARGET=${ARCH}-w64-mingw32

# 注意: 路径统一加引号, 防止 OUTPUT 含空格时出错
function get()
{
  mkdir -p "${SOURCE}" && pushd "${SOURCE}"
  FILE="${1##*/}"
  echo "$2 ${FILE}" | sha256sum -c - || rm -f "${FILE}"
  if [ ! -f "${FILE}" ]; then
    curl -fL --retry 3 --retry-delay 5 "$1" -o "${FILE}"
    echo "$2 ${FILE}" | sha256sum -c -
    case "${1##*.}" in
    gz|tgz)
      tar --warning=none -xzf "${FILE}"
      ;;
    bz2)
      tar --warning=none -xjf "${FILE}"
      ;;
    xz)
      tar --warning=none -xJf "${FILE}"
      ;;
    *)
      echo "Unsupported archive type: $1" >&2
      exit 1
      ;;
    esac
  fi
  popd
}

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

get https://github.com/facebook/zstd/releases/download/v${ZSTD_VERSION}/zstd-${ZSTD_VERSION}.tar.gz                  ${ZSTD_SHA256}
get https://ftp.gnu.org/gnu/gmp/gmp-${GMP_VERSION}.tar.xz                                                            ${GMP_SHA256}
get https://ftp.gnu.org/gnu/mpfr/mpfr-${MPFR_VERSION}.tar.xz                                                         ${MPFR_SHA256}
get https://ftp.gnu.org/gnu/mpc/mpc-${MPC_VERSION}.tar.xz                                                            ${MPC_SHA256}
get https://libisl.sourceforge.io/isl-${ISL_VERSION}.tar.xz                                                          ${ISL_SHA256}
get https://github.com/libexpat/libexpat/releases/download/R_${EXPAT_VERSION//./_}/expat-${EXPAT_VERSION}.tar.xz     ${EXPAT_SHA256}
get https://ftp.gnu.org/gnu/binutils/binutils-${BINUTILS_VERSION}.tar.xz                                             ${BINUTILS_SHA256}
get https://ftp.gnu.org/gnu/gcc/gcc-${GCC_VERSION}/gcc-${GCC_VERSION}.tar.xz                                         ${GCC_SHA256}
get https://sourceforge.net/projects/mingw-w64/files/mingw-w64/mingw-w64-release/mingw-w64-v${MINGW_VERSION}.tar.bz2 ${MINGW_SHA256}
get https://ftp.gnu.org/gnu/gdb/gdb-${GDB_VERSION}.tar.xz                                                            ${GDB_SHA256}
get https://ftp.gnu.org/gnu/make/make-${MAKE_VERSION}.tar.gz                                                         ${MAKE_SHA256}

get https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/cmake-${CMAKE_VERSION}.tar.gz               ${CMAKE_SHA256}
get https://github.com/ninja-build/ninja/archive/refs/tags/v${NINJA_VERSION}.tar.gz                                  ${NINJA_SHA256}

pushd_build "${BUILD}/x-binutils"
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
make install
popd

pushd_build "${BUILD}/x-mingw-w64-headers"
"${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-headers/configure" \
  --prefix="${BOOTSTRAP}"                                           \
  --host="${TARGET}"                                                \
  --with-default-win32-winnt=0x0A00                                 \
  ${EXTRA_CRT_ARGS}
run_logged "${LOG_DIR}/x-mingw-w64-headers.log" make -j"${JOBS}"
make install
ln -sTf "${BOOTSTRAP}" "${BOOTSTRAP}/mingw"
popd

pushd_build "${BUILD}/x-gcc"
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
make install-gcc
popd

export PATH="${BOOTSTRAP}/bin:${PATH}"

pushd_build "${BUILD}/x-mingw-w64-crt"
"${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-crt/configure" \
  --prefix="${BOOTSTRAP}"                                       \
  --with-sysroot="${BOOTSTRAP}"                                 \
  --host="${TARGET}"                                            \
  --disable-dependency-tracking                                 \
  LDFLAGS="-static"                                             \
  --enable-warnings=0                                           \
  ${EXTRA_CRT_ARGS}
run_logged "${LOG_DIR}/x-mingw-w64-crt.log" make -j"${JOBS}"
make install
popd

pushd_build "${BUILD}/x-mingw-w64-winpthreads"
# 注意: winpthreads 的 configure 不认识 --with-default-msvcrt, 不传 EXTRA_CRT_ARGS
"${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-libraries/winpthreads/configure" \
  --prefix="${BOOTSTRAP}"                    \
  --with-sysroot="${BOOTSTRAP}"              \
  --host="${TARGET}"                         \
  --disable-dependency-tracking              \
  --enable-static                            \
  --disable-shared                           \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/x-mingw-w64-winpthreads.log" make -j"${JOBS}"
make install
popd

pushd "${BUILD}/x-gcc"
run_logged "${LOG_DIR}/x-gcc-all.log" make -j"${JOBS}"
make install
popd

pushd_build "${BUILD}/zstd"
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
ninja install
popd

pushd_build "${BUILD}/gmp"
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
make install
popd

pushd_build "${BUILD}/mpfr"
"${SOURCE}/mpfr-${MPFR_VERSION}/configure" \
  --prefix="${PREFIX}"                     \
  --host="${TARGET}"                       \
  --disable-shared                         \
  --enable-static                          \
  LDFLAGS="-static"                        \
  --with-gmp-build="${BUILD}/gmp"
run_logged "${LOG_DIR}/mpfr.log" make -j"${JOBS}"
make install
popd

pushd_build "${BUILD}/mpc"
"${SOURCE}/mpc-${MPC_VERSION}/configure" \
  --prefix="${PREFIX}"                   \
  --host="${TARGET}"                     \
  --disable-shared                       \
  --enable-static                        \
  LDFLAGS="-static"                      \
  --with-gmp="${PREFIX}"                 \
  --with-mpfr="${PREFIX}"
run_logged "${LOG_DIR}/mpc.log" make -j"${JOBS}"
make install
popd

pushd_build "${BUILD}/isl"
"${SOURCE}/isl-${ISL_VERSION}/configure" \
  --prefix="${PREFIX}"                   \
  --host="${TARGET}"                     \
  --disable-shared                       \
  --enable-static                        \
  LDFLAGS="-static"                      \
  --with-gmp-prefix="${PREFIX}"
run_logged "${LOG_DIR}/isl.log" make -j"${JOBS}"
make install
popd

pushd_build "${BUILD}/expat"
"${SOURCE}/expat-${EXPAT_VERSION}/configure" \
  --prefix="${PREFIX}"                       \
  --host="${TARGET}"                         \
  --disable-shared                           \
  --enable-static                            \
  --without-examples                         \
  --without-tests                            \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/expat.log" make -j"${JOBS}"
make install
popd

pushd_build "${BUILD}/binutils"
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
make install
popd

pushd_build "${BUILD}/mingw-w64-headers"
"${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-headers/configure" \
  --prefix="${FINAL}/${TARGET}"                                   \
  --host="${TARGET}"                                              \
  --with-default-win32-winnt=0x0A00                               \
  ${EXTRA_CRT_ARGS}
run_logged "${LOG_DIR}/mingw-w64-headers.log" make -j"${JOBS}"
make install
ln -sTf "${FINAL}/${TARGET}" "${FINAL}/mingw"
popd

pushd_build "${BUILD}/mingw-w64-crt"
"${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-crt/configure" \
  --prefix="${FINAL}/${TARGET}"                               \
  --with-sysroot="${FINAL}/${TARGET}"                         \
  --host="${TARGET}"                                          \
  --disable-dependency-tracking                               \
  --enable-warnings=0                                         \
  LDFLAGS="-static"                                           \
  ${EXTRA_CRT_ARGS}
run_logged "${LOG_DIR}/mingw-w64-crt.log" make -j"${JOBS}"
make install
popd

pushd_build "${BUILD}/gcc"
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
make install
popd

pushd_build "${BUILD}/mingw-w64-winpthreads"
"${SOURCE}/mingw-w64-v${MINGW_VERSION}/mingw-w64-libraries/winpthreads/configure" \
  --prefix="${FINAL}/${TARGET}"            \
  --with-sysroot="${FINAL}/${TARGET}"      \
  --host="${TARGET}"                       \
  --disable-dependency-tracking            \
  --disable-shared                         \
  --enable-static                          \
  LDFLAGS="-static"
run_logged "${LOG_DIR}/mingw-w64-winpthreads.log" make -j"${JOBS}"
make install
popd

pushd_build "${BUILD}/gdb"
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
make install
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
ninja install
popd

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
SEVENZ="$(command -v 7zr || command -v 7za || command -v 7zz || command -v 7z || true)"
if [ -z "${SEVENZ}" ]; then
  echo "7z/7za/7zr/7zz not found, skipping archive creation" >&2
else
  "${SEVENZ}" a -mx9 -mqs=on -mmt=on "${OUTPUT}/${NAME}-v2.7z" "${FINAL}"
fi

if [[ -v GITHUB_OUTPUT ]]; then
  echo "GCC_VERSION=${GCC_VERSION}"             >>"${GITHUB_OUTPUT}"
  echo "MINGW_VERSION=${MINGW_VERSION}"         >>"${GITHUB_OUTPUT}"
  echo "GDB_VERSION=${GDB_VERSION}"             >>"${GITHUB_OUTPUT}"
  echo "BINUTILS_VERSION=${BINUTILS_VERSION}"   >>"${GITHUB_OUTPUT}"
  echo "MAKE_VERSION=${MAKE_VERSION}"           >>"${GITHUB_OUTPUT}"
  echo "UARCH=${UARCH}"                         >>"${GITHUB_OUTPUT}"
  echo "CRT=${CRT}"                             >>"${GITHUB_OUTPUT}"
  echo "ARCHIVE_NAME=${NAME}-v2.7z"             >>"${GITHUB_OUTPUT}"
fi