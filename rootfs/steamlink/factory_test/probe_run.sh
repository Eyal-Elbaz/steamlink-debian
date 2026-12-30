#!/bin/sh

set -u

# Use after the stock launcher's fts-set line; this probe deliberately does not call it.
DISK=/mnt/disk
READER="$DISK/steamlink/factory_test/read_regs"

if ! command -v timeout >/dev/null 2>&1; then
    echo "timeout is required to bound probe setup; refusing to continue." >&2
    exit 1
fi
if timeout -t 1 true >/dev/null 2>&1; then
    TIMEOUT_STYLE=busybox
elif timeout 1 true >/dev/null 2>&1; then
    TIMEOUT_STYLE=gnu
else
    echo "Could not determine a working timeout syntax." >&2
    exit 1
fi

timeout_run() {
    seconds=$1
    shift
    if [ "$TIMEOUT_STYLE" = busybox ]; then
        timeout -t "$seconds" "$@"
    else
        timeout "$seconds" "$@"
    fi
}

echo "Mounting devices"
if ! timeout_run 10 mount -t proc proc "$DISK/proc"; then
    echo "Could not mount proc in the USB rootfs." >&2
    exit 1
fi
if ! timeout_run 10 mount -o rbind /sys "$DISK/sys"; then
    echo "Could not bind-mount sys in the USB rootfs." >&2
    exit 1
fi
if ! timeout_run 10 mount -o rbind /dev "$DISK/dev"; then
    echo "Could not bind-mount dev in the USB rootfs." >&2
    exit 1
fi

if ! timeout_run 20 sync; then
    echo "sync failed before RAM capture." >&2
    exit 1
fi

if ! awk '
    $2 == "/mnt/disk" {
        count = split($4, options, ",")
        for (i = 1; i <= count; i++) {
            if (options[i] == "rw")
                writable = 1
        }
    }
    END { exit !writable }
' /proc/mounts; then
    echo "/mnt/disk is not mounted read-write; refusing to write probe output." >&2
    exit 1
fi

if [ ! -x "$READER" ]; then
    echo "Static register reader is missing or not executable: $READER" >&2
    exit 1
fi

AVAILABLE_KB=$(timeout_run 10 df -Pk "$DISK" | awk 'END { print $4 }')
case "$AVAILABLE_KB" in
    ''|*[!0-9]*)
        echo "Could not determine free space on $DISK." >&2
        exit 1
        ;;
esac
if [ "$AVAILABLE_KB" -lt 16384 ]; then
    echo "Need at least 16 MiB free on $DISK; found ${AVAILABLE_KB} KiB." >&2
    exit 1
fi

STAMP=$(date -u +%Y%m%dT%H%M%SZ)-$$
OUT="$DISK/probe/$STAMP"
if ! timeout_run 10 mkdir -p "$OUT"; then
    echo "Could not create probe output directory $OUT." >&2
    exit 1
fi
if ! exec >"$OUT/probe.log" 2>&1; then
    echo "Could not open probe log under $OUT." >&2
    exit 1
fi

ram_read() {
    sample=$1
    address=$2
    size=$3
    output="$OUT/${sample}-${address}.raw"

    echo "Reading RAM $address ($size bytes) to $output"
    if ! "$READER" --dump "$address" "$size" >"$output"; then
        echo "RAM read failed or timed out for $address." >&2
        return 1
    fi
    actual_size=$(wc -c <"$output")
    if [ "$actual_size" -ne "$size" ]; then
        echo "Short RAM read: expected $size bytes, received $actual_size" >&2
        return 1
    fi
}

read_registers() {
    name=$1
    address=$2
    words=$3
    echo "Reading $name range $address ($words words)"
    "$READER" "$address" "$words" 2000 >"$OUT/$name.txt"
}

ram_read snapshot1 0x12032000 2073600 || exit 1
ram_read snapshot1 0x1222C400 2073600 || exit 1
ram_read snapshot1 0x1E250000 2097152 || exit 1
if ! timeout_run 10 sleep 5; then
    echo "Could not wait between RAM snapshots." >&2
    exit 1
fi
ram_read snapshot2 0x12032000 2073600 || exit 1
ram_read snapshot2 0x1222C400 2073600 || exit 1
ram_read snapshot2 0x1E250000 2097152 || exit 1

read_registers DHUB 0xF7F50D00 3 || exit 1
read_registers FE 0xF7F70414 4 || exit 1
read_registers DMX 0xF7F72C04 6 || exit 1

if ! timeout_run 20 sync; then
    echo "sync failed before kexec." >&2
    exit 1
fi
echo "Loading next kernel"
if ! timeout_run 15 insmod "$DISK/boot/kexec_load.ko"; then
    echo "Could not load kexec module." >&2
    exit 1
fi
if ! timeout_run 30 chroot "$DISK/" /usr/bin/kexec -l /boot/zImage \
    --initrd /boot/initramfs-linux-steam.img \
    --dtb /boot/berlin2cd-valve-steamlink.dtb \
    --command-line "root=/dev/sda1 rootwait rw init=/lib/systemd/systemd console=ttyS0,115200n8 console=tty0 loglevel=8 clk_ignore_unused usbcore.autosuspend=-1"; then
    echo "Could not load the next kernel." >&2
    exit 1
fi
if ! timeout_run 30 chroot "$DISK/" /usr/bin/kexec -e; then
    echo "kexec failed." >&2
    exit 1
fi
