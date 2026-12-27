# bloodstrap

Build Blood v0.0.25 for x86-64 Linux from TCC and source archives.

```sh
tcc -run bootstrap.c
```

The default build directory is `build/` beside the script. To use another disk or
change parallelism, run `JOBS=6 tcc -run bootstrap.c /scratch/bloodstrap`. Use a
dedicated, empty directory on an executable filesystem. Paths must be absolute
after resolution and contain only letters, digits, dots, slashes, underscores,
plus signs and hyphens.

## Starting environment

- A glibc x86-64 Linux system with x86-64-v3 instructions (including AVX2),
  working TCC with `tcc -ar`, glibc headers, startup objects and Linux headers.
  Development is on Gentoo with TCC 0.9.28rc.
- A writable checkout, an absolute PATH entry for TCC, /proc, /tmp and /dev.
  Network access is only needed for sources missing locally.
  Run from the checkout root. On a fresh root without
  `/bin/sh`, run `INSTALL_SH=1 tcc -run bootstrap.c` with permission to create
  that file. GNU configure scripts rely on that absolute interpreter path.
  This installs the newly built BusyBox as `/bin/sh` only when missing.
  The remaining tools stay in the checkout or build directory.
- Allow several hours, tens of GB of disk and substantial RAM plus swap.
  Blood-z estimates about 26 GB for the first Blood build in dev mode. It runs
  with one worker. Other builds default to four workers. Lower `JOBS` if LLVM
  compilation exhausts memory.

## Tool selection

The C launcher checks PATH first. With a shell and standard utilities already
installed you can also run `./bootstrap.sh`. A working Clang 16+, LLD and
llvm-ar skip the entire GNU/LLVM build. A compatible GCC and G++ can build
LLVM directly. Set `FROM_SOURCE=1` in a fresh directory to build the compiler
chain even on an equipped machine. Both paths build blood-z with TCC.

On a minimal system the launcher verifies the BusyBox 1.36.1
source, unpacks it and compiles the applets in `seed/sources` with TCC.
The resulting shell builds missing GNU Make, Bash and M4 under `.seed/`.
If needed, GCC builds Python and CMake before LLVM. Without Ninja,
CMake generates Unix Makefiles.

## Source archives

The bootstrap prefers the pinned source archives in `third_party/`, tracked
with Git LFS. To prepare an offline checkout on a connected machine, run

```sh
git lfs pull
(cd third_party && sha256sum -c ../sources.sha256)
```

Copy the checkout including the populated `third_party/` directory to the
target. The bootstrap itself needs neither Git nor Git LFS. Missing archives,
unresolved LFS pointers and files that fail verification fall back individually
to the build cache, then `DISTFILES` and finally the original download URLs.
GitHub repository snapshots are named `<commit>.tar.gz`.

The fallback BusyBox download uses HTTP from sources.buildroot.net. The launcher
checks a pinned SHA-256 before decompressing anything. Subsequent downloads use
gh when authenticated, curl or wget. BusyBox wget does not validate TLS
certificates. All downloaded sources are checked against pinned hashes before
extraction. GitHub-generated archives can change formatting and fail the check.

`DISTFILES` defaults to `/var/cache/distfiles`. `GNU_MIRROR` overrides
`https://ftp.gnu.org/gnu`.

## Full build chain

1. TCC builds the C implementation of [blood-z](https://github.com/chicagobuss/blood-z).
   It translates Blood v0.0.19 to C. The pinned translator reports 83 missing
   bodies and exits 3. The script checks the summary and all ten C parts.
   A call to a missing body traps.
2. TCC also builds binutils 2.40 and GCC 4.7.4 with GMP, MPFR and MPC.
   The script updates the old unwinder's `ucontext` type for modern glibc.
   GCC 4.7.4 rebuilds the math libraries and builds GCC 10.5.0.
3. GCC 10 builds the X86 backend, Clang, LLD and llvm-ar from LLVM 20.1.8.
   The generated C needs Clang extensions. The driver in `driver/clang`
   selects the newly built GCC runtime and LLD.
4. Clang compiles the generated C. The resulting compiler builds v0.0.19.
   The chain continues through v0.0.21, v0.0.22, v0.0.23 and v0.0.25.
   [Upstream's v0.0.25 seed manifest](https://github.com/anomalyco/blood/blob/427981f4d5a53da52eaa1f70b75170bd23c2de46/.github/release/seed.json)
   selects v0.0.23, so v0.0.24 is unnecessary. This extends
   [Soccera1's bootstrap](https://github.com/Soccera1/blood/tree/bootstrap-from-blood-z)
   using each revision's own minimal workspace script.
5. The new compiler builds itself again with `--dev`, seals its standard library
   and compiles a separate app that must exit 37.

The build uses a private home, explicit compiler paths and disabled Blood
object caches. It trusts the kernel, C environment, TCC, checkout and reused
host utilities. It does not sandbox the build or compare release binaries.

## Output and retries

The result is `build/out/blood` with `build/out/std-store/` alongside it.
Rerun the same command to upgrade an existing build. The script reuses
completed stages through v0.0.22 and switches `build/out` to `out-v25` only
after the new compiler passes the standalone test. If the previous output
was a directory, the script saves it under `build/previous.*/out` and prints
its location.
On equipped machines run `build/out/blood --version`. To use the locally
built LLVM toolchain for subsequent builds, keep the build tree and run

```sh
base=$PWD/build
export PATH="$base/driver:$base/llvm/bin:$base/tools/bin:$PWD/.seed/bin:$PATH"
export BLOOD_CC="$base/driver/clang" BLOOD_LD="$base/llvm/bin/ld.lld"
"$base/out/blood" --version
```

Read `logs/<stage>.log` in the build directory for errors. Rerun the same
command to resume. Successful stages have markers in `done/`. The script
trusts existing build products, so use a fresh directory for a clean bootstrap
or after changing source pins, patches or compiler flags. Archive hashes are
checked on each run. If a download fails verification, remove the affected
archive from the cache and check its source before retrying.
