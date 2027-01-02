#!/bin/sh
#
# Copyright (c) 2018 Martin Storsjo
#
# Permission to use, copy, modify, and/or distribute this software for any
# purpose with or without fee is hereby granted, provided that the above
# copyright notice and this permission notice appear in all copies.
#
# THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
# WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
# MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
# ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
# WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
# ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
# OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

set -e

. ./logging.sh

HOST_CLANG=
LLVM_ARGS=""
MINGW_ARGS=""
CFGUARD_ARGS="--enable-cfguard"
HOST_ARGS=""

while [ $# -gt 0 ]; do
    case "$1" in
    --enable-asserts|--disable-dylib|--with-clang|--thinlto|--use-linker=*)
        LLVM_ARGS="$LLVM_ARGS $1"
        ;;
    --host-clang|--host-clang=*)
        HOST_CLANG=${1#--host-clang}
        HOST_CLANG=${HOST_CLANG#=}
        HOST_CLANG=${HOST_CLANG:-clang}
        ;;
    --full-llvm)
        LLVM_ARGS="$LLVM_ARGS $1"
        FULL_LLVM=1
        ;;
    --with-python)
        WITH_PYTHON=1
        ;;
    --with-zlib)
        WITH_ZLIB=1
        ;;
    --with-zstd)
        WITH_ZSTD=1
        ;;
    --disable-lldb)
        LLVM_ARGS="$LLVM_ARGS $1"
        NO_LLDB=1
        ;;
    --disable-lldb-mi)
        NO_LLDB_MI=1
        ;;
    --disable-clang-tools-extra)
        LLVM_ARGS="$LLVM_ARGS $1"
        ;;
    --with-default-msvcrt=*)
        MINGW_ARGS="$MINGW_ARGS $1"
        ;;
    --with-default-win32-winnt=*)
        MINGW_ARGS="$MINGW_ARGS $1"
        ;;
    --enable-cfguard)
        CFGUARD_ARGS="--enable-cfguard"
        ;;
    --disable-cfguard)
        CFGUARD_ARGS="--disable-cfguard"
        ;;
    --no-runtimes)
        NO_RUNTIMES=1
        ;;
    --host=*)
        HOST_ARGS="$HOST_ARGS $1"
        ;;
    --no-tools)
        NO_TOOLS=1
        ;;
    --no-mold)
        NO_MOLD=1
        ;;
    --glibc-sysroot=*)
        GLIBC_SYSROOT_ARGS="$GLIBC_SYSROOT_ARGS --version=${1#*=}"
        ;;
    --no-glibc-sysroot)
        NO_GLIBC_SYSROOT=1
        ;;
    --wipe-runtimes)
        WIPE_RUNTIMES=1
        ;;
    --clean-runtimes)
        CLEAN_RUNTIMES=1
        ;;
    --llvm-only)
        LLVM_ONLY=1
        ;;
    --native)
        NATIVE=1
        ;;
    --stage1)
        STAGE1=1
        LLVM_ARGS="$LLVM_ARGS --disable-lldb --disable-clang-tools-extra"
        NO_LLDB=1
        ;;
    --build-instrumented-with-host-clang)
        BUILD_INSTRUMENTED_WITH_HOST_CLANG=1
        ;;
    --profile|--profile=*)
        case "$1" in
        --profile=*)
            INSTRUMENTATION="=${1#*=}"
            ;;
        esac
        PROFILE=1
        LLVM_ARGS="$LLVM_ARGS --disable-lldb --disable-clang-tools-extra --with-clang --disable-dylib --instrumented$INSTRUMENTATION"
        NO_LLDB=1
        LLVM_ONLY=1
        ;;
    --pgo|--pgo=*)
        PGO=1
        LLVM_ARGS="$LLVM_ARGS --with-clang $1"
        ;;
    --full-pgo|--full-pgo=*)
        case "$1" in
        --full-pgo=*)
            INSTRUMENTATION="=${1#*=}"
            ;;
        esac
        PGO=1
        FULL_PGO=1
        ;;
    *)
        if [ -n "$PREFIX" ]; then
            if [ -n "$PREFIX_PGO" ]; then
                echo Unrecognized parameter $1
                exit 1
            fi
            PREFIX_PGO="$1"
        else
            PREFIX="$1"
        fi
        ;;
    esac
    shift
done
if [ -z "$PREFIX" ]; then
    echo "$0 [--host-clang[=clang]] [--enable-asserts] [--disable-dylib] [--with-clang] [--use-linker=linker] [--thinlto] [--full-llvm] [--disable-lldb] [--disable-lldb-mi] [--disable-clang-tools-extra] [--host=triple] [--with-default-win32-winnt=0x601] [--with-default-msvcrt=ucrt] [--enable-cfguard|--disable-cfguard] [--no-runtimes] [--llvm-only] [--no-tools] [--wipe-runtimes] [--clean-runtimes] [--stage1] [--profile[=type]] [--pgo[=profile]] [--full-pgo[=type]] [--native] [--glibc-sysroot=<version>] dest [pgo-dest]"
    exit 1
