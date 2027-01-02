#!/bin/sh
#
# Report the highest GLIBC symbol version that the binaries of a toolchain
# ask for, i.e. the oldest glibc that they run on; with --max=<version>, fail
# if any asks for more. Needs objdump, which reads any architecture.

set -e

MAX=
while [ $# -gt 0 ]; do
    case "$1" in
    --max=*)
        MAX=${1#--max=}
        ;;
    -*)
        echo "Unknown parameter: $1" 1>&2
        exit 1
        ;;
    *)
        PREFIX=$1
        ;;
    esac
    shift
done

if [ -z "$PREFIX" ]; then
    echo "$0 [--max=<version>] <installed toolchain>" 1>&2
    exit 1
fi

# The version of a binary is the highest one among the symbols it imports;
# static binaries and data files have none.
FOUND=
for f in $(find "$PREFIX" \( -type f -o -type l \) \( -name '*.so*' \
        -o -perm -u+x \) | sort); do
    v=$(objdump -T "$f" 2>/dev/null | grep -o 'GLIBC_[0-9.]*' |
        sed 's/^GLIBC_//' | sort -V | tail -1) || true
    case $v in
    '' | *[!0-9.]*) continue ;;
    esac
    FOUND="$FOUND$v $f
"
done

if [ -z "$FOUND" ]; then
    echo "error: no ELF binaries found in $PREFIX" 1>&2
    exit 1
fi

printf '%s' "$FOUND" | sort -V
HIGHEST=$(printf '%s' "$FOUND" | awk '{ print $1 }' | sort -V | tail -1)
echo "highest: $HIGHEST"

if [ -n "$MAX" ] && [ "$(printf '%s\n%s\n' "$MAX" "$HIGHEST" |
        sort -V | tail -1)" != "$MAX" ]; then
    echo "error: the toolchain asks for glibc $HIGHEST, which is newer than $MAX" 1>&2
    exit 1
fi
