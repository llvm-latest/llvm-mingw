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

echo ==============================
echo Running LLVM-MinGW tests
echo ==============================

set -ex

while [ $# -gt 0 ]; do
    case "$1" in
    --native)
        NATIVE_ONLY=1
        ;;
    *)
        PREFIX="$1"
        ;;
    esac
    shift
done
if [ -z "$PREFIX" ]; then
    echo $0 [--native] dest
    exit 1
fi
PREFIX="$(cd "$PREFIX" && pwd)"
export PATH=$PREFIX/bin:$PATH

if [ -n "$NATIVE_ONLY" ]; then
    # Test the native (host) target only: build and run a handful of the tests
    # below with the native-* drivers, i.e. for the machine we're running on.
    if [ ! -x "$PREFIX/bin/clang" ]; then
        echo "error: $PREFIX doesn't look like an installed toolchain" 1>&2
        exit 1
    fi

    # Build or run one of the tests below, reporting the one that failed; in
    # CI, also as an annotation, which is visible without the (login-only) log.
    run_native() {
        rc=0
        "$@" || rc=$?
        if [ $rc -ne 0 ]; then
            # A binary that dies before printing anything is usually about the
            # libraries it was linked against, so show those too.
            if [ "$(uname)" = "Darwin" ] && [ -x "$1" ]; then
                echo "--- otool -L $1:" 1>&2
                otool -L "$1" 1>&2 || true
            fi
            echo "error: $* failed with exit code $rc" 1>&2
            if [ -n "$GITHUB_ACTIONS" ]; then
                printf "::error::%s failed with exit code %d\n" "$*" $rc 1>&2
            fi
            exit $rc
        fi
    }

    rm -rf test/native-tests
    mkdir -p test/native-tests
    cd test/native-tests

    if [ "$(uname)" = "Darwin" ] && [ -z "$SDKROOT" ]; then
        # The system's own clang is a wrapper that gets the SDK from xcrun;
        # clang itself only looks at -isysroot, --sysroot or SDKROOT.
        SDKROOT=$(xcrun --show-sdk-path 2> /dev/null) || SDKROOT=
        export SDKROOT
    fi

    # Mach-O is linked by the Mach-O frontend of mold, which build-mold.sh
    # installs as ld64.mold; the ELF and COFF frontend of the same binary
    # (ld.mold) can't link Mach-O, and neither may be silently passed over for
    # ld64.lld. The bitcode of -flto is compiled by that frontend as well, with
    # the libLTO.dylib that it finds in lib next to its bin, so it stays mold
    # there too - where the toolchain carries the library.
    if [ -x "$PREFIX/bin/ld64.mold" ]; then
        for lto in "" -flto; do
            if [ -n "$lto" ] && [ ! -f "$PREFIX/lib/libLTO.dylib" ]; then
                continue
            fi
            lto_ld=$(echo "int main(void) { return 0; }" |
                "$PREFIX/bin/clang" -x c - $lto -o /dev/null -### 2>&1 |
                grep -o -- '[^ "]*ld64\.[a-z]*' | head -1)
            case $lto_ld in
            *ld64.mold) ;;
            *)
                echo "error: the native target${lto:+ with $lto} links with $lto_ld, not with mold" 1>&2
                exit 1
                ;;
            esac
        done
    fi

    # Whether the binaries that the toolchain builds run here as they are, or
    # have to be emulated - e.g. an aarch64 toolchain on an x86_64 builder, run
    # under qemu. That matters for the sanitizer checks below.
    [ -n "$EMULATED" ] ||
        [ "$(uname -m)" = "$("$PREFIX/bin/clang" -dumpmachine | cut -d - -f 1)" ] ||
        EMULATED=1

    # Plain C, and C++ with exceptions and thread local variables, built for
    # the host and run directly.
    run_native "$PREFIX/bin/clang" ../hello.c -o hello
    run_native ./hello

    run_native "$PREFIX/bin/clang++" ../hello-cpp.cpp -o hello-cpp
    run_native ./hello-cpp

    run_native "$PREFIX/bin/clang++" ../hello-exception.cpp -o hello-exception
    run_native ./hello-exception

    # The sanitizers come from the toolchain's own compiler-rt, built for the
    # host just like for the Windows targets - and must actually catch errors.
    # They can be run here too, unless the binaries are emulated: ASan takes
    # the size of the address space from where it happens to start, while
    # qemu-user places the program and its stack where its own emulation wants
    # them, so the two disagree and it aborts depending on the addresses that
    # the run got; LeakSanitizer additionally stops the world by having a
    # tracer child attach to the threads of the process with ptrace, which
    # qemu-user doesn't implement either. Build the tests everywhere, but run
    # them only where this works; where it doesn't, say so, and flag it in the
    # CI log, instead of quietly testing less than what it looks like.
    run_native "$PREFIX/bin/clang" -fsanitize=address ../leak.c -o leak-probe
    run_native "$PREFIX/bin/clang" -fsanitize=address ../hello.c -o hello-asan
    run_native "$PREFIX/bin/clang" -fsanitize=address ../bufferoverflow.c -o bufferoverflow
    run_native "$PREFIX/bin/clang" -fsanitize=undefined -fno-sanitize-recover=undefined \
        ../ubsan.c -o ubsan

    # Leak detection is on by default on ELF, but off on macOS, where the
    # sanitizers ship with the OS; the runtime supports it there as well, so it
    # is asked for explicitly.
    ASAN_ENV="env ASAN_OPTIONS=detect_leaks=1"
    if [ -n "$EMULATED" ]; then
        ASAN_ENV="env ASAN_OPTIONS=detect_leaks=0"
        msg="the sanitizer checks are skipped, as the sanitizers can't be used when the binaries are emulated (qemu-user doesn't reproduce the address space layout that they need, nor implement ptrace) - they are only covered when the tests run on the target machine itself"
        echo "warning: $msg" 1>&2
        [ -z "$GITHUB_ACTIONS" ] ||
            echo "::warning title=Sanitizer checks not covered::$msg"
    else
        if ! $ASAN_ENV ./leak-probe 2>&1 | grep -q "LeakSanitizer: detected memory leaks"; then
            echo "error: LeakSanitizer didn't report the probed leak" 1>&2
            exit 1
        fi

        run_native $ASAN_ENV ./hello-asan

        if $ASAN_ENV ./bufferoverflow 1 2>&1 | grep -q "ERROR: AddressSanitizer"; then
            :
        else
            echo "error: -fsanitize=address didn't report the expected error" 1>&2
            exit 1
        fi

        if ./ubsan test; then
            echo "error: -fsanitize=undefined didn't report the expected error" 1>&2
            exit 1
        fi
    fi

    # The OpenMP runtime is built for the host as well (libomp in $PREFIX/lib).
    # Its affinity detection asserts when run in a container with a limited
    # cpu set, which isn't what is being tested here.
    run_native "$PREFIX/bin/clang" -fopenmp ../hello-omp.c -o hello-omp
    run_native env KMP_AFFINITY=disabled ./hello-omp

    # Both the OpenMP runtime and the sanitizer runtime that get linked in must
    # be the ones from the toolchain, not ones from the host - the whole point
    # of the native target is to not depend on the host's counterparts.
    case $(uname) in
    Darwin)
        libomp_libs=$(otool -L hello-omp)
        asan_libs=$(otool -L hello-asan)
        ;;
    *)
        libomp_libs=$("$PREFIX/bin/llvm-readelf" --dynamic hello-omp)
        asan_libs=$("$PREFIX/bin/llvm-readelf" --dynamic hello-asan)
        ;;
    esac
    if ! echo "$libomp_libs" | grep -q libomp; then
        echo "error: hello-omp isn't linked against the bundled libomp" 1>&2
        exit 1
    fi
    # On ELF the ASan runtime is linked into the executable statically, so
    # what is checked is that the runtime directory is the one inside the
    # toolchain, and that no sanitizer runtime of the host gets linked in.
    if ! "$PREFIX/bin/clang" -print-runtime-dir | grep -q "^$PREFIX/"; then
        echo "error: the compiler-rt runtime directory isn't in $PREFIX" 1>&2
        exit 1
    fi
    if echo "$asan_libs" | grep -q libasan; then
        echo "error: hello-asan is linked against the host's libasan" 1>&2
        exit 1
    fi

    if [ -d "$PREFIX/include/c++/v1" ]; then
        # The bundled libc++ must be the C++ library that is used, for headers
        # as well as for linking; the host's own C++ library must not leak in.
        # Check the whole include search list: on macOS the SDK has got a
        # c++/v1 directory of its own, which matches just as well as the
        # bundled one when only the tail of the path is looked at.
        cxx_inc=$("$PREFIX/bin/clang++" -E -v ../hello-cpp.cpp -o /dev/null 2>&1 |
                  sed -n 's/^ \(.*c++\/v1\)$/\1/p')
        if [ -z "$cxx_inc" ]; then
            echo "error: no C++ headers are found at all" 1>&2
            exit 1
        fi
        for dir in $cxx_inc; do
            # Normalize, as clang spells some of the paths with a ".." in them.
            dir=$(cd "$dir" && pwd) || dir=$dir
            if [ "$dir" != "$PREFIX/include/c++/v1" ]; then
                echo "error: the C++ headers in $dir are used along with the bundled libc++" 1>&2
                exit 1
            fi
        done
        case $(uname) in
        Darwin)
            # On macOS the bundled libc++ is linked statically, so it can't be
            # seen as a library that is linked against; look for its code in
            # the binary instead, and check that the libc++ of the system isn't
            # linked in alongside it. otool -l is included for the rpath.
            libs=$(otool -L hello-cpp; otool -l hello-cpp)
            if ! "$PREFIX/bin/llvm-nm" --defined-only hello-cpp | grep -q "NSt3__1"; then
                echo "error: hello-cpp doesn't contain the code of the bundled libc++" 1>&2
                exit 1
            fi
            if otool -L hello-cpp | grep -q libc++; then
                echo "error: hello-cpp is linked against the libc++ of the system as well" 1>&2
                exit 1
            fi
            ;;
        *)
            # Read the dynamic section rather than run ldd, which only handles
            # the host's own binaries; this may be an aarch64 Linux toolchain
            # run on, or emulated on, a different machine.
            libs=$("$PREFIX/bin/llvm-readelf" --dynamic hello-cpp)
            if ! echo "$libs" | grep -q libc++; then
                echo "error: hello-cpp isn't linked against libc++" 1>&2
                exit 1
            fi
            ;;
        esac
        if ! echo "$libs" | grep -q "$PREFIX/lib"; then
            echo "error: hello-cpp doesn't look for libraries in $PREFIX/lib" 1>&2
            exit 1
        fi
        if echo "$libs" | grep -q libstdc++; then
            echo "error: hello-cpp is linked against the host's libstdc++, not the bundled libc++" 1>&2
            exit 1
        fi
        if echo "$libs" | grep -q libgcc; then
            echo "error: hello-cpp is linked against the host's libgcc, not the bundled compiler-rt" 1>&2
            exit 1
        fi
    else
        echo "warning: no bundled libc++ in $PREFIX, native C++ uses the host's" 1>&2
    fi

    cd ../..
    rm -rf test/native-tests
    exit 0
