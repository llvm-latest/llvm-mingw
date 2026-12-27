This Fork
==========

__Add some missing features and several improvements.__

- Support for building `Clang`/`Clang-Tidy`/`clangd`/`LLVM`/`LLDB` dynamic plugins
  - Add `clang`/`clang-c`/`clang-tidy`/`clangd`/`llvm`/`llvm-c`/`lldb` headers
  - Add `libclang` dynamic library
- Support for building single-architecture macOS binaries
- Use `mold` linker by default on Linux
- Build LLVM gold plugin `LLVMgold.so` for Linux
- Removed LLVM `NVPTX` target support
- Windows / macOS: Enabled `zlib-ng` and `zstd` supports for LLVM
- Linux (`x86_64` / `aarch64`): Enabled `zlib` and `zstd` supports for LLVM
- CI: Using the latest toolchains for building
- CI: Support for speedup building using `ccache`
- Support for building for the native (host) target on Linux and macOS with
  the same toolchain - usable as the system compiler, C++ builds included:
  `./build-all.sh --native <target-dir>`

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
macOS - with its own `clang`/`clang++` and its own compiler-rt, lld, libc++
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
  `--ld-path=ld.lld` on ELF - by name, which clang resolves next to itself - so
  that neither the host's gcc nor binutils are needed for linking.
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

The bundled `ld64.lld` is not used on macOS; the system linker is, together
with the libraries from the SDK, as that is the platform default.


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