fi
if [ -n "$PREFIX_PGO" ] && [ -z "$PGO" ] && [ -z "$FULL_PGO" ]; then
    echo Unrecognized parameter $PREFIX_PGO
    exit 1
fi
if [ -n "$NATIVE" ]; then
    case $(uname) in
    MINGW*)
        echo "warning: --native is only supported on Linux and macOS; ignoring it" 1>&2
        NATIVE=
        ;;
    esac
fi

if [ -z "$STAGE1" ] && [ -z "$INSTRUMENTATION" ]; then
    RELEASE_BUILD=1
fi

for dep in git cmake ${HOST_CLANG}; do
    if ! command -v $dep >/dev/null; then
        echo "$dep not installed. Please install it and retry" 1>&2
        exit 1
    fi
done

if [ -n "${HOST_CLANG}" ] && [ "${CFGUARD_ARGS}" = "--enable-cfguard"  ]; then
    "${HOST_CLANG}" -target x86_64-w64-mingw32 -c -x c -o - - -Werror -mguard=cf </dev/null >/dev/null 2>/dev/null || CFGUARD_ARGS="--disable-cfguard"
fi

if [ -n "$FULL_PGO" ]; then
    if [ -z "$PREFIX_PGO" ]; then
        echo Must provide a second destination for a PGO build
        exit 1
    fi
    ./build-all.sh "$PREFIX" --stage1 $LLVM_ARGS $MINGW_ARGS $CFGUARD_ARGS
    unset COMPILER_LAUNCHER
    ./build-all.sh "$PREFIX" --profile$INSTRUMENTATION $LLVM_ARGS
    ./build-all.sh "$PREFIX" "$PREFIX_PGO" --thinlto --pgo --llvm-only $LLVM_ARGS
    # If one already has a usable profile, one could also do the following
    # two steps only:
    # ./build-all.sh "$PREFIX" --stage1 --llvm-only
    # ./build-all.sh "$PREFIX" "$PREFIX_PGO" --pgo
    exit 0
fi

if [ -n "$PROFILE" ]; then
    # Use host Clang with ccache to accelerate the llvm instrumented build
    if [ -z "$BUILD_INSTRUMENTED_WITH_HOST_CLANG" ]; then
        export PATH=$PREFIX/bin:$PATH
    fi
    STAGE1_PREFIX=$PREFIX
    PREFIX=/tmp/dummy-prefix
elif [ -n "$PGO" ]; then
    if [ -z "$PREFIX_PGO" ]; then
        echo Must provide a second destination for a PGO build
        exit 1
    fi
    export PATH=$PREFIX/bin:$PATH
    STAGE1_PREFIX=$PREFIX
    PREFIX=$PREFIX_PGO

    if [ -n "$LLVM_ONLY" ] && [ "$PREFIX" != "$STAGE1_PREFIX" ] ; then
        # Only rebuilding LLVM, not any runtimes. Copy the stage1 toolchain
        # and rebuild LLVM on top of it.
        rm -rf $PREFIX
        mkdir -p "$(dirname "$PREFIX")"
        cp -a "$STAGE1_PREFIX" "$PREFIX"
        # Remove the native Linux/macOS runtimes which aren't needed in
        # the final distribution.
        rm -rf "$PREFIX"/lib/clang/*/lib/darwin
        rm -rf "$PREFIX"/lib/clang/*/lib/linux
    fi
fi

if [ "$(uname)" = "Darwin" ]; then
    if [ -n "$PROFILE" ] || [ -n "$PGO" ]; then
        # Using a custom Clang, which doesn't find the SDK automatically.
        # CMake sets this automatically, but if using the compiler directly,
        # this is needed. (If compilation uses "cc" or "gcc", it will miss
        # the stage1 llvm-mingw toolchain and use the system compiler anyway.)
        export SDKROOT=$(xcrun --show-sdk-path)
    fi
fi

if [ -z "$NO_MOLD" ]; then
    # Install mold into the toolchain before anything gets built, so that the
    # host tools that are built below link with it, rather than with whatever
    # linker the host happens to have. build-llvm.sh picks it up from the
    # PATH, and install-wrappers.sh points the toolchain at it afterwards.
    ./build-mold.sh $PREFIX $HOST_ARGS
    # mold must not be put on the PATH here: the toolchain in $PREFIX is still
    # incomplete at this point (bin/gcc and bin/cc exist once install-wrappers.sh
    # has run, but the libraries it links against are built later), and the
    # helpers that are built below must not pick it up. The scripts that link
    # programs name the binary explicitly instead (-fuse-ld=mold with
    # -B$PREFIX/bin, --ld-path in build-llvm.sh).
fi

