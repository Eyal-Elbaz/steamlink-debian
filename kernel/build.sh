#!/usr/bin/env bash

set -e

REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

export ARCH=arm; export LOCALVERSION="-steam"

mkdir boot
cd steamlink-sdk
source setenv.sh
cd ../linux-$KERNEL_VERSION
if [[ "$KERNEL_VERSION" == "6.1.115" ]]; then
    PATCH="$REPO_ROOT/kernel/patches/0001-steamlink-no-driver-shm-reservation.patch"
    if ! git apply --reverse --check "$PATCH" >/dev/null 2>&1; then
        git apply "$PATCH"
    fi
    ./scripts/kconfig/merge_config.sh -m .config "$REPO_ROOT/kernel/phase1-simplefb.config"
fi
make oldconfig
make -j$(nproc)
make modules
mkdir /tmp/build-modules
INSTALL_MOD_PATH=/tmp/build-modules make modules_install