This Fork
==========

__Add some missing features and several improvements.__

- Support for building `Clang`/`Clang-Tidy`/`clangd`/`LLVM`/`LLDB` dynamic plugins
  - Add `clang`/`clang-c`/`clang-tidy`/`clangd`/`llvm`/`llvm-c`/`lldb` headers
  - Add `libclang` dynamic library
- Support for building single-architecture macOS binaries
- Use `mold` linker by default on Linux
- Ship `mold` inside the toolchain itself (`build-mold.sh`), and default to it
  for the native target on every platform and for the MinGW targets as soon as
  the mold release has the GNU style PE frontend
- Build LLVM gold plugin `LLVMgold.so` for Linux
- Removed LLVM `NVPTX` target support
- Windows / macOS: Enabled `zlib-ng` and `zstd` supports for LLVM
- Linux (`x86_64` / `aarch64`): Enabled `zlib` and `zstd` supports for LLVM
- CI: Using the latest toolchains for building
- CI: Support for speedup building using `ccache`
- Support for building for the native (host) target on Linux and macOS with
  the same toolchain - usable as the system compiler, C++ builds included:
  `./build-all.sh --native <target-dir>`
- Build the Linux toolchain against the sysroot of an old glibc, so that its
  binaries run on the distributions that are still around: glibc 2.17 on
  x86_64 and 2.28 on aarch64, from the packages of the distribution that has
  them, downloaded rather than built; `./build-all.sh --glibc-sysroot=<version>`

LLVM MinGW
==========

