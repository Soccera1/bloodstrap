#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
unset CDPATH
root=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=seed/archive.sh
. "$root/seed/archive.sh"
die() {
    echo "bloodstrap: $*" >&2
    exit 1
}

[[ $# -le 1 ]] || die "usage: $0 [build-directory]"
if [[ $(uname -sm) != 'Linux x86_64' ]] || ! grep -qw avx2 /proc/cpuinfo; then
    die "requires x86-64 Linux with AVX2"
fi
jobs=${JOBS:-4}
[[ $jobs =~ ^[1-9][0-9]*$ ]] || die "JOBS must be a positive integer"
distfiles=${DISTFILES:-/var/cache/distfiles}
if [[ -d $distfiles ]]; then distfiles=$(cd "$distfiles" && pwd -P); fi
mkdir -p -- "${1:-$root/build}"
work=$(cd -- "${1:-$root/build}" && pwd -P)
[[ $work =~ ^/[a-zA-Z0-9_./+-]+$ ]] || die "use a simple build path without spaces"
cd "$work"
if [[ ! -f .bloodstrap.lock && -n $(ls -A) ]]; then
    die "choose an empty directory or a previous bloodstrap build"
fi
exec 9>.bloodstrap.lock
flock -n 9 || die "build directory is busy"
mkdir -p archives src logs "done" home
archives=$work/archives
src=$work/src
tools=$work/tools
early=$work/gcc47
gcc=$work/gcc10
llvm=$work/llvm

fetch_url() {
    if command -v curl >/dev/null; then
        curl -fLSs --retry 3 "$1" -o "$2"
    else
        wget -O "$2" "$1"
    fi
}

fetch_distfile() {
    local file=${1##*/}
    if [[ -f $archives/$file ]]; then return; fi
    if [[ -f $distfiles/$file ]]; then
        cp "$distfiles/$file" "$archives/$file.part"
    elif [[ $file == llvm-* ]] && command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
        gh release download llvmorg-20.1.8 -R llvm/llvm-project -p "$file" \
            -O "$archives/$file.part" --clobber
    elif [[ $file == llvm-* ]]; then
        fetch_url "https://github.com/llvm/llvm-project/releases/download/llvmorg-20.1.8/$file" "$archives/$file.part"
    elif [[ $1 == https://* ]]; then
        fetch_url "$1" "$archives/$file.part"
    else
        fetch_url "${GNU_MIRROR:-https://ftp.gnu.org/gnu}/$1" "$archives/$file.part"
    fi
    mv "$archives/$file.part" "$archives/$file"
}

download() {
    local file=${1##*/} digest archive
    digest=$(archive_digest "$root/sources.sha256" "$file")
    archive=$root/third_party/$file
    if ! bundled_archive "$archive" "$digest"; then
        fetch_distfile "$1"
        archive=$archives/$file
        printf '%s  %s\n' "$digest" "$archive" | sha256sum -c -
    fi
    unpack "$archive" "$src/${file%.tar.*}"
}

unpack() {
    local archive=$1 dest=$2 tmp
    if [[ -d $dest ]]; then return; fi
    tmp=$(mktemp -d "$src/unpack.XXXXXXXX")
    tar -xf "$archive" --strip-components=1 -C "$tmp"
    mv "$tmp" "$dest"
}

github() {
    local archive=$archives/$2.tar.gz digest
    digest=$(archive_digest "$root/sources.sha256" "$2.tar.gz")
    if bundled_archive "$root/third_party/$2.tar.gz" "$digest"; then
        unpack "$root/third_party/$2.tar.gz" "$src/$3"
        return
    fi
    if [[ ! -f $archive && -f $distfiles/$2.tar.gz ]]; then
        cp "$distfiles/$2.tar.gz" "$archive.part"
        mv "$archive.part" "$archive"
    elif [[ ! -f $archive ]]; then
        if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
            gh api "repos/$1/tarball/$2" > "$archive.part"
        else
            fetch_url "https://codeload.github.com/$1/legacy.tar.gz/$2" "$archive.part"
        fi
        mv "$archive.part" "$archive"
    fi
    printf '%s  %s\n' "$digest" "$archive" | sha256sum -c -
    unpack "$archive" "$src/$3"
}

for cmd in tcc awk tar; do
    command -v "$cmd" >/dev/null || die "missing $cmd"
done
echo "Preparing pinned sources in $work"
github chicagobuss/blood-z f5da0cdb804c561195a3d44f861af76561a7d6e4 blood-z
github anomalyco/blood 2d107f137191b2c89b36998034017627a48fbf34 v19
github anomalyco/blood 37743b769c9addf5c6ed0357caede6d6e8979992 v21
github anomalyco/blood 0d07ddcf89721ce27cff19f8a346029fc0f28937 v22
github anomalyco/blood f3fc22cb0beab5bef698feaf274a7d472deb61af v23
github anomalyco/blood 427981f4d5a53da52eaa1f70b75170bd23c2de46 v25
clang=$(command -v clang || :)
lld=$(command -v ld.lld || :)
ar=$(command -v llvm-ar || :)
if [[ ${FROM_SOURCE:-0} != 1 && -x $clang && -x $lld && -x $ar ]] &&
    "$clang" --version | grep -E 'clang version (1[6-9]|[2-9][0-9])\.' >/dev/null &&
    echo 'int main(void) {return 0;}' | "$clang" -x c - --ld-path="$lld" -o probe &&
    ./probe; then
    echo "Using $clang and $lld"
    exec env -i HOME="$work/home" LC_ALL=C PATH="$PATH" JOBS="$jobs" \
        TCC="$(command -v tcc)" SYSTEM_CC="$clang" SYSTEM_LD="$lld" SYSTEM_AR="$ar" \
        bash "$root/build.sh" "$work" "$tools" "$early" "$gcc" "$llvm"
fi
system_gcc=
if [[ ${FROM_SOURCE:-0} != 1 ]] && command -v gcc >/dev/null &&
    command -v g++ >/dev/null && [[ $(gcc -dumpversion | cut -d. -f1) -ge 8 ]] &&
    echo '#include <optional>
int main() { return std::optional<int>(0).value(); }' |
        g++ -std=c++17 -x c++ - -o probe && ./probe; then
    system_gcc=$(command -v gcc)
    echo "Building LLVM with $system_gcc"
else
    download binutils/binutils-2.40.tar.xz
    download gmp/gmp-5.1.3.tar.xz
    download mpfr/mpfr-3.1.6.tar.xz
    download mpc/mpc-1.0.3.tar.gz
    download gcc/gcc-4.7.4/gcc-4.7.4.tar.bz2
    download gcc/gcc-10.5.0/gcc-10.5.0.tar.xz
fi
download llvm-project-20.1.8.src.tar.xz
if ! python3 -c 'import sys; sys.exit(sys.version_info < (3,8))' 2>/dev/null; then
    download https://www.python.org/ftp/python/3.12.0/Python-3.12.0.tar.xz
fi
if ! cmake --version 2>/dev/null | grep -E '^cmake version (3\.[2-9][0-9]|[4-9]\.)' >/dev/null; then
    download https://github.com/Kitware/CMake/releases/download/v3.27.4/cmake-3.27.4.tar.gz
fi

# No compiler or compiler flags inherited from the login environment.
exec env -i HOME="$work/home" LC_ALL=C PATH="$PATH" JOBS="$jobs" \
    SYSTEM_GCC="$system_gcc" TCC="$(command -v tcc)" \
    bash "$root/build.sh" "$work" "$tools" "$early" "$gcc" "$llvm"
