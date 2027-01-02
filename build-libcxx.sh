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

BUILD_STATIC=ON
BUILD_SHARED=ON
CFGUARD_CFLAGS="-mguard=cf"

while [ $# -gt 0 ]; do
    if [ "$1" = "--disable-shared" ]; then
        BUILD_SHARED=OFF
    elif [ "$1" = "--enable-shared" ]; then
        BUILD_SHARED=ON
    elif [ "$1" = "--disable-static" ]; then
        BUILD_STATIC=OFF
    elif [ "$1" = "--enable-static" ]; then
        BUILD_STATIC=ON
    elif [ "$1" = "--enable-cfguard" ]; then
        CFGUARD_CFLAGS="-mguard=cf"
    elif [ "$1" = "--disable-cfguard" ]; then
        CFGUARD_CFLAGS=
    elif [ "$1" = "--native" ]; then
        NATIVE=1
    else
        PREFIX="$1"
    fi
    shift
done
if [ -z "$PREFIX" ]; then
    echo "$0 [--disable-shared] [--disable-static] [--enable-cfguard|--disable-cfguard] [--native] dest"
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
    # Only the runtimes for the host are built; see the end of this script.
    ARCHS=
fi

if [ ! -d llvm-project/libunwind ] || [ -n "$SYNC" ]; then
    CHECKOUT_ONLY=1 ./build-llvm.sh
fi

cd llvm-project

cd runtimes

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

if [ -n "$COMPILER_LAUNCHER" ]; then
    CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_C_COMPILER_LAUNCHER=$COMPILER_LAUNCHER"
    CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_CXX_COMPILER_LAUNCHER=$COMPILER_LAUNCHER"
fi

for arch in $ARCHS; do
    case $arch in
    arm64ec) ARM64X_FLAGS="-marm64x" ;;
    esac
done

for arch in $ARCHS; do
    [ -z "$CLEAN" ] || rm -rf build-$arch
    mkdir -p build-$arch
    cd build-$arch
    [ -n "$NO_RECONF" ] || rm -rf CMake*

    EXTRA_CFLAGS=""
    EXTRA_LDFLAGS=""
    arch_cfguard=$CFGUARD_CFLAGS
    arch_arm64x=$ARM64X_FLAGS
    arch_ldflags=""

    # -mguard=cf becomes a --guard-cf at link time, and -marm64x an arm64xpe,
    # neither of which mold implements. Those flags aren't dropped though:
    # CFG is what the release enables for these runtimes, and the arm64ec
    # targets link the DLLs through their import libraries, which only carry
    # the EC entry points in the ARM64X container. The links that need either
    # option are done by lld instead, all others go to mold.
    case " $MOLD_PE " in
    *" $arch "*)
        if [ -n "$arch_cfguard$arch_arm64x" ]; then
            echo "Linking the $arch runtimes with lld, mold has no --guard-cf or arm64xpe"
            arch_ldflags="--ld-path=$PREFIX/bin/ld.lld"
        fi
        ;;
    esac

    case $arch in
    i686|x86_64)
        # Force using the mingw stdio functions, for correct long double
        # printing.
        EXTRA_CFLAGS="-D__USE_MINGW_ANSI_STDIO=1"
        ;;
    aarch64)
        EXTRA_CFLAGS="$arch_arm64x"
        ;;
    arm64ec)
        continue
        ;;
    esac
    EXTRA_LDFLAGS="$arch_arm64x $arch_ldflags"

    cmake \
        ${CMAKE_GENERATOR+-G} "$CMAKE_GENERATOR" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$PREFIX/$arch-w64-mingw32" \
        -DCMAKE_C_COMPILER=$arch-w64-mingw32-clang \
        -DCMAKE_CXX_COMPILER=$arch-w64-mingw32-clang++ \
        -DCMAKE_CXX_COMPILER_TARGET=$arch-w64-windows-gnu \
        -DCMAKE_SYSTEM_NAME=Windows \
        -DCMAKE_C_COMPILER_WORKS=TRUE \
        -DCMAKE_CXX_COMPILER_WORKS=TRUE \
        -DCMAKE_AR="$PREFIX/bin/llvm-ar" \
        -DCMAKE_RANLIB="$PREFIX/bin/llvm-ranlib" \
        -DLLVM_ENABLE_RUNTIMES="libunwind;libcxxabi;libcxx" \
        -DLIBUNWIND_USE_COMPILER_RT=TRUE \
        -DLIBUNWIND_ENABLE_SHARED=$BUILD_SHARED \
        -DLIBUNWIND_ENABLE_STATIC=$BUILD_STATIC \
        -DLIBCXX_USE_COMPILER_RT=ON \
        -DLIBCXX_ENABLE_SHARED=$BUILD_SHARED \
        -DLIBCXX_ENABLE_STATIC=$BUILD_STATIC \
        -DLIBCXX_ENABLE_STATIC_ABI_LIBRARY=TRUE \
        -DLIBCXX_CXX_ABI=libcxxabi \
        -DLIBCXX_LIBDIR_SUFFIX="" \
        -DLIBCXX_INCLUDE_TESTS=FALSE \
        -DLIBCXX_INSTALL_MODULES=ON \
        -DLIBCXX_INSTALL_MODULES_DIR="$PREFIX/share/libc++/v1" \
        -DLIBCXX_ENABLE_ABI_LINKER_SCRIPT=FALSE \
        -DLIBCXXABI_USE_COMPILER_RT=ON \
        -DLIBCXXABI_USE_LLVM_UNWINDER=ON \
        -DLIBCXXABI_ENABLE_SHARED=OFF \
        -DLIBCXXABI_LIBDIR_SUFFIX="" \
        -DCMAKE_C_FLAGS_INIT="$arch_cfguard $EXTRA_CFLAGS" \
        -DCMAKE_CXX_FLAGS_INIT="$arch_cfguard $EXTRA_CFLAGS" \
        -DCMAKE_ASM_FLAGS_INIT="$EXTRA_CFLAGS" \
        -DCMAKE_SHARED_LINKER_FLAGS="$EXTRA_LDFLAGS" \
        $CMAKEFLAGS \
        ..

    cmake --build . ${CORES:+-j${CORES}}
    cmake --install .
    cd ..
