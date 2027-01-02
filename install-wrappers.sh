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

unset HOST
unset HOST_CLANG
unset NATIVE

while [ $# -gt 0 ]; do
    case "$1" in
    --host-clang|--host-clang=*)
        HOST_CLANG=${1#--host-clang}
        HOST_CLANG=${HOST_CLANG#=}
        HOST_CLANG=${HOST_CLANG:-clang}
        ;;
    --host=*)
        HOST="${1#*=}"
        ;;
    --native)
        NATIVE=1
        ;;
    --native-sysroot=*)
        NATIVE_SYSROOT=${1#*=}
        ;;
    *)
        PREFIX="$1"
        ;;
    esac
    shift
done
if [ -z "$PREFIX" ]; then
    echo $0 [--host=triple] [--host-clang[=clang]] [--native [--native-sysroot=dir]] dest
    exit 1
fi
mkdir -p "$PREFIX"
PREFIX="$(cd "$PREFIX" && pwd)"

if [ -n "$NATIVE" ]; then
    # The toolchain itself builds for the host as well, once the runtimes and
    # the libc++ for the host are installed (build-compiler-rt.sh --native and
    # build-libcxx.sh --native). Point clang at them in a config file for the
    # host triple; a config file for a triple is only read when building for
    # that triple, so the builds for the other targets are left alone.
    if [ ! -x "$PREFIX/bin/clang" ]; then
        echo "error: $PREFIX doesn't look like an installed toolchain" 1>&2
        exit 1
    fi
    NATIVE_TRIPLE=$("$PREFIX/bin/clang" -print-target-triple)

    # The libc++ and libunwind are installed in $PREFIX/lib, aside from the
    # host; use DT_RPATH rather than the DT_RUNPATH default on ELF, so that the
    # directories are searched for the dependencies of the libraries found
    # there as well - the bundled libc++ needs the libunwind next to it.
    case $(uname) in
    Darwin)
        NATIVE_RESLIB=darwin
        # What the loader puts in place of the directory of the toolchain; a
        # program linked with it finds the libraries next to itself this way,
        # wherever the toolchain ends up (see wrappers/native-wrapper.sh).
        NATIVE_ORIGIN=@loader_path
        NATIVE_DTAGS=
        # The minimum OS version that the binaries are built for; the SDK's
        # default is the version of the running system, which makes binaries
        # that only run there. Use the same version that the bundled libc++
        # was built for (build-libcxx.sh --native), as the objects of it end
        # up in the programs, and libc++ requires macOS 11 or newer.
        : ${MACOS_REDIST_VERSION:=11.0}
        NATIVE_DEPLOYMENT=-mmacosx-version-min=$MACOS_REDIST_VERSION
        ;;
    *)
        NATIVE_RESLIB=linux
        NATIVE_ORIGIN='$ORIGIN'
        NATIVE_DTAGS=-Wl,--disable-new-dtags
        NATIVE_DEPLOYMENT=
        ;;
    esac

    # The flags that don't name a path go in the config file; the paths can't,
    # as clang reads the paths of a config file as they were when the toolchain
    # was built, so a toolchain that is moved or unpacked from an archive
    # elsewhere would look in the directory it was built in. The wrapper
    # program (wrappers/native-wrapper.sh) names them instead, made relative to
    # where it runs from.
    native_cfg() {
        if [ -n "$NATIVE_DTAGS" ]; then
            # Use the bundled runtimes, also the low level bits, rather than
            # the ones belonging to the host's gcc. The unwinder is part of
            # them too; the sanitizer runtimes do use it, also for plain C.
            echo "-rtlib=compiler-rt"
            echo "--unwindlib=libunwind"
            echo "$NATIVE_DTAGS"
        fi
        # Link for the host with the bundled mold, or with the bundled lld
        # where mold is not installed (the macOS builds of mold are arm64
        # only), so that neither gcc nor binutils are needed. On Darwin this
        # replaces the system linker, which was used here before.
        #
        # -fuse-ld= is what clang turns into the name of the linker, ld.mold
        # or, for Mach-O, ld64.mold, and then looks for next to itself before
        # PATH, so the configuration keeps working when the toolchain is
        # moved. Mach-O is linked by the Mach-O frontend of mold, ld64.mold;
        # ld.mold is the ELF and COFF one of the same binary, which cannot
        # link Mach-O, so it isn't a candidate there.
        case $NATIVE_RESLIB in
        darwin)
            NATIVE_LDS="ld64.mold ld64.lld"
            ;;
        *)
            NATIVE_LDS="ld.mold ld.lld"
            ;;
        esac
        for ld in $NATIVE_LDS; do
            if [ -x "$PREFIX/bin/$ld" ]; then
                case $ld in
                *mold)
                    echo "-fuse-ld=mold"
                    ;;
                *)
                    echo "-fuse-ld=lld"
                    ;;
                esac
                break
            fi
        done
        if [ "$NATIVE_RESLIB" != darwin ]; then
            # On ELF, the bundled libc++ is the one to link against, instead of
            # the libstdc++ of the host. On macOS -stdlib only selects the
            # flavour, while the headers come from the SDK, i.e. the headers of
            # the OS' own libc++; mixing those with the bundled library
            # produces binaries that break (e.g. with an uncaught
            # std::length_error), so there the wrapper spells out both.
            echo "-stdlib=libc++"
        fi
        if [ -n "$NATIVE_DEPLOYMENT" ]; then
            echo "$NATIVE_DEPLOYMENT"
        fi
    }
    native_cfg > "$PREFIX/bin/$NATIVE_TRIPLE-clang.cfg"
    native_cfg > "$PREFIX/bin/$NATIVE_TRIPLE-clang++.cfg"

    # Install the wrapper as clang, with the names that select the C++ driver
    # mode and the language standards pointing at it, and keep the driver it
    # runs under the versioned name that the rest of the toolchain uses.
    CLANG_MAJOR=$(basename $(echo $PREFIX/lib/clang/* | awk '{print $NF}') | cut -f 1 -d .)
    # The driver is bin/clang, or a release has bin/clang as a symlink to the
    # versioned binary in bin/clang-<major>; either way the binary stays under
    # the versioned name, and what is written below replaces clang itself, so
    # the symlink has to be removed first (writing through it would put the
    # wrapper over the binary, which then runs itself).
    if [ ! -e "$PREFIX/bin/clang-$CLANG_MAJOR" ]; then
        mv "$PREFIX/bin/clang" "$PREFIX/bin/clang-$CLANG_MAJOR"
    fi
    rm -f "$PREFIX/bin/clang"
    rm -f "$PREFIX/bin/clang++" "$PREFIX/bin/cc" "$PREFIX/bin/c99" "$PREFIX/bin/c11"
    sed -e "s|^CLANG=.*|CLANG=clang-$CLANG_MAJOR|" \
        -e "s|^TRIPLE=.*|TRIPLE=$NATIVE_TRIPLE|" \
        -e "s|^ORIGIN=.*|ORIGIN='$NATIVE_ORIGIN'|" \
        -e "s|^RESLIB=.*|RESLIB=$NATIVE_RESLIB|" \
        -e "s|^SYSROOT=.*|SYSROOT=$NATIVE_SYSROOT|" \
        wrappers/native-wrapper.sh > "$PREFIX/bin/clang"
    chmod +x "$PREFIX/bin/clang"
    for name in clang++ cc c99 c11; do
        ln -sf clang "$PREFIX/bin/$name"
    done

    echo "Installed the native build config and the wrapper in $PREFIX/bin"
    exit 0
fi

: ${ARCHS:=${TOOLCHAIN_ARCHS-i686 x86_64 armv7 aarch64 arm64ec}}
: ${TARGET_OSES:=${TOOLCHAIN_TARGET_OSES-mingw32 mingw32uwp}}

if [ -n "$HOST" ] && [ -z "$CC" ]; then
    CC=$HOST-gcc
fi
: ${CC:=cc}

if [ -n "$HOST" ]; then
    case $HOST in
    *-mingw32)
        EXEEXT=.exe
        TARGET_WINDOWS=1
        ;;
    esac
else
    case $(uname) in
    MINGW*)
        EXEEXT=.exe
        TARGET_WINDOWS=1
        ;;
    esac
fi

if [ -n "${HOST_CLANG}" ]; then
    HOST_CLANG_EXE=$(command -v $HOST_CLANG)
    HOST_CLANG_VER=$(echo "__clang_major__ __clang_minor__ __clang_patchlevel__" | $HOST_CLANG_EXE -E -P -x c - | xargs printf '%d.%d.%d')

    mkdir -p $PREFIX/bin

    # ex. /usr/lib/llvm-17/lib/clang/17
    resdir=$($HOST_CLANG -print-resource-dir)
    # ex. /usr/lib/llvm-17
    llvmdir=${resdir%/lib/clang/*}
    # ex /lib/clang/17
    clangres=${resdir#$llvmdir}

    mkdir -p $PREFIX$clangres

    # link the header directory, prevent modification
    ln -snf $resdir/include $PREFIX$clangres/include

    # Note: clang will detect the "InstalledDir" based on the path that was used to invoke the tools
    # This might still have some hidden effects
    printf '#!/bin/sh\nsr=$(dirname "$(dirname "$(readlink -f "$0")")")\nexec %s -resource-dir="$sr"%s --sysroot="$sr" --config-system-dir="$sr"/bin "$@"\n' "$HOST_CLANG_EXE" "$clangres" > $PREFIX/bin/clang
    # printf '#!/bin/sh\nsr=$(dirname "$(dirname "$(readlink -f "$0")")")\nexec %s -resource-dir="$sr"%s --sysroot="$sr" "$@"\n' "$(readlink -f "$HOST_CLANG_EXE")" "$clangres" > $PREFIX/bin/clang
    chmod 755 $PREFIX/bin/clang
    ln -sf clang $PREFIX/bin/clang++
    ln -sf clang $PREFIX/bin/clang-cpp

    echo "Using existing clang $HOST_CLANG_EXE ($HOST_CLANG_VER)"
    $PREFIX/bin/clang -v

    # prefer system llvm installation, but search in llvm private paths (eg. debian does not symlink all tools into /usr/bin)
    llvmexec="$PATH:$llvmdir/bin"

    for exec in ld.lld llvm-ar llvm-ranlib llvm-nm llvm-objcopy llvm-strip llvm-rc llvm-cvtres \
                llvm-addr2line llvm-dlltool llvm-readelf llvm-size llvm-strings llvm-addr2line llvm-windres llvm-ml llvm-lib; do
        execpath=$(PATH=$llvmexec command -v $exec) && ln -sf $execpath $PREFIX/bin/$exec
    done
fi

WRAPPER_FLAGS="-flto -ffunction-sections -fdata-sections -fno-unwind-tables"
if [ "$(uname)" = "Darwin" ]; then
    WRAPPER_FLAGS="$WRAPPER_FLAGS -Wl,-dead_strip -Wl,-dead_strip_dylibs"
else
    WRAPPER_FLAGS="$WRAPPER_FLAGS -Wl,-s -Wl,--gc-sections"
fi

# Link the wrappers with mold on Linux, like the rest of the build. They are
# built with -flto, which the ELF frontend of mold links through the plugin
# interface; a Windows host and the Windows targets keep their own linker, as
# the driver allows bitcode only to lld for them.
if [ "$(uname)" = "Linux" ] && [ -z "$TARGET_WINDOWS" ]; then
    if [ -x "$PREFIX/bin/ld.mold" ] || command -v ld.mold >/dev/null; then
        WRAPPER_FLAGS="$WRAPPER_FLAGS -fuse-ld=mold -B$PREFIX/bin"
    fi
fi

if [ "$(uname)" = "Darwin" ]; then
    if [ -n "$MACOS_REDIST" ]; then
        : ${MACOS_REDIST_ARCHS:=arm64 x86_64}
        for arch in $MACOS_REDIST_ARCHS; do
            WRAPPER_FLAGS="$WRAPPER_FLAGS -arch $arch"
        done
    else # single architecture
        WRAPPER_FLAGS="$WRAPPER_FLAGS -arch $ARCH"
    fi

    : ${MACOS_REDIST_VERSION:=10.13}
    WRAPPER_FLAGS="$WRAPPER_FLAGS -mmacosx-version-min=$MACOS_REDIST_VERSION"
fi

if [ -n "$EXEEXT" ]; then
    CLANG_MAJOR=$(basename $(echo $PREFIX/lib/clang/* | awk '{print $NF}') | cut -f 1 -d .)
    WRAPPER_FLAGS="$WRAPPER_FLAGS -municode -DCLANG=\"clang-$CLANG_MAJOR\""
    WRAPPER_FLAGS="$WRAPPER_FLAGS -DCLANG_SCAN_DEPS=\"clang-scan-deps-real\""
    # The wrappers may use printf, but doesn't use anything that specifically
    # needs full ansi compliance - prefer leaner binaries by using the CRT
    # implementations.
    WRAPPER_FLAGS="$WRAPPER_FLAGS -D__USE_MINGW_ANSI_STDIO=0"
fi

mkdir -p "$PREFIX/bin"
cp wrappers/*-wrapper.sh "$PREFIX/bin"
cp wrappers/mingw32-common.cfg $PREFIX/bin
for arch in $ARCHS; do
    cp wrappers/$arch-w64-windows-gnu.cfg $PREFIX/bin
    # Also accept `--target=$arch-pc-windows-gnu` style arg
    ln -sf $arch-w64-windows-gnu.cfg $PREFIX/bin/$arch-pc-windows-gnu.cfg
done
# Use the bundled mold for linking, where build-mold.sh installed it for the
# architecture; it takes precedence over the -fuse-ld=lld in the common
# config, and is left out where the release has no GNU style PE frontend.
./mold-config.sh --archs="$ARCHS" "$PREFIX"
# The wrappers are built with -flto, and the driver passes bitcode only to a
# linker it has been told about by -fuse-ld=: --ld-path names the right binary
# but leaves the bitcode refused, so a Windows host links them with the bundled
# lld by name. The same holds for the -flto links of the Windows targets, which
# the wrappers of the toolchain keep on lld.
if [ -n "$EXEEXT" ] && [ -f "$PREFIX/bin/ld.lld$EXEEXT" ]; then
    WRAPPER_FLAGS="$WRAPPER_FLAGS -fuse-ld=lld"
fi
if [ -n "$HOST" ] && [ -n "$EXEEXT" ]; then
    # TODO: If building natively on msys, pick up the default HOST value from there.
    WRAPPER_FLAGS="$WRAPPER_FLAGS -DDEFAULT_TARGET=\"$HOST\""
    for i in wrappers/*-wrapper.sh; do
        cat $i | sed 's/^DEFAULT_TARGET=.*/DEFAULT_TARGET='$HOST/ > "$PREFIX/bin/$(basename $i)"
    done
fi
$CC wrappers/clang-target-wrapper.c -o "$PREFIX/bin/clang-target-wrapper$EXEEXT" -O2 $WRAPPER_FLAGS
$CC wrappers/clang-scan-deps-wrapper.c -o "$PREFIX/bin/clang-scan-deps-wrapper$EXEEXT" -O2 $WRAPPER_FLAGS
$CC wrappers/llvm-wrapper.c -o "$PREFIX/bin/llvm-wrapper$EXEEXT" -O2 $WRAPPER_FLAGS
if [ -n "$EXEEXT" ]; then
    # For Windows, we should prefer the executable wrapper, which also works
    # when invoked from outside of MSYS.
    CTW_SUFFIX=$EXEEXT
    CTW_LINK_SUFFIX=$EXEEXT
    CSDW=clang-scan-deps-wrapper$EXEEXT
else
    CTW_SUFFIX=.sh
    CSDW=clang-scan-deps
fi
cd "$PREFIX/bin"
for arch in $ARCHS; do
    for target_os in $TARGET_OSES; do
        for exec in clang clang++ gcc g++ c++ as; do
            ln -sf clang-target-wrapper$CTW_SUFFIX $arch-w64-$target_os-$exec$CTW_LINK_SUFFIX
        done
        ln -sf $CSDW $arch-w64-$target_os-clang-scan-deps$CTW_LINK_SUFFIX
        for exec in addr2line ar ranlib nm objcopy readelf size strings strip llvm-ar llvm-ranlib; do
            if [ -n "$EXEEXT" ]; then
                link_target=llvm-wrapper
            else
                case $exec in
                llvm-*)
                    link_target=$exec
                    ;;
                *)
                    link_target=llvm-$exec
                    ;;
                esac
            fi
            ln -sf $link_target$EXEEXT $arch-w64-$target_os-$exec$EXEEXT || true
        done
        # windres and dlltool can't use llvm-wrapper, as that loses the original
        # target arch prefix.
        ln -sf llvm-windres$EXEEXT $arch-w64-$target_os-windres$EXEEXT
        ln -sf llvm-dlltool$EXEEXT $arch-w64-$target_os-dlltool$EXEEXT
        for exec in ld objdump; do
            ln -sf $exec-wrapper.sh $arch-w64-$target_os-$exec
        done
    done