fi

: ${CORES:=$(nproc 2>/dev/null)}
: ${CORES:=$(sysctl -n hw.ncpu 2>/dev/null)}
: ${CORES:=4}
: ${ARCHS:=${TOOLCHAIN_ARCHS-i686 x86_64 armv7 aarch64 arm64ec}}

MAKE=make
if command -v gmake >/dev/null; then
    MAKE=gmake
fi
if [ "$(uname)" = "Windows_NT" ]; then
    # In busybox, prefer our mingw32-make. The plain "make" may be busybox's
    # primitive make (although in our builds of busybox, we disable that),
    # and "gmake" can be a different build from e.g. Strawberry Perl further
    # back in PATH.
    MAKE=mingw32-make
fi

case $(uname) in
Darwin)
    ;;
*)
    # Assume everything except macOS has got GNU make >= 4.0
    MAKEOPTS="-O"
esac

if [ -e /proc/sys/fs/binfmt_misc/WSLInterop ]; then
    # Detect running in WSL
    export WSL=1
    export TOOLEXT=.exe
fi

cd test

HAVE_UWP=1
cat<<EOF > is-ucrt.c
#include <corecrt.h>
#if !defined(_UCRT)
#error not ucrt
#endif
EOF
ANY_ARCH=$(echo $ARCHS | awk '{print $1}')
if $ANY_ARCH-w64-mingw32-gcc$TOOLEXT -E is-ucrt.c > /dev/null 2>&1; then
    IS_UCRT=1
