#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd)
SDK_TOOLCHAIN="$REPO_ROOT/steamlink-sdk/toolchain"
CC="$SDK_TOOLCHAIN/bin/armv7a-cros-linux-gnueabi-gcc"
OUTPUT="$REPO_ROOT/rootfs/steamlink/factory_test/read_regs"

if [[ ! -x $CC ]]; then
    printf 'SDK compiler not found: %s\n' "$CC" >&2
    exit 1
fi

LD_LIBRARY_PATH="$SDK_TOOLCHAIN/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    "$CC" --sysroot="$REPO_ROOT/steamlink-sdk/rootfs" \
    -std=c11 -O2 -Wall -Wextra -Werror -static -s \
    "$SCRIPT_DIR/read_regs.c" -o "$OUTPUT"

if readelf -l "$OUTPUT" | grep -q 'INTERP'; then
    printf 'Reader unexpectedly has a dynamic interpreter.\n' >&2
    exit 1
fi

printf 'Built static ARM reader: %s\n' "$OUTPUT"
