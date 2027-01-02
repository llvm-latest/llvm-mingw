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

USE_CFLAGS="-g -O2"
CFGUARD_CFLAGS="-mguard=cf"

while [ $# -gt 0 ]; do
    case "$1" in
    --enable-cfguard)
        CFGUARD_CFLAGS="-mguard=cf"
        ;;
    --disable-cfguard)
        CFGUARD_CFLAGS=
        ;;
    *)
        PREFIX="$1"
        ;;
    esac
    shift
done
if [ -z "$PREFIX" ]; then
    echo "$0 [--enable-cfguard|--disable-cfguard] dest"
    exit 1
fi
mkdir -p "$PREFIX"
PREFIX="$(cd "$PREFIX" && pwd)"
export PATH="$PREFIX/bin:$PATH"
unset CC

# The MinGW architectures that the installed mold links, including the GNU style
# PE frontend it has for them, as recorded by build-mold.sh.
MOLD_PE=
if [ -f "$PREFIX/bin/.mold-info" ]; then
    . "$PREFIX/bin/.mold-info"
fi

# The bundled lld, which the fallbacks below name: a Windows package has it as
# ld.lld.exe, other platforms as ld.lld.
LLD_BIN=$PREFIX/bin/ld.lld
[ -x "$LLD_BIN" ] || LLD_BIN=$PREFIX/bin/ld.lld.exe

: ${CORES:=$(nproc 2>/dev/null)}
: ${CORES:=$(sysctl -n hw.ncpu 2>/dev/null)}
: ${CORES:=4}
: ${ARCHS:=${TOOLCHAIN_ARCHS-i686 x86_64 armv7 aarch64 arm64ec}}

if [ ! -d mingw-w64 ] || [ -n "$SYNC" ]; then
    CHECKOUT_ONLY=1 ./build-mingw-w64.sh
fi

MAKE=make
if command -v gmake >/dev/null; then
    MAKE=gmake
fi

ARM64X_FLAGS=""
for arch in $ARCHS; do
    case $arch in
    arm64ec) ARM64X_FLAGS="-marm64x" ;;
    esac
done

cd mingw-w64/mingw-w64-libraries
for lib in winpthreads winstorecompat; do
    cd $lib
    FLAGS=""
    for arch in $ARCHS; do
        arch_cfguard=$CFGUARD_CFLAGS
        arch_arm64x=$ARM64X_FLAGS
        arch_ldflags=""

        # -mguard=cf becomes a --guard-cf at link time, and -marm64x an
        # arm64xpe, neither of which mold implements. Those flags aren't
        # dropped though: CFG is what the release enables for this library,
        # and the arm64ec targets link the DLL through its import library,
        # which only carries the EC entry points in the ARM64X container. The
        # links that need either option are done by lld instead, all others go
        # to mold.
        case " $MOLD_PE " in
        *" $arch "*)
            if [ -n "$arch_cfguard$arch_arm64x" ]; then
                echo "Linking $lib for $arch with lld, mold has no --guard-cf or arm64xpe"
                arch_ldflags="--ld-path=$LLD_BIN"
            fi
            ;;
        esac

        case $arch in
        aarch64)
            FLAGS="$arch_arm64x"
            ;;
        arm64ec)
            continue
            ;;
        esac

        [ -z "$CLEAN" ] || rm -rf build-$arch
        if [ -z "$COMPILER_LAUNCHER" ]; then
            export CC=$arch-w64-mingw32-gcc
            export CXX=$arch-w64-mingw32-g++
        else
            export CC="$COMPILER_LAUNCHER $arch-w64-mingw32-gcc"
            export CXX="$COMPILER_LAUNCHER $arch-w64-mingw32-g++"
        fi

        mkdir -p build-$arch
        cd build-$arch
        arch_prefix="$PREFIX/$arch-w64-mingw32"
        ../configure --host=$arch-w64-mingw32 --prefix="$arch_prefix" --libdir="$arch_prefix/lib" \
            --enable-silent-rules \
            CFLAGS="$USE_CFLAGS $arch_cfguard $FLAGS" \
            CXXFLAGS="$USE_CFLAGS $arch_cfguard $FLAGS" \
            LDFLAGS="$FLAGS $arch_ldflags"
        $MAKE -j$CORES
        $MAKE install
        cd ..
        mkdir -p "$arch_prefix/share/mingw32"
        install -m644 COPYING "$arch_prefix/share/mingw32/COPYING.${lib}.txt"
    done
    cd ..
done