else
    # If the default CRT isn't UCRT, we can't build for mingw32uwp.
    unset HAVE_UWP
fi
rm -f is-ucrt.c

if (echo "int main(){}" | $ANY_ARCH-w64-mingw32-gcc$TOOLEXT -x c++ - -o has-cfguard-test.exe -mguard=cf); then
    if llvm-readobj$TOOLEXT --coff-load-config has-cfguard-test.exe | grep -q 'CF_INSTRUMENTED (0x100)'; then
        HAVE_CFGUARD=1
    elif [ -n "$HAVE_CFGUARD" ]; then
        echo "error: Toolchain doesn't seem to include Control Flow Guard support." 1>&2
        rm -f has-cfguard-test.exe
        exit 1
    fi
    rm -f has-cfguard-test.exe
elif [ -n "$HAVE_CFGUARD" ]; then
    echo "error: Toolchain doesn't seem to include Control Flow Guard support." 1>&2
    exit 1
fi

: ${TARGET_OSES:=${TOOLCHAIN_TARGET_OSES-$DEFAULT_OSES}}

set_native() {
    arch="$1"
    winbuild="$2"
    case $arch in
    i686)
        NATIVE_X86=1
        RUN_I686=true
        ;;
    x86_64)
        NATIVE_X86=1
        RUN_I686=true
        RUN_X86_64=true
        ;;
    armv7)
        ;;
    aarch64)
        # Windows/ARM64 can run i686 binaries. Not setting NATIVE_X86 - the
        # asan tests don't run correctly when emulated on ARM64.
        NATIVE_AARCH64=1
        RUN_I686=true
        RUN_AARCH64=true

        if [ -n "$winbuild" ] && [ "$winbuild" -ge 22000 ]; then
            # Since Windows 11, x86_64 binaries can also be emulated.
            RUN_X86_64=true
            # arm64ec can also be executed (as it is part of being able to
            # execute x86_64).
            RUN_ARM64EC=true
            NATIVE_ARM64EC=1
        fi
        if [ -n "$winbuild" ] && [ "$winbuild" -lt 26100 ]; then
            # Since Windows 11 24H2 armv7 binaries can no longer be
            # executed. (It is also possible to be unable to run armv7
            # binaries on older OS versions, if the hardware is incapable
            # of it, like on Apple Silicon macs.)
            NATIVE_ARMV7=1
            RUN_ARMV7=true
        fi

        if [ -z "$IS_UCRT" ]; then
            # If targeting msvcrt.dll, skip executing the x86 binaries
            # emulated. They do run, but statically linked mingw math
            # functions fail some tests, when running emulated; those functions
            # rely on 80 bit long doubles actually having more precision than
            # 64 bit doubles.
            unset RUN_I686
            unset RUN_X86_64
        fi
        ;;
    esac
}

