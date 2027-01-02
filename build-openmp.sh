#!/bin/sh
#
# Copyright (c) 2020 Martin Storsjo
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

CFGUARD_CFLAGS="-mguard=cf"

while [ $# -gt 0 ]; do
    case "$1" in
    --enable-cfguard)
        CFGUARD_CFLAGS="-mguard=cf"
        ;;
    --disable-cfguard)
        CFGUARD_CFLAGS=
        ;;
    --native)
        NATIVE=1
        ;;
    *)
        PREFIX="$1"
        ;;
    esac
    shift
done
if [ -z "$PREFIX" ]; then
    echo "$0 [--enable-cfguard|--disable-cfguard] [--native] dest"
    exit 1
fi

mkdir -p "$PREFIX"
PREFIX="$(cd "$PREFIX" && pwd)"

export PATH="$PREFIX/bin:$PATH"

# The MinGW architectures that the installed mold links, including the GNU style
# PE frontend it has for them, as recorded by build-mold.sh.
MOLD_PE=
if [ -f "$PREFIX/bin/.mold-info" ]; then
    . "$PREFIX/bin/.mold-info"
fi

: ${ARCHS:=${TOOLCHAIN_ARCHS-i686 x86_64 armv7 aarch64 arm64ec}}

if [ -n "$NATIVE" ]; then
    # Only the runtime for the host is built; see the end of this script.
    ARCHS=
fi

if [ ! -d llvm-project/openmp ] || [ -n "$SYNC" ]; then
    CHECKOUT_ONLY=1 ./build-llvm.sh
fi

cd llvm-project/runtimes

if command -v ninja >/dev/null; then
    CMAKE_GENERATOR="Ninja"
else
    : ${CORES:=$(nproc 2>/dev/null)}
    : ${CORES:=$(sysctl -n hw.ncpu 2>/dev/null)}
    : ${CORES:=4}

    case $(uname) in
    MINGW*)
        CMAKE_GENERATOR="MSYS Makefiles"
        ;;
    esac
fi

ARM64X_FLAGS=""
for arch in $ARCHS; do
    case $arch in
    arm64ec) ARM64X_FLAGS="-marm64x" ;;
    esac
done

