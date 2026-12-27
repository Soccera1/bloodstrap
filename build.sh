#!/usr/bin/env bash
# Internal driver. bootstrap.sh supplies a clean environment and checked sources.
set -euo pipefail
work=$1
tools=$2
early=$3
gcc=$4
llvm=$5
src=$work/src
host=$work/host
mkdir -p "$host"

# Allow build utilities, but no ambient compiler, assembler, linker or Blood.
for cmd in bash sh tcc make ninja cmake python3 perl m4 awk gawk bison flex \
    basename cat chmod chown cmp comm cp cut date dd diff dirname echo egrep \
    env expr false fgrep file find getconf grep gzip head hostname install join ln ls \
    mkdir mktemp mv od paste pwd readlink realpath rm rmdir sed sleep \
    pod2man printenv seq sort split tail tar tee test touch tr true uname uniq wc xargs yes \
    which tty arch sync gunzip unxz; do
    if path=$(type -P "$cmd"); then ln -sf "$path" "$host/$cmd"; fi
done
export PATH="$host"
for name in egrep fgrep; do
    if [[ ! -x $host/$name ]]; then
        printf '#!/bin/sh\nexec grep -%.1s "$@"\n' "${name^^}" > "$host/$name"
        chmod +x "$host/$name"
    fi
done
export MAKEINFO=true
# BusyBox lacks getconf. Avoid libtool's 512-byte fallback, which splits
# archives across invocations (tcc -ar recreates the archive on each call).
export lt_cv_sys_max_cmd_len=131072

stage() {
    local name=$1
    shift
    if [[ -f $work/done/$name ]]; then return; fi
    local log=$work/logs/$name.log
    echo "[$(date +%T)] $name  ($log)"
    # Run with errexit enabled even inside functions.
    trap 'tail -n 30 "$log" >&2' ERR
    ( "$@" ) >"$log" 2>&1
    trap - ERR
    touch "$work/done/$name"
}

emit() {
    cd "$src/blood-z"
    CC="$TCC" sh c/build.sh "$work/stage0"
    mkdir -p gen
    cd "$src/v19"
    local rc=0
    BL_PARTS=7 BL_FAULTS=100000 "$work/stage0" emit blood.drive.main \
        "$src/blood-z/gen/blood.c" std compiler pkg/binfmt pkg/core pkg/diff pkg/verify \
        > "$work/logs/emit.log" 2>&1 || rc=$?
    tail -n 5 "$work/logs/emit.log"
    # This revision reports missing bodies for 83 unreachable functions.
    [[ $rc == 3 ]]
    grep -q '^71838 functions, 83 not compiled, 19221 types,' "$work/logs/emit.log"
    for part in 0 1 2 3 4 5 6 h0 h1 h2; do
        test -s "$src/blood-z/gen/blood_$part.c"
    done
}

binutils() {
    mkdir -p "$work/tcc-bin"
    cd "$(mktemp -d "$work/binbuild.XXXXXXXX")"
    printf '#!/bin/sh\nexec tcc -ar "$@"\n' > "$work/tcc-bin/ar"
    chmod +x "$work/tcc-bin/ar"
    export PATH="$work/tcc-bin:$host"
    export CC=tcc CXX=false AR=ar RANLIB=true NM=false LD=false AS=false
    "$src/binutils-2.40/configure" --prefix="$tools" --disable-werror --disable-nls \
        --disable-gprofng --disable-gdb --disable-sim --disable-gprof --disable-plugins \
        --without-zstd --without-system-zlib --disable-shared
    make -j"$JOBS" MAKEINFO=true all-binutils all-gas all-ld
    make MAKEINFO=true install-binutils install-gas install-ld
    "$tools/bin/as" --version
    "$tools/bin/ld" --version
}

math_libs() {
    local prefix=$1 pkg
    export CC=$2 CFLAGS=-O2 CXX=false
    for pkg in gmp-5.1.3 mpfr-3.1.6 mpc-1.0.3; do
        mkdir -p "$prefix/build-$pkg"
        cd "$prefix/build-$pkg"
        "$src/$pkg/configure" --prefix="$prefix" --disable-assembly --disable-shared \
            --with-gmp="$prefix" --with-mpfr="$prefix"
        make -j"$JOBS" MAKEINFO=true
        make install MAKEINFO=true
    done
}

