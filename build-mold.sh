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

# Install the mold linker, from the build that matches the platform the
# toolchain is for, into the toolchain, so that it is usable without any
# packages of the host system.
#
# mold is one executable that picks its frontend from the name it is invoked
# as, and upstream's builds carry it under several names that are the same
# bytes, so exactly one of them is installed:
#
#   Linux:   ld.mold      (ELF, and PE/COFF for the MinGW targets)
#   macOS:   ld64.mold    (Mach-O, and ld.mold as a symlink to it for the
#                          PE/COFF of the MinGW targets: Mach-O is only
#                          linked by the Mach-O frontend, which ld.mold is not)
#   Windows: ld.mold.exe  (PE/COFF, the host and the MinGW targets, which
#                          dispatch on the -m that the driver passes)
#
# The Mach-O frontend of mold is beta as well, and it links Mach-O on every
# host, as does the COFF one; which frontend is used follows from the name,
# not from the platform mold was built for.
#
# The MinGW targets need the GNU style PE frontend, which 3.1.0 and older do
# not have (their Windows support is the MSVC style mold-link.exe and
# mold-lib.exe) and 3.2.0 does. It covers x86_64, i686 and aarch64, with
# nothing for armv7 (thumb2pe) or arm64ec:
#
#   https://github.com/rui314/mold/issues/1816
#   https://github.com/rui314/mold/pull/1815
#   https://github.com/rui314/mold/pull/1820
#
# So the source is upstream's CI build of main, the newest mold there is, read
# through nightly.link, which serves the artifacts of that build without a
# token; MOLD_SOURCE=release installs the release named by MOLD_VERSION
# instead. Which MinGW architectures the installed binary covers is recorded
# in bin/.mold-info, which mold-config.sh and build-llvm.sh read.
#
# What is installed runs where the toolchain runs: the build machine for a
# native build, the platform --host names for one built for another. Where
# there is no build of mold for it - an x86_64 macOS, a Windows arm64 host
# with a mold older than 3.2.0 - nothing is installed and every target keeps
# lld.
# Building mold itself is not done here.

set -e

. ./logging.sh

log_start "Build mold"

: ${MOLD_SOURCE:=ci}
: ${MOLD_VERSION:=3.2.0}
: ${MOLD_REPO:=rui314/mold}
: ${MOLD_BRANCH:=main}
: ${MOLD_WORKFLOW:=build-tarballs.yml}
: ${MOLD_MIRROR:=}

unset HOST

while [ $# -gt 0 ]; do
    case "$1" in
    --host=*)
        HOST="${1#*=}"
        ;;
    *)
        PREFIX="$1"
        ;;
    esac
    shift
done
if [ -z "$PREFIX" ]; then
    echo $0 '--host=<platform> dest'
    exit 1
fi

mkdir -p "$PREFIX"
PREFIX="$(cd "$PREFIX" && pwd)"

# A platform that mold has no build for is not an error: the toolchain simply
# does not ship mold, and the MinGW configurations that mold-config.sh would
# have pointed at it are left with the lld that they name themselves.
no_mold() {
    echo "$*" 1>&2
    echo "Not installing mold, the toolchain keeps linking with lld"
    exit 0
}

if [ -z "$HOST" ]; then
    case $(uname) in
    Darwin)
        HOST=macos
        ;;
    MINGW*|MSYS*|CYGWIN*)
        HOST=windows
        ;;
    *)
        HOST=linux
        ;;
    esac
fi

case $HOST in
windows|*-w64-mingw32)
    MOLD_PLATFORM=windows
    MOLD_EXT=.zip
    MOLD_NAMES="ld.mold.exe mold.exe mold-link.exe"
    MOLD_INSTALL=ld.mold.exe
    case ${HOST%%-w64-mingw32} in
    aarch64|arm64)
        MOLD_ARCH=arm64
        ;;
    *)
        MOLD_ARCH=x86_64
        ;;
    esac
    ;;
macos|darwin)
    MOLD_PLATFORM=macos
    MOLD_EXT=.tar.gz
    MOLD_NAMES="ld64.mold mold"
    MOLD_INSTALL=ld64.mold
    # The macOS builds of mold are arm64 only, so on an x86_64 macOS there is
    # nothing to install (ld64.mold would not run there either).
    MOLD_ARCH=arm64
    if [ "$(uname)" = "Darwin" ]; then
        case $(uname -m) in
        arm64|aarch64)
            ;;
        *)
            no_mold "mold is not built for $(uname -m) macOS"
            ;;
        esac
    fi
    ;;