# This script can be run in a number of configurations:
# - On Linux, where one possibly can run tests on the local machine with wine
#   (if available), and possibly also remotely running tests on a different
#   machine with suitable COPY_*/RUN_* variables (wrapping scp/ssh).
# - In WSL, running a native Windows toolchain.
# - In an msys2 shell.

if [ -z "$RUN_X86_64" ] && [ -z "$RUN_I686" ] && [ -z "$RUN_ARMV7" ] && [ -z "$RUN_AARCH64" ]; then
    case $(uname) in
    MINGW*|MSYS*|CYGWIN*)
        # On Windows/arm64, we may be running x86_64 msys2 emulated, so we
        # can't rely on "uname -m" here. But the msys2 "uname" output indicates
        # the real host architecture, and the Windows build version.
        if [ "$(uname | cut -d - -f 4)" = "ARM64" ]; then
            winbuild="$(uname | cut -d - -f 3)"
            set_native aarch64 $winbuild
        elif [ "$(uname -m)" = "i686" ] && [ "$(uname | cut -d - -f 4)" != "WOW64" ]; then
            set_native i686
        else
            set_native x86_64
        fi
        ;;
    Windows_NT) # Busybox
        case $(uname -m) in
        i386|i686|x86_64)
            # Assume that any current x86 machine is capable of running 64 bit
            # binaries.
            set_native x86_64
            ;;
        armv7|aarch64)
            # Busybox uname -v prints the plain build number, like "22000".
            set_native aarch64 "$(uname -v)"
            ;;
        esac
        ;;
    Linux)
        if [ -e /proc/sys/fs/binfmt_misc/WSLInterop ]; then
            # On WSL, inspect the architecture and build number.
            winbuild="$(PATH=$PATH:/mnt/c/Windows/System32 cmd.exe /c ver 2>/dev/null | cut -s -d . -f 3)"
            set_native "$(uname -m)" "$winbuild"
        elif command -v wine >/dev/null; then
            # On Linux, use Wine if available. (On macOS, it's less clear
            # what Wine can execute; it's most likely an x86_64 version
            # emulated with Rosetta. Thus don't automatically use Wine on
            # macOS.)
            case $(uname -m) in
            x86_64)
                # Assume that Wine, if installed, supports both 32 and 64 bit
                # binaries.
                : ${RUN_X86_64:=wine}
                : ${RUN_I686:=wine}
                ;;
            aarch64)
                # Don't assume that the installed Wine can run armv7 binaries
                # too. (Versions since Wine 10.2 can, if both an armv7 and
                # aarch64 version is installed together.)
                : ${RUN_AARCH64:=wine}
                ;;
            esac
        fi
        ;;
    esac