This is a recipe for reproducibly building a
[LLVM](https://llvm.org)/[Clang](https://clang.llvm.org/)/[LLD](https://lld.llvm.org/)
based mingw-w64 toolchain.

Benefits of a LLVM based MinGW toolchain are:
- Support for targeting ARM/ARM64 (while GCC obviously does support
  these architectures, it doesn't support Windows on ARM)
- A single toolchain targeting all four architectures (i686, x86_64,
  armv7 and arm64) instead of separate compiler binaries for each
  architecture
- Support for generating debug info in PDB format
- Support for Address Sanitizer and Undefined Behaviour Sanitizer
- Since LLVM 16: Support for [Control Flow Guard](https://github.com/mstorsjo/llvm-mingw/issues/301)
  (`-mguard=cf` compile and link flags)

Clang on its own can also be used as compiler in the normal GNU binutils
based environments though, so the main difference lies in replacing
binutils with LLVM based tools.

Releases
--------

The [GitHub Releases](https://github.com/llvm-latest/llvm-mingw/releases)
page contains prebuilt toolchains that can be downloaded and installed
by just unpacking them.

They come primarily in two different forms; packages named
`llvm-mingw-<version>-<crt>-ubuntu-<distro_version>-<arch>.tar.xz`
are cross compilers, that can be run on Linux, compiling binaries
for any of the 4 target Windows architectures. Packages named
`llvm-mingw-<version>-<crt>-<arch>.zip` are native toolchains that
run on Windows (with binaries in the specified architecture), but
which all can compile binaries for any of the 4 architectures.

The cross compilers come in versions running on either x86_64 or
aarch64. (They're built on Ubuntu, but hopefully do run on other
contempory distributions as well.)

There are packages with two different choices of CRT (C runtime) - the
primary target is UCRT (the Universal C Runtime). The UCRT
is available preinstalled since Windows 10, but can be
[installed](https://www.microsoft.com/en-us/download/details.aspx?id=50410)
on top of Vista or newer. The other legacy alternative is `msvcrt`,
which produces binaries for (and uses) msvcrt.dll, which is a
built-in component in all versions of Windows. This allows running
directly out of the box on older versions of Windows too, without
ensuring that the UCRT is installed, but msvcrt.dll is generally
less featureful. Address Sanitizer only works properly with UCRT.

In addition to the downloadable toolchain packges, there are also
prebuilt docker linux images containing the llvm-mingw toolchain,
available from [Docker Hub](https://hub.docker.com/r/mstorsjo/llvm-mingw/).

There are also [nightly builds](https://github.com/mstorsjo/llvm-mingw/releases/tag/nightly)
with the very latest versions of LLVM and mingw-w64 from git.

Building from source
--------------------

The toolchain can be compiled for installation in the current Unix
environment, fetching sources as needed:

    ./build-all.sh <target-dir>

It can also be built, reproducibly, into a Docker image:

    docker build .

Individual components of the toolchain can be (re)built by running
the standalone shellscripts listed within `build-all.sh`. However, if
the source already is checked out, no effort is made to check out a
different version (if the build scripts have been updated to prefer
a different version) - and likewise, if configure flags in the build-\*.sh
scripts have changed, you might need to wipe the build directory under
each project for the new configure options to be taken into use.

Native (host) target
--------------------

The same installation can also build for the machine it runs on - Linux or
macOS - with its own `clang`/`clang++` and its own compiler-rt, linker, libc++
and libomp, so that it can replace the system compiler: put `<prefix>/bin`
first in `PATH` and build as usual. Of the system, only the C library and, on
macOS, the SDK are used.

With `--native`, this is built along with the rest:

    ./build-all.sh --native <target-dir>

For an already installed toolchain, the same is done with the standalone
scripts, and tested, like this:

    PATH=<prefix>/bin:$PATH ./build-compiler-rt.sh --native <prefix>
    ./build-libcxx.sh --native <prefix>
    ./build-openmp.sh --native <prefix>
    ./install-wrappers.sh --native <prefix>
    ./run-tests.sh --native <prefix>

The runtimes and the libc++ for the host are installed next to the ones for
the Windows targets, adding roughly 90 MB on Linux/x86_64: about 70 MB of
compiler-rt (the sanitizers are the bulk of it), 20 MB of libc++ with its
headers, and 1 MB of libomp. Everything that is built for the Windows targets
is built for the host as well, except MSan, which needs an instrumented C
library.

No separate drivers are added; the existing `clang`/`clang++` build for the
host by default. What `install-wrappers.sh --native` adds is a config file for
the host triple (`<triple>-clang.cfg` and `<triple>-clang++.cfg`), which is only
read when building for that triple, so builds with the `<arch>-w64-mingw32-*`
drivers are not affected, and a wrapper that `clang`, `clang++`, `cc`, `c99`
and `c11` are installed as. The two together point clang at what was just
installed, and keep the host's C++ library and gcc out.

The paths of the toolchain are in the wrapper, not in the config file, because
clang reads the paths of a config file as they were when the toolchain was
built: unpack the release somewhere else and every path in it points at the
build machine. The wrapper works them out from where it runs, so a toolchain
that is moved keeps working, and the config file holds only what doesn't name a
path.

- `-L<toolchain>/lib` and the rpath `$ORIGIN/../lib` (`@loader_path/../lib` on
  macOS), so that the bundled libc++ (and libunwind) are used and found at
  runtime wherever the toolchain and the program end up, and
  `-I<toolchain>/include` for `omp.h`. On ELF, `-Wl,--disable-new-dtags` in the
  config file makes it a `DT_RPATH`, so that the dependencies of the libraries
  found there are searched there too; the rpath of the resource directory is
  added as well, for the shared ASan runtime.
- `-nostdinc++` with `-isystem <toolchain>/include/c++/v1`, so that exactly the
  bundled libc++ headers are used - `-stdlib=libc++` alone would take the
  headers that come with the compiler, which on macOS are the SDK's, i.e. of
  the libc++ of the OS, and those don't match the bundled library. On ELF,
  `-stdlib=libc++` is added in the config file as well, to link the bundled
  libc++ instead of the libstdc++ of the host.
- `--sysroot`, for the sysroot named when installing the config, or else for one
  that the toolchain carries in `<triple>` (a directory marked with
  `.glibc-version`).

None of them are added to a compile that names another target, such as
`clang --target=x86_64-w64-mingw32`: the configuration of that target applies
then, and the flags of the host one would only get in the way.
- `-rtlib=compiler-rt` and `--unwindlib=libunwind` in the config file, and
  `-fuse-ld=mold` for the linker of the toolchain, or `-fuse-ld=lld` where mold
  is not installed - which clang turns into `ld.mold`, `ld64.mold` on macOS, and
  looks for next to itself - so that neither the host's gcc nor binutils are
  needed for linking.
- On macOS, `-mmacosx-version-min=<MACOS_REDIST_VERSION>` (default 11.0, the
  oldest macOS that libc++ supports); the runtimes for the host are built with
  the same value, so that they don't raise the minimum version of the programs.
  The bundled libc++ is linked statically there, as the libc++ of the OS is
  used by the system frameworks, and a second one would be loaded alongside it.

The test run verifies that the bundled libc++, libomp and sanitizers are the
ones that get used, the C++ headers included. Its leak checks need a working
ptrace, which neither macOS nor qemu-user (for e.g. an aarch64 Linux toolchain
on an x86_64 host) provides; where that doesn't work, the leak checks are
skipped and flagged as a warning, and the address checks still run.

For building against another glibc than the host's, point out its sysroot when
installing the config:

    ./install-wrappers.sh --native --native-sysroot=<dir> <prefix>

A toolchain that already carries the sysroot of an old glibc in `<triple>` needs
no option for it; the wrapper picks that up on its own.

On macOS, clang takes the SDK only from `-isysroot`, `--sysroot` or the
`SDKROOT` environment variable (the system's `/usr/bin/clang` gets it from
xcrun, which a direct invocation doesn't involve), so either

    export SDKROOT=$(xcrun --show-sdk-path)

or install the config with the SDK of the Xcode installation to use:

    ./install-wrappers.sh --native --native-sysroot=$(xcrun --show-sdk-path) <prefix>

On macOS, the bundled `ld64.mold` is used when it is installed, together with
the libraries from the SDK; without it the sysroot's own linker is.


mold linker
-----------

mold is installed into the toolchain by `build-mold.sh`, from upstream's build
for the platform the toolchain is for; it is not built here. It picks its
frontend from the name it is invoked as, and the other names upstream's builds
carry are for a MSVC style link and for making libraries - `mold-link.exe` and
`mold-lib.exe`, which a MinGW link never uses - so one mold is installed, under
one name. The build of `main` also ships a small `ld.mold.exe` that does nothing
but start `mold-link.exe`; the largest file of the archive is the mold itself,
and that is the one installed, so the Windows toolchain holds one copy of it
rather than four:

- Linux: `bin/ld.mold` (ELF), which clang uses with `-fuse-ld=mold`
- macOS: `bin/ld64.mold` (Mach-O), which the native target links with, plus a
  `bin/ld.mold` symlink to it for the PE/COFF that the MinGW targets need -
  the frontend follows the name, and Mach-O is only linked by the Mach-O one
- Windows: `bin/ld.mold.exe` (PE/COFF, the host and the MinGW targets)

The MinGW targets get `-fuse-ld=mold` in
`bin/<arch>-w64-windows-gnu.cfg`; the driver passes the whole GNU style link
line, `-m i386pep` included, and that `-m` selects the PE frontend, so one
binary serves every architecture it covers.

`-fuse-ld=mold` needs nothing of clang that a `mold` name would: the driver
takes the value as the name of a linker flavour, prepends `ld.` to it (`ld64.`
for an Apple target), and looks the result up through `-B`, `COMPILER_PATH`,
the directory of the compiler and `PATH`, in that order - so the `ld.mold`
installed next to the compiler is found without a path, and the configuration
keeps working when the toolchain is moved or unpacked elsewhere. Only when
nothing of that name and executable turns up does the driver report
`invalid linker name in argument '-fuse-ld=mold'`, which reads like an
unsupported linker but is the same "not found" that `--ld-path=` reports.

`-fuse-ld=` is also what the user can override without editing files: a
`-fuse-ld=lld` given on the command line is read after the configuration and
wins, while a `--ld-path=` wins over both - which is what the wrappers use for
the links that mold can't do (see below). `--ld-path=` is used only where a
specific binary has to be named: the cmake flags of `build-llvm.sh`, where the
path of the mold that is being installed is known, and those fallbacks.

3.1.0 and older have no such frontend - their Windows support is the MSVC style
`mold-link.exe` and `mold-lib.exe` - and 3.2.0 carries it for x86_64, i686 and
aarch64 ([request](https://github.com/rui314/mold/issues/1816),
[frontend](https://github.com/rui314/mold/pull/1815),
[aarch64](https://github.com/rui314/mold/pull/1820)). The default source is
still the artifact of the latest `main` build,
[read through nightly.link](https://nightly.link/rui314/mold/workflows/build-tarballs/main)
without a token, as it is newer than any release; `MOLD_MIRROR=https://gh-proxy.com/`
reads it through that mirror of GitHub where reaching it is slow.
`MOLD_SOURCE=release` installs the `MOLD_VERSION` (3.2.0) release instead,
which links ELF, Mach-O and, since 3.2.0, the MinGW targets as well; a release
older than that installs with no PE frontend recorded in `bin/.mold-info`.

What mold covers, of what llvm-mingw needs:

| Target | mold |
| --- | --- |
| Linux x86_64, aarch64, arm, riscv64, s390x, loongarch64, ppc64le host (ELF) | yes |
| macOS arm64 host (Mach-O, beta) | yes |
| macOS x86_64 host | no build upstream |
| Windows x86_64 host (PE/COFF) | yes, `ld.mold.exe` |
| Windows arm64 host (PE/COFF) | yes, `arm64-windows` asset, since 3.2.0 also in a release |
| MinGW i686 | `i386pe`, GNU style frontend |
| MinGW x86_64 | `i386pep`, as above |
| MinGW aarch64 | `arm64pe`, as above |
| MinGW armv7 | no frontend upstream, keeps `lld` |
| MinGW arm64ec | no frontend upstream, keeps `lld` |

Which architectures the installed mold covers is what `build-mold.sh` records in
`bin/.mold-info`, which `mold-config.sh`, `build-llvm.sh` and the tests read;
nothing is looked for in the binary, and a release that does carry the frontend
only needs that table updated. Where there is no build of mold for the platform
the toolchain runs on, or no frontend for an architecture, nothing is installed
for it and those targets keep `lld`.

Building the toolchain links with mold too: `build-all.sh` installs it into
the prefix, and every place that uses it names the binary itself - LLVM through
`-DCMAKE_*_LINKER_FLAGS=--ld-path=...`, the MinGW targets of a cross build
through the `-fuse-ld=mold` of their configuration where the recorded frontend
covers their architecture, the `<arch>-w64-mingw32-ld` wrappers (which keep
`lld` for the machines with no frontend), and make, busybox, the wrapper
programs and the native Python through `-fuse-ld=mold -B<prefix>/bin`.
mold is deliberately not put on the `PATH`: the toolchain in the prefix is
still incomplete while it is being built, and `bin/gcc` (a wrapper around the
clang being built) would otherwise be picked up by the `configure` scripts of
the mingw-w64 tools, which run before the libraries it needs exist. No mold
package of the host is needed. `--no-mold` leaves mold out altogether.

What the frontend doesn't implement yet, and what is done about it. Each of
these falls back to `lld` for the links that need the missing piece, rather
than dropping the feature from the toolchain; every other link keeps using
mold. Upstream merged the MinGW frontend itself in
[#1815](https://github.com/rui314/mold/pull/1815) (aarch64:
[#1820](https://github.com/rui314/mold/pull/1820), `--exclude-symbols`:
[#1819](https://github.com/rui314/mold/pull/1819)), and closed the umbrella
issue [#1816](https://github.com/rui314/mold/issues/1816); none of the gaps
below has an issue of its own, so the table names the file to look at and the
search to run instead:

| Gap | What asks for it | What is done here | Upstream status (checked 2027-01-02) |
| --- | --- | --- | --- |
| `--guard-cf` | `-mguard=cf`, on by default for the release DLLs | wrappers send `-mguard=cf` links to `lld`; the three runtime scripts link those DLLs with `lld` (`--disable-cfguard` reverts them to mold) | not in the MinGW frontend; `coff/cmdline.rs` has it for MSVC only ([`coff/mingw.rs`](https://github.com/rui314/mold/blob/main/coff/mingw.rs), [search](https://github.com/rui314/mold/issues?q=is%3Aissue+guard-cf)) |
| `arm64xpe` | `-marm64x`, the aarch64 DLLs stay ARM64X | same three scripts link them with `--ld-path=<prefix>/bin/ld.lld` | `-m` takes `i386pe`, `i386pep`, `arm64pe`/`aarch64pe` only ([search](https://github.com/rui314/mold/issues?q=is%3Aissue+arm64x)) |
| `--require-defined` | `-fsanitize=address`, requires `___asan_seh_interceptor` | wrappers keep asan links on `lld` | ELF frontend only ([search](https://github.com/rui314/mold/issues?q=is%3Aissue+require-defined)) |
| armv7, arm64ec targets | `-mthumb2pe`, `arm64ecpe` | those targets keep `lld` for every link | no PE frontend for either machine ([search](https://github.com/rui314/mold/issues?q=is%3Aissue+thumb2pe)) |
| LTO on PE | `-flto` for a Windows target | those links keep `ld.lld`: the driver hands bitcode only to a linker it knows to take it, which for a MinGW target is `-fuse-ld=lld` alone, and answers every other linker with `unable to pass LLVM bit-code files to linker` ([mstorsjo/llvm-mingw#379](https://github.com/mstorsjo/llvm-mingw/issues/379), [llvm/llvm-project#161040](https://github.com/llvm/llvm-project/issues/161040)) | the PE frontend does have LTO of its own ([`coff/llvm_lto.rs`](https://github.com/rui314/mold/blob/main/coff/llvm_lto.rs)), but nothing reaches it through the driver |
| LTO on Mach-O | `-flto` for an Apple target | `ld64.mold` compiles the bitcode with the `libLTO.dylib` of the toolchain, which it finds in `lib` beside its `bin` (or `-lto_library`, `MOLD_LTO_LIBRARY`); only a toolchain without that library keeps those links on `ld64.lld` | the Mach-O frontend has LTO, through the LLVM C API ([`macho/lto.rs`](https://github.com/rui314/mold/blob/main/macho/lto.rs)) |

To see whether a gap is gone: rebuild mold from `main` (`build-mold.sh`, the CI
tarball) and either run `bin/ld.mold --help` for the option, or link something
that needs it.

When a gap starts working, remove its row from the table above and the matching
fallback; the architectures that mold covers are listed in `bin/.mold-info`,
written by `build-mold.sh`, and are what the scripts decide on.
- LTO. The ELF frontend links bitcode through the linker plugin interface,
  which is what the driver passes (`-plugin .../lib/LLVMgold.so`), so `-flto`
  works for the host once that plugin is part of the build. The PE and Mach-O
  frontends instead read the bitcode themselves and compile it with LLVM's LTO
  C API, which they load at run time. The driver only hands bitcode to a linker
  it knows to take it, though, and for a MinGW target that set is
  `-fuse-ld=lld` alone: every other linker is answered with `unable to pass
  LLVM bit-code files to linker` ([mstorsjo/llvm-mingw#379](https://github.com/mstorsjo/llvm-mingw/issues/379),
  [llvm/llvm-project#161040](https://github.com/llvm/llvm-project/issues/161040)).
  A `-flto` link for a Windows target therefore goes to `ld.lld` whatever is
  installed, which is why the wrappers keep it there for every architecture
  rather than only the ones that mold has no frontend for; the LTO of the PE
  frontend stays out of reach of the driver for now. An Apple target is not
  gated that way: `ld64.mold` compiles the bitcode with the `libLTO.dylib` it
  finds in `lib` next to its `bin` (or the one `-lto_library` or
  `MOLD_LTO_LIBRARY` names), so its `-flto` links stay mold, and only a
  toolchain without that library falls back to `ld64.lld`. A link for the host
  is the plugin case, and `wrappers/native-wrapper.sh` names
  `<prefix>/lib/libLTO.so` (or `.dylib`) in `MOLD_LTO_LIBRARY` for it, as mold
  does not search `lib` for the library. A build of this tree has both: `lto`
  is one of the `LLVM_TOOLCHAIN_TOOLS` that `build-llvm.sh` builds and installs,
  as `libLTO.so`, `libLTO.dylib` or `LTO.dll`, and `LLVMgold.so` is part of the
  same build on Unix. Both are kept by `strip-llvm.sh`, which keeps the tools
  that a link needs as well - `llvm-ar` and the librarian, `llvm-objcopy`,
  `llvm-dlltool`, and `llvm-config` to build against the LLVM the toolchain
  carries. A native toolchain also keeps `ld64.lld` and `dsymutil`, which a
  macOS build of the host programs needs. The test suite checks both cases: that
  a `-flto` link for a target reaches `ld.lld`, and that a host one reaches the
  mold of the toolchain when the toolchain carries the library.
The wrappers add `--ld-path=<prefix>/bin/ld.lld` (or `ld64.lld` for an Apple
target) before the user's own options, so an explicitly given `--ld-path` still
wins. Each of these fallbacks is one `case` in `wrappers/clang-target-wrapper.sh`
and `.c`, plus the `arch_ldflags` that the three runtime scripts add; drop them
as upstream implements the option, and mold links those cases as well.

Two behaviours that compiler-rt has to be told about: mold takes
`--version-script` where `lld` does not, which makes it ask for a library it
only builds outside Windows - the compiler-rt build tells it that version
scripts aren't available. And it opens a `/DEFAULTLIB:foo.lib` from an object
by that exact name, where `lld` tries `libfoo.a` as well, so that build adds
the `synchronization.lib` the Windows wait code asks for next to the
`libsynchronization.a` that mingw-w64 ships.

glibc baseline
--------------

A toolchain built on the newest Ubuntu asks for the glibc of that Ubuntu, so
its binaries don't run on systems that are older than the distribution it was
built on. The Linux builds therefore link against the sysroot of an old
distribution: `install-glibc-sysroot.sh` downloads the `libc6`, `libc6-dev` and
`linux-libc-dev` packages of that distribution for the architecture and unpacks
them into `<prefix>/<triple>/`, which is what the build passes to the compiler
as `--sysroot` and what the installed toolchain's wrapper uses as well, so what
is built with the toolchain asks for the same old glibc.

    ./build-all.sh --glibc-sysroot=2.17 --native <target-dir>
    ./install-glibc-sysroot.sh <target-dir> --version=2.28 --host=aarch64-unknown-linux-gnu

The version defaults to 2.17, the oldest glibc that has packages for x86_64;
aarch64 came later than that, so an aarch64 build defaults to 2.28, the glibc of
Debian 10 and of manylinux_2_28, and `--glibc-sysroot=` names the one to use.
Nothing is built from source - the `.deb` files of the distribution are
unpacked, which also gives the matching `ld.so`, headers and static libraries.

The sysroot is the plain directory `<prefix>/<triple>/`, with a
`.glibc-version` in it that records what it holds. The wrapper that the native
build is installed with points `--sysroot` at it when it is there, so a
toolchain that carries one needs no option. `check-glibc-baseline.sh` reports
the newest glibc that a binary, or a directory of them, asks for:

    ./check-glibc-baseline.sh --max=2.17 <target-dir>/bin

`--no-glibc-sysroot` builds against the glibc of the build machine instead, for
comparing. The CI does the check on what the toolchain builds, for the
programs, the libraries and the bundled libc++ of the host.

Building in MSYS2
-----------------

To build in MSYS2, install the following set of packages with `pacman -S --needed`:

    git wget mingw-w64-x86_64-gcc mingw-w64-x86_64-ninja mingw-w64-x86_64-cmake make mingw-w64-x86_64-python3 autoconf libtool


Status
------

The toolchain currently does support both C and C++, including support
for exception handling.


Known issues
------------

LLD, the LLVM linker, is what causes most of the major differences to the
normal GCC/binutils based MinGW.

- As this toolchain uses a different CRT and C++ standard library than
  most mingw toolchains, it is incompatible with object files and
  static libraries built with other toolchains. Mixing DLLs from other
  toolchains is supported, but only as long as CRT resources aren't
  shared across DLL boundaries (no sharing of file handles etc, and memory
  should be freed by the same DLL that allocated it).
- The windres replacement, llvm-rc, isn't very mature and doesn't support
  everything that GNU windres does.
- The toolchain defaults to using the Universal CRT and targeting Windows 7.
  These defaults can be changed in `build-mingw-w64.sh` though. The Universal
  CRT is only available out of the box since Windows 10, but can be
  [installed](https://www.microsoft.com/en-us/download/details.aspx?id=50410)
  on Vista or newer. For x86, there are also releases that run on
  msvcrt.dll.
- The toolchain uses Windows native TLS support, which doesn't work properly
  until Windows Vista. This has no effect on code not using thread local
  variables.
- The runtime libraries libunwind, libcxxabi and libcxx also assume that the
  target is Windows 7 or newer.
- Address sanitizer is only supported on x86.
- LLD doesn't support linker script (in the COFF part of LLD). Linker script can be used for
  reprogramming how the linker lays out the output, but is in most cases
  in MinGW setups only used for passing lists of object files to link.
  Passing lists of files can also be done with response files, which LLD does support.
  (This was fixed in qmake in [v5.12.0](https://code.qt.io/cgit/qt/qtbase.git/commit/?id=d92c25b1b4ac0423a824715a08b2db2def4b6e25), to use response
  files instead of linker script.)
- Libtool based projects fail to link with llvm-mingw if the project contains
  C++. (This often manifests with undefined symbols like `___chkstk_ms`,
  `__alloca` or `___divdi3`.)
  For such targets, libtool tries to detect which libraries to link
  by invoking the compiler with `$CC -v` and picking up the libraries that
  are linked by default, and then invoking the linker driver with `-nostdlib`
  and specifying the default libraries manually. In doing so, libtool fails
  to detect when clang is using compiler_rt instead of libgcc, because
  clang refers to it as an absolute path to a static library, instead of
  specifying a library path with `-L` and linking the library with `-l`.
  Clang is [reluctant to changing this behaviour](https://reviews.llvm.org/D51440).
  A [bug](https://debbugs.gnu.org/cgi/bugreport.cgi?bug=27866) has been filed
  with libtool, but no fix has been committed, and as libtool files are
  shipped with the projects that use them (bundled within the configure
  script), one has to update the configure script in each project to avoid
  the issue. This can either be done by installing libtool, patching it
  and running `autoreconf -fi` in the project, or by manually applying the
  fix on the shipped `configure` script. A patched version of libtool is
  [shipped in MSYS2](https://github.com/msys2/MINGW-packages/blob/95b093e888/mingw-w64-libtool/0011-Pick-up-clang_rt-static-archives-compiler-internal-l.patch)
  at least.
- Libtool, when running on Windows, prefers using linker script over
  response files, to pass long lists of object files to the linker driver,
  but LLD doesn't support linker script (as described above). This issue
  produces errors like `lld-link: error: .libs\libfoobar.la.lnkscript: unknown file type`.
  To fix this, the bundled libtool scripts has to be fixed like explained
  above, but this fix requires changes both to `configure` and a separate
  file named `ltmain.{in,sh}`. A fix for this is also
  [shipped in MSYS2](https://github.com/msys2/MINGW-packages/blob/95b093e888/mingw-w64-libtool/0012-Prefer-response-files-over-linker-scripts-for-mingw-.patch).

Additionally, one may run into other minor differences between GCC and clang.

PDB support
-----------

LLVM does [support](http://blog.llvm.org/2017/08/llvm-on-windows-now-supports-pdb-debug.html)
generating debug info in the PDB format. Since GNU binutils based mingw
environments don't support this, there's no predecent for what command
line parameters to use for this, and llvm-mingw produces debug info in
DWARF format by default.

To produce debug info in PDB format, you currently need to do the following
changes:

- Add `-gcodeview` to the compilation commands (e.g. in
  `wrappers/clang-target-wrapper.sh`), together with using `-g` as usual to
  enable debug info in general.
- Add `-Wl,--pdb=` to linking commands. This creates a PDB file at the same
  location as the output EXE/DLL, but with a PDB extension. (By passing
  `-Wl,--pdb=module.pdb` one can explicitly specify the name of the output
  PDB file.)

Even though LLVM supports this, there are some caveats with using it when
building in MinGW mode; Microsoft debuggers might have assumptions about
the C++ ABI used, which doesn't hold up with the Itanium ABI used in MinGW.