linux|*-linux-gnu)
    MOLD_PLATFORM=linux
    MOLD_EXT=.tar.gz
    MOLD_NAMES="ld.mold"
    MOLD_INSTALL=ld.mold
    case ${HOST%%-linux-gnu} in
    linux)
        MOLD_MACHINE=$(uname -m)
        ;;
    *)
        MOLD_MACHINE=${HOST%%-linux-gnu}
        ;;
    esac
    case $MOLD_MACHINE in
    aarch64|arm64)
        MOLD_ARCH=aarch64
        ;;
    x86_64|amd64)
        MOLD_ARCH=x86_64
        ;;
    arm|armv7|armv7l|armv8l|armhf)
        MOLD_ARCH=arm
        ;;
    riscv64)
        MOLD_ARCH=riscv64
        ;;
    s390x)
        MOLD_ARCH=s390x
        ;;
    loongarch64)
        MOLD_ARCH=loongarch64
        ;;
    ppc64le|powerpc64le)
        MOLD_ARCH=ppc64le
        ;;
    *)
        no_mold "mold is not built for $HOST"
        ;;
    esac
    ;;
*)
    no_mold "Unrecognized host $HOST"
    ;;
esac

# The CI artifact of a platform is named after the platform, the release asset
# after the arch, and both carry the binary in an archive of their own: a
# tarball that unpacks into a directory named after it, or a zip of bin/ and
# share/ that unpacks where it is.
MOLD_ARTIFACT_NAME=$MOLD_PLATFORM-$MOLD_ARCH
MOLD_ASSET=mold-$MOLD_VERSION-$MOLD_ARCH-$MOLD_PLATFORM$MOLD_EXT

# Git for Windows has no unzip in its bash; bsdtar, which ships with Windows
# itself, unpacks zips just as well.
unpack_zip() { # <zip> <dir>
    if command -v unzip >/dev/null; then
        unzip -q -d "$2" "$1"
    elif [ -f "$SYSTEMROOT/System32/tar.exe" ]; then
        "$SYSTEMROOT/System32/tar.exe" xf "$1" -C "$2"
    elif command -v bsdtar >/dev/null; then
        bsdtar xf "$1" -C "$2"
    else
        echo "No unzip found for $1" 1>&2
        return 1
    fi
}

MOLD_ARCHIVE=
MOLD_FROM=
MOLD_FLAVOUR=
MOLD_UNPACK=mold-unpacked-$$
trap 'rm -rf "$MOLD_UNPACK"' EXIT
mkdir -p "$MOLD_UNPACK"

if [ "$MOLD_SOURCE" = ci ]; then
    # The artifact API of GitHub answers 403 to a request without a token, even
    # for a public repository, so the build is read through nightly.link, which
    # serves the artifact of the newest run of the workflow on the branch with
    # nothing to authenticate. It answers 404 while that run has no artifact
    # yet, and its first request for a large platform is slow while it fetches,
    # hence the tries, with the transfer resumed rather than restarted. GitHub
    # is slow to reach from some networks, so a mirror of it can be named, as
    # in `MOLD_MIRROR=https://gh-proxy.com/ ./build-mold.sh dest`.
    MOLD_PATH=$MOLD_REPO/workflows/$MOLD_WORKFLOW/$MOLD_BRANCH/$MOLD_ARTIFACT_NAME.zip
    MOLD_URLS=https://nightly.link/$MOLD_PATH
    [ -z "$MOLD_MIRROR" ] || MOLD_URLS="$MOLD_URLS ${MOLD_MIRROR}https://nightly.link/$MOLD_PATH"
    for MOLD_URL in $MOLD_URLS; do
        echo "Reading the mold $MOLD_BRANCH build of $MOLD_ARTIFACT_NAME from $MOLD_URL"
        for try in 1 2 3; do
            if curl -sSfL -C - --connect-timeout 30 -m 900 \
                    -o "$MOLD_UNPACK/artifact.zip" "$MOLD_URL"; then
                if unpack_zip "$MOLD_UNPACK/artifact.zip" "$MOLD_UNPACK"; then
                    MOLD_ARCHIVE=$(find "$MOLD_UNPACK" -maxdepth 1 -type f -name 'mold-*' | head -1)
                    if [ -n "$MOLD_ARCHIVE" ]; then
                        MOLD_FROM="the mold $MOLD_BRANCH build, artifact $MOLD_ARTIFACT_NAME"
                        MOLD_FLAVOUR=ci
                        break
                    fi
                fi
                # The archive of another run than the one it started from, or
                # one that does not unpack: start over instead of resuming it.
                rm -f "$MOLD_UNPACK/artifact.zip"
            fi
            echo "Could not read $MOLD_URL (try $try of 3)" 1>&2
            [ "$try" = 3 ] || sleep 5
        done
        if [ -n "$MOLD_ARCHIVE" ]; then
            break
        fi
    done
    if [ -z "$MOLD_ARCHIVE" ]; then
        no_mold "Could not read the mold build of $MOLD_ARTIFACT_NAME"
    fi
elif [ "$MOLD_SOURCE" = release ]; then
    MOLD_URL=https://github.com/$MOLD_REPO/releases/download/v$MOLD_VERSION/$MOLD_ASSET
    if [ ! -f "$MOLD_ASSET" ]; then
        if ! curl -sSfIL -o /dev/null "$MOLD_URL"; then
            no_mold "No mold $MOLD_VERSION release for $MOLD_ARTIFACT_NAME ($MOLD_URL)"
        fi
        echo "Downloading $MOLD_URL"
        curl -sSLO "$MOLD_URL"
    fi
    MOLD_ARCHIVE=$MOLD_ASSET
    MOLD_FROM="mold $MOLD_VERSION"
    MOLD_FLAVOUR=release
