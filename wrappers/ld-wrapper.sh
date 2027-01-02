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

get_dir() {
    target="$1"
    while [ -L "$target" ]; do
        cd "$(dirname "$target")"
        target="$(readlink "$(basename "$target")")"
    done
    cd "$(dirname "$target")"
    pwd
}

DIR="$(get_dir "$0")"
export PATH="$DIR":"$PATH"

BASENAME="$(basename "$0")"
TARGET="${BASENAME%-*}"
DEFAULT_TARGET=x86_64-w64-mingw32
if [ "$TARGET" = "$BASENAME" ]; then
    TARGET=$DEFAULT_TARGET
fi
ARCH="${TARGET%%-*}"
TARGET_OS="${TARGET##*-}"
case $ARCH in
i686)    M=i386pe    ;;
x86_64)  M=i386pep   ;;
armv7)   M=thumb2pe  ;;
aarch64) M=arm64pe   ;;
arm64ec) M=arm64ecpe ;;
esac
FLAGS="-m $M"
case $TARGET_OS in
mingw32uwp)
    FLAGS="$FLAGS -lwindowsapp -lucrtapp"
    ;;
esac

# Link with the bundled mold where its GNU style PE frontend covers this
# machine, as every link of the toolchain does by default; lld stays the
# linker for the machines that have no frontend (armv7, arm64ec) and the
# fallback when no mold is installed.
LINKER="$DIR/ld.lld"
EXEEXT=""
if [ -f "$DIR/ld.lld.exe" ]; then
    LINKER="$DIR/ld.lld.exe"
    EXEEXT=.exe
fi
case $ARCH in
i686|i386)  MOLD_MACHINE=i686   ;;
x86_64)     MOLD_MACHINE=x86_64 ;;
aarch64)    MOLD_MACHINE=aarch64 ;;
*)          MOLD_MACHINE=       ;;
esac
if [ -n "$MOLD_MACHINE" ] && [ -f "$DIR/ld.mold$EXEEXT" ] &&
   [ -f "$DIR/.mold-info" ]; then
    . "$DIR/.mold-info"
    case " $MOLD_PE " in
    *" $MOLD_MACHINE "*)
        LINKER="$DIR/ld.mold$EXEEXT"
        ;;
    esac
fi

# mold compiles bitcode with the LTO library of the compiler and only looks for
# the bare name; point it at the copy in this toolchain, so that a link which
# hands bitcode to mold directly - ld64.mold always, ld.mold when something
# passes bitcode to it - works. A MinGW target never gets that far: the driver
# allows bitcode only to lld.
if [ -z "${MOLD_LTO_LIBRARY:-}" ]; then
    for lto in "$DIR/../lib/libLTO.so" "$DIR/../lib/libLTO.dylib" "$DIR/LTO.dll"; do
        if [ -f "$lto" ]; then
            MOLD_LTO_LIBRARY="$lto"
            export MOLD_LTO_LIBRARY
            break
        fi
    done
fi

exec "$LINKER" $FLAGS "$@"