fi


for arch in $ARCHS; do
    unset HAVE_ASAN
    HAVE_UBSAN=1
    HAVE_OPENMP=1
    prefix_arch="$arch"
    case $arch in
    i686)
        RUN="$RUN_I686"
        COPY="$COPY_I686"
        NATIVE="$NATIVE_X86"
        if [ -n "$IS_UCRT" ]; then
            HAVE_ASAN=1
        fi
        ;;
    x86_64)
        RUN="$RUN_X86_64"
        COPY="$COPY_X86_64"
        NATIVE="$NATIVE_X86"
        if [ -n "$IS_UCRT" ]; then
            HAVE_ASAN=1
        fi
        ;;
    armv7)
        RUN="$RUN_ARMV7"
        COPY="$COPY_ARMV7"
        NATIVE="$NATIVE_ARMV7"
        ;;
    aarch64)
        RUN="$RUN_AARCH64"
        COPY="$COPY_AARCH64"
        NATIVE="$NATIVE_AARCH64"
        ;;
    arm64ec)
        unset HAVE_UBSAN
        RUN="$RUN_ARM64EC"
        COPY="$COPY_ARM64EC"
        NATIVE="$NATIVE_ARM64EC"
        prefix_arch="aarch64"
        ;;
    esac

    TARGET=all
    if [ -n "$RUN" ] && [ "$RUN" != "false" ]; then
        TARGET=test
        if [ "$RUN" = "true" ]; then
            unset RUN
        fi
    fi
    COPYARG=""
    if [ -n "$COPY" ]; then
        COPYARG="COPY=$COPY"
    fi

    # The -flto links reach lld, not mold: the driver passes bitcode only to a
    # linker it knows to take it, which for a MinGW target is -fuse-ld=lld
    # (clang/lib/Driver/ToolChains/CommonArgs.cpp), and answers mold with
    # "unable to pass LLVM bit-code files to linker". The wrapper of the
    # toolchain keeps those links on lld, so check that it does, rather than
    # letting a regression hide behind the fallback.
    if [ -e "$PREFIX/bin/ld.lld$TOOLEXT" ] || [ -e "$PREFIX/bin/ld.lld.exe" ]; then
        lto_linker=$(echo "int main(){}" |
            "$arch-w64-mingw32-gcc" -x c - -flto -o /dev/null -### 2>&1 |
            grep -o -- '[^ "]*ld\.lld[^ "]*' | sed -n 1p || true)
        case $lto_linker in
        *ld.lld*) ;;
        *)
            echo "error: -flto for $arch links with '$lto_linker', not with lld" 1>&2
            exit 1
            ;;
        esac
    fi

    TEST_DIR="$arch"
    [ -z "$CLEAN" ] || rm -rf $TEST_DIR
    mkdir -p $TEST_DIR
    cd $TEST_DIR
    # The -flto tests link once with the linker the configuration names and
    # once with lld explicitly, which is what LLD_PATH points at.
    LLD_PATH=$PREFIX/bin/ld.lld$TOOLEXT
    [ -e "$LLD_PATH" ] || LLD_PATH=$PREFIX/bin/ld.lld.exe
    [ -e "$LLD_PATH" ] || LLD_PATH=
    $MAKE -f ../Makefile ARCH=$arch HAVE_UWP=$HAVE_UWP HAVE_CFGUARD=$HAVE_CFGUARD HAVE_ASAN=$HAVE_ASAN HAVE_UBSAN=$HAVE_UBSAN HAVE_OPENMP=$HAVE_OPENMP NATIVE=$NATIVE RUNTIMES_SRC=$PREFIX/$prefix_arch-w64-mingw32/bin LLD_PATH="$LLD_PATH" clean
    $MAKE -f ../Makefile ARCH=$arch HAVE_UWP=$HAVE_UWP HAVE_CFGUARD=$HAVE_CFGUARD HAVE_ASAN=$HAVE_ASAN HAVE_UBSAN=$HAVE_UBSAN HAVE_OPENMP=$HAVE_OPENMP NATIVE=$NATIVE RUNTIMES_SRC=$PREFIX/$prefix_arch-w64-mingw32/bin LLD_PATH="$LLD_PATH" RUN="$RUN" $COPYARG $MAKEOPTS -j$CORES $TARGET
    cd ..
done

set +x

echo ==============================
echo All tests succeeded
echo ==============================
