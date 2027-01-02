#!/bin/sh
#
# Copyright (c) 2026 LLVM Latest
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

# Point the clang configuration of the MinGW targets at the mold that
# build-mold.sh installed, for the architectures its GNU style PE frontend is
# known to cover: x86_64, i686 and aarch64. armv7 (thumb2pe) and arm64ec have
# no frontend upstream, and the release has none of them at all, so those keep
# the lld their configuration names. That is what build-mold.sh records in
# bin/.mold-info; without such a record nothing is configured.
#
# mold gets the whole GNU style link line from clang, -m i386pep included, so
# the one installed binary serves every architecture. The option is
# -fuse-ld=mold, which clang turns into ld.mold (ld64.mold for Mach-O) and
# looks for in -B, COMPILER_PATH, its own directory and PATH, in that order,
# so the binary next to the compiler is the one that is used, without a path
# that would go stale when the toolchain is moved. A -fuse-ld=lld given by the
# user still takes precedence over the one in this configuration, and the
# wrapper's --ld-path= over both. A path is never written here: clang resolves
# the name against its own directory first, so the configuration still points
# at the mold of the toolchain after it is moved or unpacked from an archive
# elsewhere, where a recorded path would be checked with can_execute and, if
# stale, would make clang refuse the whole link.

set -e

PREFIX=
ARCHS=

while [ $# -gt 0 ]; do
    case "$1" in
    --archs=*)
        ARCHS="${1#*=}"
        ;;
    *)
        PREFIX="$1"
        ;;
    esac
    shift
done
if [ -z "$PREFIX" ]; then
    echo $0 '--archs="<arch> ..." dest'
    exit 1
fi

if [ -z "$ARCHS" ]; then
    ARCHS="i686 x86_64 armv7 aarch64"
fi

PREFIX="$(cd "$PREFIX" && pwd)"

MOLD_LD=
for suffix in .exe ""; do
    if [ -x "$PREFIX/bin/ld.mold$suffix" ]; then
        MOLD_LD=ld.mold
        break
    fi
done

MOLD_PE=
if [ -f "$PREFIX/bin/.mold-info" ]; then
    . "$PREFIX/bin/.mold-info"
fi

for arch in $ARCHS; do
    case " $MOLD_PE " in
    *" $arch "*)
        ;;
    *)
        continue
        ;;
    esac
    if [ -z "$MOLD_LD" ]; then
        continue
    fi
    ld=$MOLD_LD
    cfg="$PREFIX/bin/$arch-w64-windows-gnu.cfg"
    if [ ! -f "$cfg" ]; then
        echo "No configuration for $arch in $PREFIX/bin" 1>&2
        continue
    fi
    # A configuration written by an older version of this script named the
    # binary with --ld-path=, which is no longer how it is spelled.
    sed -i.bak -e "/^--ld-path=$ld\$/d" "$cfg"
    rm -f "$cfg.bak"
    if ! grep -q -- "^-fuse-ld=mold\$" "$cfg"; then
        echo "-fuse-ld=mold" >> "$cfg"
    fi
    echo "Using mold for $arch ($ld)"
done