else
    no_mold "Unrecognized MOLD_SOURCE $MOLD_SOURCE"
fi

mkdir -p "$MOLD_UNPACK/mold"
case $MOLD_ARCHIVE in
*.zip)
    unpack_zip "$MOLD_ARCHIVE" "$MOLD_UNPACK/mold"
    ;;
*)
    tar xzf "$MOLD_ARCHIVE" -C "$MOLD_UNPACK/mold"
    ;;
esac
MOLD_DIR=$(find "$MOLD_UNPACK/mold" -maxdepth 2 -type d -name bin | head -1)
if [ -z "$MOLD_DIR" ]; then
    echo "No binaries found in $MOLD_ARCHIVE" 1>&2
    exit 1
fi
MOLD_DIR=$(dirname "$MOLD_DIR")

MOLD_BIN=
for name in $MOLD_NAMES; do
    if [ -f "$MOLD_DIR/bin/$name" ]; then
        MOLD_BIN=$MOLD_DIR/bin/$name
        break
    fi
done
if [ -z "$MOLD_BIN" ]; then
    echo "No $MOLD_INSTALL in $MOLD_ARCHIVE" 1>&2
    exit 1
fi
mkdir -p "$PREFIX/bin"
if [ "$MOLD_PLATFORM" = windows ]; then
    # The Windows archive holds four names of one mold, which dispatches on
    # the name it was started as: mold-link.exe for a MSVC style link and
    # mold-lib.exe for a library, neither of which a MinGW link uses, and
    # ld.mold.exe for a GNU style link, which is mold's default mode anyway.
    # So only the mold itself is installed, under the one name the driver
    # passes; the build of main also ships a small ld.mold.exe that merely
    # starts mold-link.exe, which is skipped by taking the largest file.
    MOLD_COPY=$MOLD_BIN
    MOLD_SIZE=$(wc -c < "$MOLD_COPY")
    for name in mold.exe ld.mold.exe mold-link.exe mold-lib.exe; do
        if [ -f "$MOLD_DIR/bin/$name" ]; then
            size=$(wc -c < "$MOLD_DIR/bin/$name")
            if [ "$size" -gt "$MOLD_SIZE" ]; then
                MOLD_COPY=$MOLD_DIR/bin/$name
                MOLD_SIZE=$size
            fi
        fi
    done
    cp "$MOLD_COPY" "$PREFIX/bin/$MOLD_INSTALL"
    chmod +x "$PREFIX/bin/$MOLD_INSTALL"
else
    cp "$MOLD_BIN" "$PREFIX/bin/$MOLD_INSTALL"
    chmod +x "$PREFIX/bin/$MOLD_INSTALL"
    if [ "$MOLD_PLATFORM" = macos ]; then
        # The MinGW targets need the ELF and COFF frontend of the same mold,
        # which it selects by the name it runs as; a symlink adds that name
        # rather than a second copy of the executable.
        ln -sf "$MOLD_INSTALL" "$PREFIX/bin/ld.mold"
    fi
fi
if [ -d "$MOLD_DIR/share/man" ]; then
    mkdir -p "$PREFIX/share"
    cp -a "$MOLD_DIR/share/man" "$PREFIX/share/"
fi
if [ -d "$MOLD_DIR/share/doc" ]; then
    mkdir -p "$PREFIX/share"
    cp -a "$MOLD_DIR/share/doc" "$PREFIX/share/"
fi

# See the note at the top: 3.2.0 and the builds of main have the GNU style PE
# frontend for these three machines, the older releases don't.
MOLD_PE=
MOLD_VERSION_KNOWN=$MOLD_VERSION
if [ "$MOLD_FLAVOUR" = ci ]; then
    MOLD_PE="i686 x86_64 aarch64"
    MOLD_VERSION_KNOWN=main
else
    case $MOLD_VERSION in
    2.*|3.0*|3.1*)
        ;;
    *)
        MOLD_PE="i686 x86_64 aarch64"
        ;;
    esac
fi
cat > "$PREFIX/bin/.mold-info" <<EOF
# Written by build-mold.sh: what this mold is, and the MinGW architectures its
# GNU style PE frontend covers. Empty where it has none: a release older than
# 3.2.0 only has the MSVC style mold-link.exe and mold-lib.exe.
MOLD_FLAVOUR=$MOLD_FLAVOUR
MOLD_VERSION=$MOLD_VERSION_KNOWN
MOLD_PE="$MOLD_PE"
EOF
if [ -n "$MOLD_PE" ]; then
    echo "This mold has the GNU style PE frontend for $MOLD_PE"
else
    echo "The mold $MOLD_VERSION release has no GNU style PE frontend, the MinGW targets keep lld"
fi

echo "Installed $MOLD_INSTALL of $MOLD_FROM in $PREFIX/bin"