if [ -z "$NO_GLIBC_SYSROOT" ] && [ "$(uname)" = "Linux" ] && [ -z "$HOST" ]; then
    # Install the sysroot of an old glibc before anything is built, so that
    # the host binaries ask for that glibc instead of the one of the build
    # machine. The build scripts take it from the environment, and
    # install-wrappers.sh points the toolchain at it afterwards.
    GLIBC_HOST="$(uname -m)-unknown-linux-gnu"
    # 2.17 has no packages for the architectures that came later; the oldest
    # that has them there is the 2.28 of Debian 10, the glibc of
    # manylinux_2_28, so an aarch64 build asks for that one by default.
    if [ -z "$GLIBC_SYSROOT_ARGS" ] && [ "$(uname -m)" != "x86_64" ]; then
        GLIBC_SYSROOT_ARGS="--version=2.28"
    fi
    ./install-glibc-sysroot.sh $PREFIX $GLIBC_SYSROOT_ARGS
    GLIBC_SYSROOT="$PREFIX/$GLIBC_HOST"
    if [ -d "$GLIBC_SYSROOT" ]; then
        export GLIBC_SYSROOT
    fi
fi

if [ -z "$NO_TOOLS" ]; then
    if [ -z "${HOST_CLANG}" ]; then
        if [ -n "$WITH_PYTHON" ]; then
            ./build-python.sh $PREFIX $HOST_ARGS
            LLVM_ARGS="$LLVM_ARGS --with-python"
        fi

        if [ -n "$WITH_ZLIB" ]; then
            ./build-zlib.sh $PREFIX $HOST_ARGS
            LLVM_ARGS="$LLVM_ARGS --with-zlib"
        fi

        if [ -n "$WITH_ZSTD" ]; then
            ./build-zstd.sh $PREFIX $HOST_ARGS
            LLVM_ARGS="$LLVM_ARGS --with-zstd"
        fi

        ./build-llvm.sh $PREFIX $LLVM_ARGS $HOST_ARGS

        if [ -n "$PROFILE" ]; then
            ./pgo-training.sh llvm-project/llvm/build-instrumented $STAGE1_PREFIX
            exit 0
        fi
        if [ -z "$NO_LLDB" ] && [ -z "$NO_LLDB_MI" ]; then
            ./build-lldb-mi.sh $PREFIX $HOST_ARGS ${WITH_ZLIB+--with-zlib} ${WITH_ZSTD+--with-zstd}
        fi
        if [ -z "$FULL_LLVM" ]; then
            ./strip-llvm.sh $PREFIX $HOST_ARGS ${RELEASE_BUILD+--release-build} ${NATIVE+--native}
        fi
        if [ -n "$STAGE1" ]; then
            if [ "$(uname)" = "Darwin" ]; then
                ./build-llvm.sh $PREFIX --macos-native-tools
            fi
            # Build runtimes. On Linux, this is needed for profiling.
            # On macOS, it is also needed for OS availability helpers like
            # __isPlatformVersionAtLeast.
            ./build-compiler-rt.sh --native $PREFIX
        fi
    fi
    if [ -n "$LLVM_ONLY" ]; then
        exit 0
    fi
    ./install-wrappers.sh $PREFIX $HOST_ARGS ${HOST_CLANG:+--host-clang=$HOST_CLANG}
    ./build-mingw-w64-tools.sh $PREFIX $HOST_ARGS
fi
if [ -n "$NO_RUNTIMES" ]; then
    exit 0
fi
if [ -n "$WIPE_RUNTIMES" ]; then
    # Remove the runtime code built previously.
    #
    # This roughly matches the setup as if --no-runtimes had been passed,
    # except that compiler-rt headers are left installed in lib/clang/*/include.
    rm -rf $PREFIX/*-w64-mingw32 $PREFIX/lib/clang/*/lib
fi
if [ -n "$CLEAN_RUNTIMES" ]; then
    export CLEAN=1
fi
./build-mingw-w64.sh $PREFIX $MINGW_ARGS $CFGUARD_ARGS
./build-compiler-rt.sh $PREFIX $CFGUARD_ARGS
./build-libcxx.sh $PREFIX $CFGUARD_ARGS
./build-mingw-w64-libraries.sh $PREFIX $CFGUARD_ARGS
./build-compiler-rt.sh $PREFIX --build-sanitizers # CFGUARD_ARGS intentionally omitted
./build-openmp.sh $PREFIX $CFGUARD_ARGS
if [ -n "$NATIVE" ]; then
    # The runtimes, the libc++, the OpenMP runtime and the configuration for
    # the host itself, so that the toolchain also can build for the machine it
    # is running on. The config is installed last, as it makes clang prefer
    # the libc++ built here.
    PATH=$PREFIX/bin:$PATH ./build-compiler-rt.sh --native $PREFIX
    ./build-libcxx.sh --native $PREFIX
    ./build-openmp.sh --native $PREFIX
    ./install-wrappers.sh --native $PREFIX
fi