done
if [ -n "$EXEEXT" ]; then
    if [ ! -L clang$EXEEXT ] && [ -f clang$EXEEXT ] && [ ! -f clang-$CLANG_MAJOR$EXEEXT ]; then
        mv clang$EXEEXT clang-$CLANG_MAJOR$EXEEXT
    fi
    if [ ! -L clang-scan-deps$EXEEXT ] && [ -f clang-scan-deps$EXEEXT ] && [ ! -f clang-scan-deps-real$EXEEXT ]; then
        mv clang-scan-deps$EXEEXT clang-scan-deps-real$EXEEXT
    fi
    if [ -z "$HOST" ]; then
        HOST=$(./clang-$CLANG_MAJOR -dumpmachine | sed 's/-.*//')-w64-mingw32
    fi
    HOST_ARCH="${HOST%%-*}"
    # Install unprefixed wrappers if $HOST is one of the architectures
    # we are installing wrappers for.
    case $ARCHS in
    *$HOST_ARCH*)
        for exec in clang clang++ gcc g++ c++ addr2line ar dlltool ranlib nm objcopy readelf size strings strip windres clang-scan-deps; do
            ln -sf $HOST-$exec$EXEEXT $exec$EXEEXT
        done
        for exec in cc c99 c11; do
            ln -sf clang$EXEEXT $exec$EXEEXT
        done
        for exec in ld objdump; do
            ln -sf $HOST-$exec $exec
        done
        ;;
    esac
fi
