#!/bin/sh
set -eu
base=$PWD/.seed
. ./seed/archive.sh
export LC_ALL=C
# Configure scripts and GNU Make use this absolute interpreter even when
# CONFIG_SHELL is set. Only install it on an empty root with explicit opt-in.
if [ ! -x /bin/sh ]; then
    if [ "${INSTALL_SH:-0}" != 1 ]; then
        echo 'No /bin/sh. To install the source-built shell on this empty system,' >&2
        echo 'run INSTALL_SH=1 tcc -run bootstrap.c as the owner of /bin.' >&2
        exit 1
    fi
    mkdir -p /bin
    tmp=$(mktemp /bin/.bloodstrap.XXXXXX)
    cp "$base/bin/busybox" "$tmp"
    chmod 755 "$tmp"
    ln "$tmp" /bin/sh
    rm "$tmp"
fi
export CONFIG_SHELL="$base/bin/ash"
export SHELL="$CONFIG_SHELL"
export CC=tcc LD=false AR="tcc -ar" RANLIB=true
jobs=${JOBS:-4}
dist=${DISTFILES:-/var/cache/distfiles}
case "$dist" in /*) ;; *) dist=$PWD/$dist ;; esac

source_tree() {
    file=${1##*/}
    bundled=$PWD/third_party/$file
    digest=$(archive_digest sources.sha256 "$file")
    cd "$base"
    if bundled_archive "$bundled" "$digest"; then
        tar xf "$bundled"
    else
        if [ ! -f "$file" ]; then
            if [ -f "$dist/$file" ]; then
                cp "$dist/$file" "$file"
            else
                wget -O "$file.part" "${GNU_MIRROR:-https://ftp.gnu.org/gnu}/$1"
                mv "$file.part" "$file"
            fi
        fi
        echo "$digest  $file" | sha256sum -c -
        tar xf "$file"
    fi
    cd "${file%.tar.*}"
}

if ! command -v make >/dev/null; then
    (
        source_tree make/make-4.4.1.tar.gz
        "$SHELL" ./configure --prefix="$base" --disable-nls --disable-dependency-tracking
        "$SHELL" ./build.sh
        cp make "$base/bin/make"
    )
fi
if ! command -v bash >/dev/null; then
    (
        source_tree bash/bash-5.3.tar.gz
        "$SHELL" ./configure --prefix="$base" --disable-nls --without-bash-malloc \
            --disable-readline --disable-history --disable-bang-history
        make -j"$jobs" SHELL="$SHELL" bash
        cp bash "$base/bin/bash"
    )
fi
CONFIG_SHELL=$(command -v bash)
export CONFIG_SHELL
export SHELL="$CONFIG_SHELL"
export am_cv_sleep_fractional_seconds=no
if ! command -v m4 >/dev/null; then
    (
        source_tree m4/m4-1.4.21.tar.xz
        "$SHELL" ./configure --prefix="$base" --disable-nls --disable-dependency-tracking
        # Some TCC versions cannot combine glibc's nonshared atexit object
        # with a large archive. Use the equivalent libc registration call.
        cat > atexit.c <<'EOF'
extern int __cxa_atexit(void (*)(void *), void *, void *);
int atexit(void (*callback)(void)) {
    return __cxa_atexit((void (*)(void *))callback, 0, 0);
}
EOF
        tcc -c atexit.c -o atexit.o
        make -j"$jobs" SHELL="$SHELL" MAKEINFO=true LIBS="$PWD/atexit.o"
        cp src/m4 "$base/bin/m4"
    )
fi
unset CC LD AR RANLIB CONFIG_SHELL SHELL
exec bash ./bootstrap.sh "$@"