build_gcc() {
    local version=$1 prefix=$2 math=$3
    local options=()
    local make_args=(MAKEINFO=true)
    mkdir -p "$work/build-$version"
    cd "$work/build-$version"
    if [[ $version == 4.7.4 ]]; then
        export CC=tcc CXX=false CFLAGS=-O2
        # glibc replaced the struct tag with a typedef.
        sed -i 's/struct ucontext\>/ucontext_t/g' "$src/gcc-$version/libgcc/config/i386/linux-unwind.h"
        options+=(--disable-build-with-cxx --disable-shared --disable-libmudflap)
        # TCC otherwise prefers a system .so over a local .a, even with -L.
        make_args+=("GMPLIBS=$math/lib/libmpc.a $math/lib/libmpfr.a $math/lib/libgmp.a"
                    "ZLIB=$PWD/zlib/libz.a")
    else
        export CC=gcc CXX=g++ CFLAGS=-O1 CXXFLAGS=-O1
        options+=(--disable-libsanitizer --without-isl --without-zstd)
    fi
    "$src/gcc-$version/configure" --prefix="$prefix" --enable-languages=c,c++ \
        --with-gmp="$math" --with-mpfr="$math" --with-mpc="$math" \
        --with-as="$tools/bin/as" --with-ld="$tools/bin/ld" \
        --disable-bootstrap --disable-multilib --disable-nls --disable-lto \
        --disable-plugin --disable-werror --disable-libgomp --disable-libitm \
        --disable-libquadmath --disable-libssp --disable-libstdcxx-pch \
        --enable-checking=release "${options[@]}"
    make -j"$JOBS" "${make_args[@]}"
    make install "${make_args[@]}"
    "$prefix/bin/g++" --version
}

build_python() {
    mkdir -p "$work/python-build"
    cd "$work/python-build"
    # LLVM needs the interpreter, not the optional terminal extensions. A
    # mix of narrow and wide curses headers can break Python's autodetection.
    export py_cv_module__curses=n/a py_cv_module__curses_panel=n/a
    "$src/Python-3.12.0/configure" --prefix="$tools" --without-ensurepip --disable-test-modules
    make -j"$JOBS"
    make install
    "$tools/bin/python3" --version
}

build_cmake() {
    mkdir -p "$work/cmake-build"
    cd "$work/cmake-build"
    export LDFLAGS="-static-libstdc++ -static-libgcc"
    "$src/cmake-3.27.4/bootstrap" --prefix="$tools" --parallel="$JOBS" -- \
        -DCMAKE_USE_OPENSSL=OFF -DBUILD_TESTING=OFF
    make -j"$JOBS"
    make install
    "$tools/bin/cmake" --version
}

build_llvm() {
    local generator="Unix Makefiles"
    if command -v ninja >/dev/null; then generator=Ninja; fi
    cmake -S "$src/llvm-project-20.1.8.src/llvm" -B "$llvm" -G "$generator" \
        -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
        -DCMAKE_AR="$(command -v ar)" -DCMAKE_RANLIB="$(command -v ranlib)" \
        -DCMAKE_LINKER="$(command -v ld)" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_FLAGS_RELEASE="-O1 -DNDEBUG" -DCMAKE_CXX_FLAGS_RELEASE="-O1 -DNDEBUG" \
        -DCMAKE_EXE_LINKER_FLAGS="-static-libstdc++ -static-libgcc" \
        -DLLVM_ENABLE_PROJECTS="clang;lld" -DLLVM_TARGETS_TO_BUILD=X86 \
        -DLLVM_PARALLEL_LINK_JOBS=1 -DLLVM_INCLUDE_TESTS=OFF \
        -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF \
        -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF \
        -DCLANG_ENABLE_ARCMT=OFF -DCLANG_ENABLE_STATIC_ANALYZER=OFF \
        -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_BINDINGS=OFF
    cmake --build "$llvm" -j "$JOBS" --target clang lld llvm-ar
    ln -sf lld "$llvm/bin/ld.lld"
    ln -sf llvm-ar "$llvm/bin/llvm-ranlib"
    "$llvm/bin/ld.lld" --version
    "$llvm/bin/clang" --version

    # Blood also searches system directories for versioned linkers. Pin the
    # actual Clang link and runtime selection even if a system LLVM exists.
    mkdir -p "$work/driver"
    local runtime
    runtime=$(dirname "$("$CC" -print-libgcc-file-name)")
    test -f "$runtime/libgcc.a"
    cat > "$work/driver/clang" <<EOF
#!/bin/sh
exec "$llvm/bin/clang" --gcc-install-dir="$runtime" --ld-path="$llvm/bin/ld.lld" -Qunused-arguments "\$@"
EOF
    chmod +x "$work/driver/clang"
    printf 'int main(void) { return 0; }\n' > "$work/probe.c"
    "$work/driver/clang" -v "$work/probe.c" -o "$work/probe"
    "$work/probe"
}

