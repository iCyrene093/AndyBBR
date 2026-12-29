#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu
kver=${1:-$(uname -r)}
tree=${2:-/lib/modules/$kver/build}
[ -f "$tree/Makefile" ] || { echo "No prepared kernel headers at $tree" >&2; exit 1; }
if grep -qs '^CONFIG_CC_IS_CLANG=y' "$tree/.config" || grep -qs '^#define CONFIG_CC_IS_CLANG 1' "$tree/include/generated/autoconf.h"; then
    ver=$(sed -n 's/^#define CONFIG_CLANG_VERSION \([0-9]*\).*/\1/p' "$tree/include/generated/autoconf.h" 2>/dev/null || :)
    suffix=1
    if [ -n "$ver" ]; then
        major=$((ver/10000))
        suffix="-$major"
        for tool in clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-strip llvm-objdump llvm-readelf; do
            if ! command -v "$tool-$major" >/dev/null 2>&1; then suffix=1; break; fi
        done
    fi
    set -- "LLVM=$suffix"
else
    major=$(sed -n 's/^#define CONFIG_GCC_VERSION \([0-9]*\).*/\1/p' "$tree/include/generated/autoconf.h" 2>/dev/null || :)
    if [ -n "$major" ] && command -v "gcc-$((major/10000))" >/dev/null; then
        set -- "CC=gcc-$((major/10000))"
    else
        set --
    fi
fi
exec make -C "$tree" M="$(pwd -P)" "$@" modules
