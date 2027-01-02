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

# The clang of the toolchain when building for the host.
#
# Flags that name where the toolchain's own headers and libraries are can't go
# in the config file for the host triple: clang reads the paths in a config
# file as they were when the toolchain was built, so a toolchain that is moved,
# or unpacked from an archive somewhere else, would look in the directory it
# was built in. They are made relative to this program instead, which knows
# where it is at run time. The config file keeps what doesn't name a path
# (which runtimes to use, the linker, the deployment target).

CLANG=clang
TRIPLE=
ORIGIN=
RESLIB=linux
SYSROOT=

DIR=$(cd "$(dirname "$0")" && pwd)

case $(basename "$0") in
*++*)
    set -- --driver-mode=g++ "$@"
    ;;
c99)
    set -- -std=c99 "$@"
    ;;
c11)
    set -- -std=c11 "$@"
    ;;
esac

# The flags below point at what is installed for the host: its headers and
# libraries, and the rpath of the directories they end up in. A compile for
# another target - bin/clang --target=x86_64-w64-mingw32, say, which is how the
# configuration of that target gets selected - must not get any of them.
NATIVE=1
prev=
for arg in "$@"; do
    case $arg in
    --target=*)
        [ "${arg#--target=}" = "$TRIPLE" ] || NATIVE=
        ;;
    esac
    case $prev in
    -target|--target)
        [ "$arg" = "$TRIPLE" ] || NATIVE=
        ;;
    esac
    prev=$arg
done

if [ -n "$NATIVE" ] && [ -d "$DIR/../include" ]; then
    set -- -I"$DIR/../include" "$@"
fi
if [ -n "$NATIVE" ] && [ -d "$DIR/../lib" ]; then
    set -- -L"$DIR/../lib" -Wl,-rpath,"$ORIGIN/../lib" "$@"
fi

# The compiler-rt runtimes are in the resource directory, e.g. the shared ASan
# runtime, which needs to be found at run time. On Darwin the driver adds the
# rpath for them itself, and adding it again only gives a warning.
if [ -n "$NATIVE" ] && [ "$RESLIB" != darwin ]; then
    for dir in "$DIR"/../lib/clang/*/lib/"$RESLIB"; do
        if [ -d "$dir" ]; then
            set -- -Wl,-rpath,"$dir" "$@"
        fi
    done
fi

# Use the bundled libc++, both the library and its headers, the way the config
# file did before: on macOS -stdlib only selects the flavour while the headers
# come from the SDK, i.e. the headers of the OS' own libc++, and mixing those
# with the bundled library produces binaries that break (e.g. with an uncaught
# std::length_error); -nostdinc++ drops the C++ headers the driver would add
# and -isystem puts the bundled ones in their place. Both are harmless for a
# compile of C sources, which is why they aren't tied to the driver mode.
if [ -n "$NATIVE" ] && [ -d "$DIR/../include/c++/v1" ]; then
    set -- -nostdinc++ -isystem"$DIR/../include/c++/v1" "$@"
fi
if [ -n "$NATIVE" ] && [ "$RESLIB" = darwin ] && [ -f "$DIR/../lib/libc++.a" ]; then
    # The platform's libc++ is part of the OS and everything else on it uses
    # it (the frameworks, libSystem); link the bundled one statically instead
    # of installing a second libc++.dylib that would be loaded alongside it.
    set -- -nostdlib++ "$DIR/../lib/libc++.a" "$@"
fi

# The sysroot named when the wrapper was installed (the SDK of the Xcode
# installation on macOS), or else the one the toolchain was built with: the
# directory two levels up, named after the triple, marked with the version of
# the glibc it holds (build-all.sh --glibc-sysroot).
if [ -n "$NATIVE" ] && [ -z "$SYSROOT" ] && [ -n "$TRIPLE" ] && \
        [ -f "$DIR/../$TRIPLE/.glibc-version" ]; then
    SYSROOT=$DIR/../$TRIPLE
fi
if [ -n "$NATIVE" ] && [ -n "$SYSROOT" ]; then
    set -- --sysroot="$SYSROOT" "$@"
    if [ "$RESLIB" != darwin ] && [ -f "$SYSROOT/.glibc-version" ]; then
        # An old glibc keeps the math, realtime, thread and dlopen calls in
        # libraries of their own; a macOS SDK has none of them, and it has no
        # .glibc-version either, so only the glibc sysroot gets them named.
        set -- -lm -lrt -lpthread -ldl "$@"
    fi
fi

# A -flto link compiles the bitcode in the linker. mold does so itself, with the
# LTO library of the toolchain, which it loads at run time and which it does not
# search lib for, so name it here; a toolchain that has no such library keeps
# those links on the bundled lld, which compiles bitcode itself, rather than
# failing them.
if [ -n "$NATIVE" ]; then
    case " $* " in
    *-flto*)
        lto_library=$DIR/../lib/libLTO.so
        if [ "$RESLIB" = darwin ]; then
            lto_library=$DIR/../lib/libLTO.dylib
        fi
        if [ -f "$lto_library" ]; then
            MOLD_LTO_LIBRARY=$lto_library
            export MOLD_LTO_LIBRARY
        elif [ -x "$DIR/ld.lld" ]; then
            set -- --ld-path="$DIR/ld.lld" "$@"
        fi
        ;;
    esac
fi

exec "$DIR/$CLANG" "$@"