compile_seed() {
    cd "$src/blood-z/gen"
    printf '%s\n' blood_*.c | xargs -P "$JOBS" -I@ "$BLOOD_CC" \
        -w -std=gnu11 -fno-strict-aliasing -march=x86-64-v3 -O1 -c @ -o @.o
    "$BLOOD_CC" -o "$work/seed" blood_*.c.o -lm
}

build_blood() {
    local version=$1 compiler=$2 output=$3
    local ws=$work/ws-$version
    sh "$src/$version/tools/stage-bootstrap-ws.sh" "$ws" "$src/$version"
    cd "$ws"
    "$compiler" --db "$work/db-${output//\//-}" build --dev blood.drive.main -o "$work/$output"
    "$work/$output" --version
}

seal() {
    cd "$work/ws-$target"
    # Nested distro Clang configs cannot be verified for portable std archives.
    export CLANG_NO_DEFAULT_CONFIG=1
    "$release/blood" build --std-store "$release/std-store"
    test -s "$release/std-store/sysroot.k2"
}

smoke() {
    mkdir -p "$work/app/src"
    cd "$work/app"
    unset BLOOD_STD_STORE
    echo 'Package { name: "app", src: "src", entry: "app.main", batches: [Batch { name: "app", include: ["src/"] }] }' > package.blood
    printf '%s\n' 'namespace app;' 'pub fn main() -> u8 { 37 }' > src/main.blood
    "$release/blood" --db "$work/db-app-$target" build --dev app.main -o "$work/app/example"
    local rc=0
    ./example || rc=$?
    echo "Standalone program exited $rc (expected 37)"
    [[ $rc == 37 ]]
}

stage blood-z emit
if [[ -n ${SYSTEM_CC:-} ]]; then
    : "${SYSTEM_LD:?}" "${SYSTEM_AR:?}"
    ln -sf "$SYSTEM_CC" "$host/clang"
    ln -sf "$SYSTEM_LD" "$host/ld.lld"
    ln -sf "$SYSTEM_AR" "$host/llvm-ar"
    export BLOOD_CC="$SYSTEM_CC" BLOOD_LD="$SYSTEM_LD"
else
    if [[ -n ${SYSTEM_GCC:-} ]]; then
        PATH="$tools/bin:$(dirname "$SYSTEM_GCC"):$host"
    else
        stage binutils binutils
        export PATH="$tools/bin:$host"
        stage math-tcc math_libs "$tools" tcc
        stage gcc47 build_gcc 4.7.4 "$early" "$tools"
        export PATH="$early/bin:$tools/bin:$host"
        # TCC archives reference libtcc1 helpers. Rebuild for the GCC driver.
        stage math-gcc math_libs "$early" gcc
        stage gcc10 build_gcc 10.5.0 "$gcc" "$early"
        export PATH="$gcc/bin:$tools/bin:$host"
    fi
    CC=$(command -v gcc)
    CXX=$(command -v g++)
    export CC CXX
    if [[ -d $src/Python-3.12.0 ]]; then stage python build_python; fi
    if [[ -d $src/cmake-3.27.4 ]]; then stage cmake build_cmake; fi
    stage llvm build_llvm
    unset CC CXX
    export PATH="$work/driver:$llvm/bin:$tools/bin:$host"
    export BLOOD_CC="$work/driver/clang" BLOOD_LD="$llvm/bin/ld.lld"
fi
export BLOOD_DEV_CC=clang BLOOD_RELEASE_CC=clang BLOOD_USE_MOLD=0
export BLOOD_STD_STORE=0 BLOOD_OBJ_CACHE=0 BLOOD_JOBS=1 BL_HEAP=36
stage seed compile_seed
stage v19 build_blood v19 "$work/seed" blood19
export BLOOD_JOBS="$JOBS"
stage v21 build_blood v21 "$work/blood19" blood21
stage v22 build_blood v22 "$work/blood21" blood22
stage v23 build_blood v23 "$work/blood22" blood23

# v0.0.25 names v0.0.23 as its seed. Keep the previous compiler usable
# while building and sealing a new standard library in an empty directory.
target=v25
release=$work/out-$target
stage "$target" build_blood "$target" "$work/blood23" blood25
mkdir -p "$release"
stage "self-$target" build_blood "$target" "$work/blood25" "out-$target/blood"
stage "std-$target" seal
stage "smoke-$target" smoke

if [[ -d $work/out && ! -L $work/out ]]; then
    backup=$(mktemp -d "$work/previous.XXXXXXXX")
    mv "$work/out" "$backup/out"
    echo "Previous compiler: $backup/out/blood"
fi
ln -sfn "out-$target" "$work/out"
"$work/out/blood" --version
echo "Compiler: $work/out/blood"
