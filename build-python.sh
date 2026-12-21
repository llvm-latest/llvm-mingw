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

: ${LIBFFI_VERSION:=master}
: ${PYTHON_VERSION:=v3.14.11}
# The fork's mingw-v3.14.5 branch is behind this commit, which brings support
# for OpenSSL 4.0 (Modules/_ssl_data_40.h); pin it rather than a branch, so
# that all builds agree on the version and actually get that support.
: ${PYTHON_VERSION_MINGW:=fbce73072c3bc1f4a60539b675c9cbed69b0ce40}

unset HOST

BUILDDIR=build

while [ $# -gt 0 ]; do
    case "$1" in
    --host=*)
        HOST="${1#*=}"
        BUILDDIR=$BUILDDIR-$HOST
        ;;
    *)
        PREFIX="$1"
        ;;
    esac
    shift
done

if [ -z "$CHECKOUT_ONLY" ]; then
    if [ -z "$PREFIX" ]; then
        echo $0 --host=triple dest
        exit 1
    fi

    mkdir -p "$PREFIX"
    PREFIX="$(cd "$PREFIX" && pwd)"
fi

MAKE=make
if command -v gmake >/dev/null; then
    MAKE=gmake
fi

: ${CORES:=$(nproc 2>/dev/null)}
: ${CORES:=$(sysctl -n hw.ncpu 2>/dev/null)}
: ${CORES:=4}

LDFLAGS="-ffunction-sections -fdata-sections -fno-unwind-tables"
if [ "$(uname)" = "Darwin" ]; then
    LDFLAGS="$LDFLAGS -Wl,-dead_strip -Wl,-dead_strip_dylibs"
else
    LDFLAGS="$LDFLAGS -Wl,-s -Wl,--gc-sections"
fi

if [ ! -d libffi ]; then
    git clone https://github.com/libffi/libffi.git
    CHECKOUT_LIBFFI=1
fi

if [ -n "$SYNC" ] || [ -n "$CHECKOUT_LIBFFI" ]; then
    cd libffi
    [ -z "$SYNC" ] || git fetch
    git reset --hard
    git checkout $LIBFFI_VERSION
    autoreconf -vfi
    cd ..
fi

if [ -z "$HOST" ]; then
    if [ -z "$COMPILER_LAUNCHER" ]; then
        export CC=gcc
        export CXX=g++
    else
        export CC="$COMPILER_LAUNCHER gcc"
        export CXX="$COMPILER_LAUNCHER g++"
    fi
    # With native GCC (`--with-lto` will add the following flags)
    # LDFLAGS="$LDFLAGS -flto -ffat-lto-objects -flto-partition=none"

    # Use a separate checkout for python for the native build;
    # mingw builds use a separate fork, maintained by msys2
    # which doesn't build on regular Unix
    if [ ! -d cpython-native ]; then
        git clone https://github.com/python/cpython.git cpython-native
        CHECKOUT_PYTHON_NATIVE=1
    fi

    if [ -n "$SYNC" ] || [ -n "$CHECKOUT_PYTHON_NATIVE" ]; then
        cd cpython-native
        [ -z "$SYNC" ] || git fetch
        git checkout $PYTHON_VERSION
        cd ..
    fi

    [ -z "$CHECKOUT_ONLY" ] || exit 0

    cd libffi
    [ -z "$CLEAN" ] || rm -rf $BUILDDIR
    mkdir -p $BUILDDIR
    cd $BUILDDIR
    ../configure --prefix="$PREFIX" \
        LDFLAGS="$LDFLAGS" \
        --disable-symvers  \
        --disable-docs     \
        --disable-shared   \
        --with-pic
    $MAKE -j$CORES
    $MAKE install
    cd ../..

    cd cpython-native
    [ -z "$CLEAN" ] || rm -rf $BUILDDIR
    mkdir -p $BUILDDIR
    cd $BUILDDIR
    ../configure --prefix="$PREFIX" \
        CFLAGS="-I$PREFIX/include" CXXFLAGS="-I$PREFIX/include" LDFLAGS="-L$PREFIX/lib $LDFLAGS" \
        --with-lto          \
        --without-ensurepip \
        --disable-test-modules
    $MAKE -j$CORES
    $MAKE install
    exit 0
fi

# Fetching
if [ ! -d cpython-mingw ]; then
    git clone https://github.com/msys2-contrib/cpython-mingw.git
    CHECKOUT_PYTHON=1
fi

if [ -n "$SYNC" ] || [ -n "$CHECKOUT_PYTHON" ]; then
    cd cpython-mingw
    [ -z "$SYNC" ] || git fetch
    git reset --hard
    git checkout $PYTHON_VERSION_MINGW
    autoreconf -vfi
    cd ..
fi

[ -z "$CHECKOUT_ONLY" ] || exit 0

if [ -z "$COMPILER_LAUNCHER" ]; then
    export CC=$HOST-gcc
    export CXX=$HOST-g++
else
    export CC="$COMPILER_LAUNCHER $HOST-gcc"
    export CXX="$COMPILER_LAUNCHER $HOST-g++"
fi
# Use Clang-specific LTO flags with LLVM-MinGW
LDFLAGS="$LDFLAGS -flto=full -ffat-lto-objects"

cd libffi
[ -z "$CLEAN" ] || rm -rf $BUILDDIR
mkdir -p $BUILDDIR
cd $BUILDDIR
../configure --prefix="$PREFIX" --host=$HOST \
    LDFLAGS="$LDFLAGS" \
    --disable-symvers \
    --disable-docs
$MAKE -j$CORES
$MAKE install
mkdir -p "$PREFIX/share/libffi"
install -m644 ../LICENSE "$PREFIX/share/libffi/LICENSE.txt"
cd ../..

cd cpython-mingw
[ -z "$CLEAN" ] || rm -rf $BUILDDIR
mkdir -p $BUILDDIR
cd $BUILDDIR
BUILD=$(../config.guess) # Python configure requires build triplet for cross compilation
# Locate the native python3 that we've built before, from the path
NATIVE_PYTHON="$(command -v python3)"

../configure --prefix="$PREFIX" --build=$BUILD --host=$HOST \
    CFLAGS="-I$PREFIX/include" CXXFLAGS="-I$PREFIX/include" LDFLAGS="-L$PREFIX/lib $LDFLAGS" \
    PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" \
    --with-build-python="$NATIVE_PYTHON" \
    --enable-shared             \
    --without-ensurepip         \
    --without-c-locale-coercion \
    --disable-test-modules
    # --enable-optimizations      \

$MAKE -j$CORES
$MAKE install
find $PREFIX/lib/python* -name __pycache__ | xargs rm -rf

# Provide a versionless executable as well; msys2 does something similar
# (for python3, python3w, python3-config, idle3 and pydoc3) after installing
# a Python version that is supposed to be the primary Python.
cp -a $PREFIX/bin/python3.exe $PREFIX/bin/python.exe

install -m644 ../LICENSE "$PREFIX/LICENSE.txt"

cd ../..