for arch in $ARCHS; do
    CMAKEFLAGS=""
    if [ -n "$COMPILER_LAUNCHER" ]; then
        CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_C_COMPILER_LAUNCHER=$COMPILER_LAUNCHER"
        CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_CXX_COMPILER_LAUNCHER=$COMPILER_LAUNCHER"
    fi

    arch_cfguard=$CFGUARD_CFLAGS
    arch_arm64x=$ARM64X_FLAGS
    arch_ldflags=""

    # -mguard=cf becomes a --guard-cf at link time, and -marm64x an arm64xpe,
    # neither of which mold implements. Those flags aren't dropped though:
    # CFG is what the release enables for this runtime, and the arm64ec
    # targets link the DLL through its import library, which only carries the
    # EC entry points in the ARM64X container. The links that need either
    # option are done by lld instead, all others go to mold.
    case " $MOLD_PE " in
    *" $arch "*)
        if [ -n "$arch_cfguard$arch_arm64x" ]; then
            echo "Linking the $arch OpenMP runtime with lld, mold has no --guard-cf or arm64xpe"
            arch_ldflags="--ld-path=$PREFIX/bin/ld.lld"
        fi
        ;;
    esac

    case $arch in
    x86_64)
        CMAKEFLAGS="$CMAKEFLAGS -DLIBOMP_ASMFLAGS=-m64"
        ;;
    aarch64)
        FLAGS="$arch_arm64x"
        ;;
    arm64ec)
        continue
        ;;
    esac

    [ -z "$CLEAN" ] || rm -rf build-openmp-$arch
    mkdir -p build-openmp-$arch
    cd build-openmp-$arch
    [ -n "$NO_RECONF" ] || rm -rf CMake*

    cmake \
        ${CMAKE_GENERATOR+-G} "$CMAKE_GENERATOR" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$PREFIX/$arch-w64-mingw32" \
        -DCMAKE_C_COMPILER=$arch-w64-mingw32-clang \
        -DCMAKE_CXX_COMPILER=$arch-w64-mingw32-clang++ \
        -DCMAKE_RC_COMPILER=$arch-w64-mingw32-windres \
        -DCMAKE_ASM_MASM_COMPILER=llvm-ml \
        -DCMAKE_SYSTEM_NAME=Windows \
        -DCMAKE_AR="$PREFIX/bin/llvm-ar" \
        -DCMAKE_RANLIB="$PREFIX/bin/llvm-ranlib" \
        -DLLVM_ENABLE_RUNTIMES="openmp" \
        -DLIBOMP_ENABLE_SHARED=TRUE \
        -DCMAKE_C_FLAGS_INIT="$arch_cfguard $FLAGS" \
        -DCMAKE_CXX_FLAGS_INIT="$arch_cfguard $FLAGS" \
        -DCMAKE_SHARED_LINKER_FLAGS="$FLAGS $arch_ldflags" \
        $CMAKEFLAGS \
        ..
    cmake --build . ${CORES:+-j${CORES}}
    cmake --install .
    rm -f $PREFIX/$arch-w64-mingw32/bin/*iomp5md*
    rm -f $PREFIX/$arch-w64-mingw32/lib/*iomp5md*
    cd ..
done

if [ -n "$NATIVE" ]; then
    # The OpenMP runtime for the host itself, installed into the toolchain
    # ($PREFIX/lib/libomp, $PREFIX/include/omp.h), so that -fopenmp works for
    # native builds too. The runtime is written in C++, and is built with the
    # bundled libc++, so that the host's libstdc++ isn't pulled in.
    # The search path and the rpath are only meaningful when linking; keeping
    # them out of the compile flags as well avoids clang warning about unused
    # command line arguments for every single object file.
    NATIVE_CXXFLAGS="-stdlib=libc++"
    NATIVE_LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
    # Ask for the glibc of the old distribution, not for that of the build
    # machine, which is what libgomp would otherwise ask for.
    if [ "$(uname)" = Linux ] && [ -n "$GLIBC_SYSROOT" ]; then
        NATIVE_CXXFLAGS="$NATIVE_CXXFLAGS --sysroot=$GLIBC_SYSROOT"
        NATIVE_LDFLAGS="$NATIVE_LDFLAGS --sysroot=$GLIBC_SYSROOT -lm -lrt -lpthread -ldl"
        # See build-libcxx.sh: the libstdc++ of the build machine, which
        # clang++ would use to check itself, is not in the sysroot.
        CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_C_COMPILER_WORKS=TRUE"
        CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_CXX_COMPILER_WORKS=TRUE"
    fi

    # On macOS, build the runtime for the same minimum OS version as the rest,
    # rather than for the version of the build machine: the deployment target
    # ends up in the dylib, and linking it into a program that aims for an
    # older system both warns and gives a runtime that doesn't load there.
    case $(uname) in
    Darwin)
        : ${MACOS_REDIST_VERSION:=11.0}
        CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOS_REDIST_VERSION"
        ;;
    esac

    # Keyed off the target of the toolchain, not off the machine running the
    # build - this may be an aarch64 toolchain run under emulation.
    case $("$PREFIX/bin/clang" -print-target-triple) in
    x86_64-*)
        CMAKEFLAGS="$CMAKEFLAGS -DLIBOMP_ASMFLAGS=-m64"
        ;;
    esac

    [ -z "$CLEAN" ] || rm -rf build-native
    mkdir -p build-native
    cd build-native
    [ -n "$NO_RECONF" ] || rm -rf CMake*
    # LIBOMP_OMPD_SUPPORT, the debugger support for the runtime itself, needs
    # the LLVM headers; leave it out.
    cmake \
        ${CMAKE_GENERATOR+-G} "$CMAKE_GENERATOR" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_C_COMPILER="$PREFIX/bin/clang" \
        -DCMAKE_CXX_COMPILER="$PREFIX/bin/clang++" \
        -DCMAKE_AR="$PREFIX/bin/llvm-ar" \
        -DCMAKE_RANLIB="$PREFIX/bin/llvm-ranlib" \
        -DLLVM_ENABLE_RUNTIMES="openmp" \
        -DLIBOMP_ENABLE_SHARED=TRUE \
        -DLIBOMP_OMPD_SUPPORT=OFF \
        -DCMAKE_CXX_FLAGS_INIT="$NATIVE_CXXFLAGS" \
        -DCMAKE_EXE_LINKER_FLAGS_INIT="$NATIVE_LDFLAGS" \
        -DCMAKE_SHARED_LINKER_FLAGS_INIT="$NATIVE_LDFLAGS" \
        -DCMAKE_MODULE_LINKER_FLAGS_INIT="$NATIVE_LDFLAGS" \
        $CMAKEFLAGS \
        ..
    cmake --build . ${CORES:+-j${CORES}}
    cmake --install .
    rm -f "$PREFIX"/lib/*iomp5*
    cd ..
fi
