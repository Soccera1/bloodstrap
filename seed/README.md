# Shell-free seed

Run `tcc -run bootstrap.c` from the parent directory. The launcher includes two
small pieces of third-party C source so that it can verify and unpack the
BusyBox source archive with libc alone. It tries `third_party/` first, then
the seed cache, `DISTFILES` and the network.

- `sha256.c` and `sha256.h` are Brad Conte's public-domain SHA-256 implementation
  from [crypto-algorithms](https://github.com/B-Con/crypto-algorithms/tree/cfbde48414baacf51fc7c74f275190881f037d32).
- `bunzip.c` is the decoder from BusyBox 1.36.1
  (`archival/libarchive/decompress_bunzip2.c`, lines 1–40 and 43–767).
  Its original notices are retained. The BusyBox-specific stream and applet
  wrappers are omitted. The caller supplies allocation and CRC helpers.
  See [COPYING](COPYING) for GPLv2.

The BusyBox configuration and source list target only the pinned release.
`options` records the generated CONFIG_ macro names without that prefix.
A bare name means disabled, and a name followed by a value is enabled.
The launcher generates autoconf.h and the buffer headers, using the checked-in
applet table and declarations. Usage text and embedded shell scripts are off.
`sources` lists the C translation units passed to TCC in a single invocation.
The gzip header needs explicit packing on TCC.

The [ZilchOS bootstrap recipes](https://github.com/ZilchOS/bootstrap-from-tcc/tree/d2f9454b34fef570cfb32cf5b17d85a90dba81bf/recipes)
were useful references for building utilities without an installed toolchain.
