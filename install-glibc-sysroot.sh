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

# Install the sysroot of an old glibc into the toolchain, so that what is
# built against it asks for that glibc instead of the one of the build machine.
# The sysroot is the plain directory $PREFIX/<triple>/ that install-wrappers.sh
# points clang at with --sysroot; the pinned packages of the distribution are
# downloaded and unpacked, nothing is built.

set -e

. "$(dirname "$0")/logging.sh"

log_start "Install glibc sysroot"

: ${GLIBC_SYSROOT_VERSION:=2.17}

unset HOST
MIRROR=
while [ $# -gt 0 ]; do
    case "$1" in
    --host=*)
        HOST="${1#*=}"
        ;;
    --version=*)
        GLIBC_SYSROOT_VERSION="${1#*=}"
        ;;
    --mirror=*)
        MIRROR="${1#*=}"
        ;;
    *)
        PREFIX="$1"
        ;;
    esac
    shift
done
if [ -z "$PREFIX" ]; then
    echo "$0 [--host=triple] [--version=x.y] [--mirror=url] dest" 1>&2
    exit 1
fi

case $(uname) in
Linux)
    ;;
*)
    echo "$0: only the Linux hosts have a glibc to link against; nothing to do" 1>&2
    exit 0
    ;;
esac

if [ -z "$HOST" ]; then
    case $(uname -m) in
    x86_64 | amd64)
        HOST=x86_64-unknown-linux-gnu
        ;;
    aarch64 | arm64)
        HOST=aarch64-unknown-linux-gnu
        ;;
    *)
        echo "$0: no glibc packages known for $(uname -m)" 1>&2
        exit 1
        ;;
    esac
fi
case "${HOST%%-*}" in
x86_64)
    DEBARCH=amd64
    ;;
aarch64)
    DEBARCH=arm64
    ;;
*)
    echo "$0: no glibc packages known for ${HOST%%-*}" 1>&2
    exit 1
    ;;
esac

case "$GLIBC_SYSROOT_VERSION" in
2.17)
    # Ubuntu 13.10, where glibc 2.17 was released, and the last one without
    # arm64 packages.
    if [ "$DEBARCH" != amd64 ]; then
        echo "$0: glibc 2.17 has no $DEBARCH packages; Ubuntu's arm64 archives" \
            "start at 14.04 with glibc 2.19 (use --version=2.28)" 1>&2
        exit 1
    fi
    : ${MIRROR:=http://old-releases.ubuntu.com/ubuntu}
    PACKAGES="
        pool/main/e/eglibc/libc6_2.17-93ubuntu4_amd64.deb
        pool/main/e/eglibc/libc6-dev_2.17-93ubuntu4_amd64.deb
        pool/main/l/linux/linux-libc-dev_3.11.0-12.19_amd64.deb
    "
    ;;
2.28)
    # Debian 10, the glibc of manylinux_2_28.
    : ${MIRROR:=http://archive.debian.org/debian}
    PACKAGES="
        pool/main/g/glibc/libc6_2.28-10+deb10u1_$DEBARCH.deb
        pool/main/g/glibc/libc6-dev_2.28-10+deb10u1_$DEBARCH.deb
        pool/main/l/linux/linux-libc-dev_4.19.249-2_$DEBARCH.deb
    "
    ;;
*)
    echo "$0: no packages known for glibc $GLIBC_SYSROOT_VERSION" 1>&2
    exit 1
    ;;
esac

if ! command -v dpkg-deb >/dev/null; then
    echo "dpkg-deb not installed. Please install it and retry" 1>&2
    exit 1
fi

SYSDIR="$PREFIX/$HOST"
if [ "$(cat "$SYSDIR/.glibc-version" 2>/dev/null)" = \
        "$GLIBC_SYSROOT_VERSION" ]; then
    echo "glibc $GLIBC_SYSROOT_VERSION is already installed in $SYSDIR"
    exit 0
fi

mkdir -p glibc-packages
for p in $PACKAGES; do
    f=glibc-packages/$(basename $p)
    if ! dpkg-deb --info "$f" >/dev/null 2>&1; then
        # Not there yet, or a mirror that answered with an error page.
        rm -f "$f"
        echo "Downloading $MIRROR/$p"
        curl -fsSL -o "$f" "$MIRROR/$p"
        if ! dpkg-deb --info "$f" >/dev/null 2>&1; then
            rm -f "$f"
            echo "$0: $MIRROR/$p is not a package; try --mirror=" 1>&2
            exit 1
        fi
    fi
done

# Start from scratch, to leave nothing of an older version behind.
rm -rf "$SYSDIR"
mkdir -p "$SYSDIR"
for p in $PACKAGES; do
    dpkg-deb -x "glibc-packages/$(basename $p)" "$SYSDIR"
done
echo "$GLIBC_SYSROOT_VERSION" > "$SYSDIR/.glibc-version"

# The packages have absolute links such as /lib/x86_64-linux-gnu/libdl.so.2,
# which would resolve to files of the host; make them relative.
SYSDIR=$(cd "$SYSDIR" && pwd -P)
find "$SYSDIR" -type l -lname '/*' | while read -r l; do
    t=$(readlink "$l")
    r=$(realpath --relative-to="$(dirname "$l")" "$SYSDIR$t") || continue
    ln -sfn "$r" "$l"
done

if [ ! -f "$SYSDIR/usr/include/stdio.h" ] ||
   [ -z "$(find "$SYSDIR" -name libc.so.6 | head -1)" ]; then
    echo "$0: the unpacked packages don't look like a sysroot" 1>&2
    exit 1
fi

# clang looks for the startup files of gcc, and for libgcc where the
# compiler-rt builtins are not used, within the sysroot, which has the C
# library only; take them from the gcc of the build machine.
if [ "$DEBARCH" = "$(dpkg --print-architecture)" ] &&
   command -v gcc >/dev/null; then
    GCC_DIR=$(dirname "$(gcc -print-file-name=crtbegin.o)")
    LIBDIR=$SYSDIR/usr/lib/${HOST%%-*}-linux-gnu
    mkdir -p "$LIBDIR"
    for f in crtbegin.o crtbeginS.o crtbeginT.o crtend.o crtendS.o \
             libgcc.a libgcc_eh.a libgcc_s.so; do
        if [ -f "$GCC_DIR/$f" ]; then
            cp -f "$GCC_DIR/$f" "$LIBDIR/"
        fi
    done
    f=$(gcc -print-file-name=libgcc_s.so.1)
    case $f in
    /*)
        cp -f "$f" "$LIBDIR/"
        ;;
    esac
fi

echo "Installed the glibc $GLIBC_SYSROOT_VERSION sysroot for $HOST in $SYSDIR"