done

if [ -n "$NATIVE" ]; then
    # The runtimes for the host itself, installed into the toolchain
    # ($PREFIX/include/c++/v1 and $PREFIX/lib), so that the toolchain's clang
    # can also build C++ programs for the machine it runs on. The clang picks
    # them up through the config file that install-wrappers.sh --native
    # installs, so build that after this.
    if [ ! -x "$PREFIX/bin/clang++" ]; then
        echo "error: $PREFIX doesn't look like an installed toolchain" 1>&2
        exit 1
    fi
    [ -z "$CLEAN" ] || rm -rf build-native
    mkdir -p build-native
    cd build-native
    [ -n "$NO_RECONF" ] || rm -rf CMake*

    # On macOS the unwinder is part of the operating system, and libc++
    # uses it directly; elsewhere the toolchain's own libunwind is used.
    case $(uname) in
    Darwin)
        NATIVE_RUNTIMES="libcxx;libcxxabi"
        NATIVE_UNWINDER_FLAGS="-DLIBCXXABI_USE_LLVM_UNWINDER=OFF"
        NATIVE_LIBUNWIND_FLAGS=
        # The minimum OS version ends up in the objects, and thus in every
        # binary that links them; libc++ itself requires macOS 11 or newer.
        : ${MACOS_REDIST_VERSION:=11.0}
        NATIVE_DEPLOYMENT_FLAGS="-DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOS_REDIST_VERSION"
        ;;
    *)
        NATIVE_RUNTIMES="libunwind;libcxxabi;libcxx"
        NATIVE_UNWINDER_FLAGS="-DLIBCXXABI_USE_LLVM_UNWINDER=ON"
        # Ask for the glibc of the old distribution, not for that of the build
        # machine. cmake's check for a working compiler links against the
        # libstdc++ of the build machine, which is not in the sysroot, so that
        # check is skipped.
        if [ -n "$GLIBC_SYSROOT" ]; then
            CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_C_FLAGS=--sysroot=$GLIBC_SYSROOT"
            CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_CXX_FLAGS=--sysroot=$GLIBC_SYSROOT"
            CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_EXE_LINKER_FLAGS=--sysroot=$GLIBC_SYSROOT"
            CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_SHARED_LINKER_FLAGS=--sysroot=$GLIBC_SYSROOT"
            CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_C_COMPILER_WORKS=TRUE"
            CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_CXX_COMPILER_WORKS=TRUE"
        fi
        NATIVE_LIBUNWIND_FLAGS="-DLIBUNWIND_USE_COMPILER_RT=TRUE -DLIBUNWIND_ENABLE_SHARED=$BUILD_SHARED -DLIBUNWIND_ENABLE_STATIC=$BUILD_STATIC"
        NATIVE_DEPLOYMENT_FLAGS=
        ;;
    esac

    cmake \
        ${CMAKE_GENERATOR+-G} "$CMAKE_GENERATOR" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_C_COMPILER="$PREFIX/bin/clang" \
        -DCMAKE_CXX_COMPILER="$PREFIX/bin/clang++" \
        -DCMAKE_AR="$PREFIX/bin/llvm-ar" \
        -DCMAKE_RANLIB="$PREFIX/bin/llvm-ranlib" \
        -DLLVM_ENABLE_RUNTIMES="$NATIVE_RUNTIMES" \
        $NATIVE_LIBUNWIND_FLAGS \
        $NATIVE_DEPLOYMENT_FLAGS \
        -DLIBCXX_USE_COMPILER_RT=ON \
        -DLIBCXX_ENABLE_SHARED=$BUILD_SHARED \
        -DLIBCXX_ENABLE_STATIC=$BUILD_STATIC \
        -DLIBCXX_ENABLE_STATIC_ABI_LIBRARY=TRUE \
        -DLIBCXX_CXX_ABI=libcxxabi \
        -DLIBCXX_INCLUDE_TESTS=FALSE \
        -DLIBCXX_INSTALL_MODULES=OFF \
        -DLIBCXX_ENABLE_ABI_LINKER_SCRIPT=FALSE \
        -DLIBCXXABI_USE_COMPILER_RT=ON \
        $NATIVE_UNWINDER_FLAGS \
        -DLIBCXXABI_ENABLE_SHARED=OFF \
        $CMAKEFLAGS \
        ..

    cmake --build . ${CORES:+-j${CORES}}
    cmake --install .
fi
