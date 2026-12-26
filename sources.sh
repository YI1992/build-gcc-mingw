#!/bin/bash
# 源码版本控制 / 校验 / 下载 / 解包
# 被 build.sh 以 source 方式引入，不单独执行。
#
# 用法:
#   source ./sources.sh
#   download_all "${SOURCE}"
#   fetch <url> <sha256> <dir>            # 只下载 + 校验
#   extract <archive> <dir>               # 只解包
#   ensure <url> <sha256> <dir> <expect>  # 下载 + 校验 + 解包（幂等）

# ---------------------------------------------------------------------------
# 版本与校验值
# ---------------------------------------------------------------------------
ZSTD_VERSION=1.6.0
ZSTD_SHA256=2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8

GMP_VERSION=6.3.0
GMP_SHA256=a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898

MPFR_VERSION=4.2.2
MPFR_SHA256=b67ba0383ef7e8a8563734e2e889ef5ec3c3b898a01d00fa0a6869ad81c6ce01

MPC_VERSION=1.4.1
MPC_SHA256=91204cd32f164bd3b7c992d4a6a8ce6519511aadab30f78b6982d0bf8d73e931

ISL_VERSION=0.28.1
ISL_SHA256=e8cd19c1647f98eeb331542b057507e6ed7159288ae0012781d7a481992a16ff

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

CMAKE_VERSION=4.5.2
CMAKE_SHA256=643d30d1e939eaf827a9a8c4f1ec3ff67c2f6df9f8b90dc523f2c37eb545a2a7

NINJA_VERSION=1.13.2
NINJA_SHA256=974d6b2f4eeefa25625d34da3cb36bdcebe7fbce40f4c16ac0835fd1c0cbae17

XXHASH_VERSION=0.8.4
XXHASH_SHA256=5738270935e7c3d38a79b3adf7c9692566ce7895a25f67de43ad52ab504acd32

CCACHE_VERSION=4.14.4
CCACHE_SHA256=48fae9e7d0bffbf58ed7995527875578d30d7f4c54784c9357ac669577bdb6d3
# ---------------------------------------------------------------------------
# 下载 + 校验（不修改全局状态）
# 参数:
#   $1 url
#   $2 sha256
#   $3 存放目录
# 输出:
#   压缩包路径（stdout 最后一行之外的调试信息走 stderr）
# ---------------------------------------------------------------------------
function fetch()
{
  local url="$1" sha256="$2" dir="$3"
  local file="${url##*/}"
  local path="${dir}/${file}"

  mkdir -p "${dir}"

  # 已存在则先校验
  if [ -f "${path}" ]; then
    if echo "${sha256}  ${path}" | sha256sum -c - >/dev/null 2>&1; then
      echo ">>> ${file} already present and verified" >&2
      echo "${path}"
      return 0
    else
      echo ">>> ${file} exists but SHA256 mismatch, re-downloading" >&2
      rm -f "${path}"
    fi
  fi

  # 下载（--no-progress-meter 禁用进度条，保留错误输出）
  echo ">>> downloading ${url}" >&2
  curl -fL --no-progress-meter --retry 3 --retry-delay 5 "${url}" -o "${path}" >&2

  # 校验
  if ! echo "${sha256}  ${path}" | sha256sum -c - >/dev/null 2>&1; then
    echo "!!! SHA256 mismatch after download: ${file}" >&2
    rm -f "${path}"
    exit 1
  fi

  echo ">>> ${file} downloaded and verified" >&2
  echo "${path}"
}

# ---------------------------------------------------------------------------
# 解包（不下载、不校验）
# 参数:
#   $1 压缩包路径
#   $2 解包目标目录
# ---------------------------------------------------------------------------
function extract()
{
  local archive="$1" dir="$2"
  mkdir -p "${dir}"
  case "${archive##*.}" in
  gz|tgz)
    tar --warning=none -xzf "${archive}" -C "${dir}"
    ;;
  bz2)
    tar --warning=none -xjf "${archive}" -C "${dir}"
    ;;
  xz)
    tar --warning=none -xJf "${archive}" -C "${dir}"
    ;;
  *)
    echo "Unsupported archive type: ${archive}" >&2
    exit 1
    ;;
  esac
}

# ---------------------------------------------------------------------------
# 下载 + 校验 + 解包（幂等）
# 参数:
#   $1 url
#   $2 sha256
#   $3 压缩包与解包目录的共同根目录
#   $4 预期的解包目录名（相对 $3）
# ---------------------------------------------------------------------------
function ensure()
{
  local url="$1" sha256="$2" dir="$3" expect="$4"
  local archive
  archive="$(fetch "${url}" "${sha256}" "${dir}")"

  if [ -d "${dir}/${expect}" ]; then
    echo ">>> ${expect} already extracted" >&2
    return 0
  fi

  echo ">>> extracting ${archive##*/} -> ${dir}/${expect}" >&2
  extract "${archive}" "${dir}"

  if [ ! -d "${dir}/${expect}" ]; then
    echo "!!! expected directory ${dir}/${expect} not found after extraction" >&2
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# 下载并解包全部源码到 $1
# ---------------------------------------------------------------------------
function download_all()
{
  local dir="$1"
  ensure https://github.com/facebook/zstd/releases/download/v${ZSTD_VERSION}/zstd-${ZSTD_VERSION}.tar.gz                  ${ZSTD_SHA256}    "${dir}" "zstd-${ZSTD_VERSION}"
  ensure https://ftp.gnu.org/gnu/gmp/gmp-${GMP_VERSION}.tar.xz                                                            ${GMP_SHA256}     "${dir}" "gmp-${GMP_VERSION}"
  ensure https://ftp.gnu.org/gnu/mpfr/mpfr-${MPFR_VERSION}.tar.xz                                                         ${MPFR_SHA256}    "${dir}" "mpfr-${MPFR_VERSION}"
  ensure https://ftp.gnu.org/gnu/mpc/mpc-${MPC_VERSION}.tar.xz                                                            ${MPC_SHA256}     "${dir}" "mpc-${MPC_VERSION}"
  ensure https://libisl.sourceforge.io/isl-${ISL_VERSION}.tar.xz                                                          ${ISL_SHA256}     "${dir}" "isl-${ISL_VERSION}"
  ensure https://github.com/libexpat/libexpat/releases/download/R_${EXPAT_VERSION//./_}/expat-${EXPAT_VERSION}.tar.xz     ${EXPAT_SHA256}   "${dir}" "expat-${EXPAT_VERSION}"
  ensure https://ftp.gnu.org/gnu/binutils/binutils-${BINUTILS_VERSION}.tar.xz                                             ${BINUTILS_SHA256} "${dir}" "binutils-${BINUTILS_VERSION}"
  ensure https://ftp.gnu.org/gnu/gcc/gcc-${GCC_VERSION}/gcc-${GCC_VERSION}.tar.xz                                         ${GCC_SHA256}     "${dir}" "gcc-${GCC_VERSION}"
  ensure https://sourceforge.net/projects/mingw-w64/files/mingw-w64/mingw-w64-release/mingw-w64-v${MINGW_VERSION}.tar.bz2 ${MINGW_SHA256}  "${dir}" "mingw-w64-v${MINGW_VERSION}"
  ensure https://ftp.gnu.org/gnu/gdb/gdb-${GDB_VERSION}.tar.xz                                                            ${GDB_SHA256}     "${dir}" "gdb-${GDB_VERSION}"
  ensure https://ftp.gnu.org/gnu/make/make-${MAKE_VERSION}.tar.gz                                                         ${MAKE_SHA256}    "${dir}" "make-${MAKE_VERSION}"
  ensure https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/cmake-${CMAKE_VERSION}.tar.gz               ${CMAKE_SHA256}   "${dir}" "cmake-${CMAKE_VERSION}"
  ensure https://github.com/ninja-build/ninja/archive/refs/tags/v${NINJA_VERSION}.tar.gz                                  ${NINJA_SHA256}   "${dir}" "ninja-${NINJA_VERSION}"
  ensure https://github.com/Cyan4973/xxHash/archive/refs/tags/v${XXHASH_VERSION}.tar.gz                                  ${XXHASH_SHA256}   "${dir}" "xxHash-${XXHASH_VERSION}"
  ensure https://github.com/ccache/ccache/archive/refs/tags/v${CCACHE_VERSION}.tar.gz                                    ${CCACHE_SHA256}   "${dir}" "ccache-${CCACHE_VERSION}"
}
