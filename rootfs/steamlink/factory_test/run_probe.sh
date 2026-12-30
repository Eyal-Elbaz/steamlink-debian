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

# Sentinel: probe-only dry run. Skip mount/insmod/kexec and exit; S01config
# continues (umounts the disk) after run.sh returns.
if [ -f "$DISK/probe/ONLY" ]; then
    echo "probe/ONLY sentinel present; skipping probe and kexec." >&2
    exit 0
fi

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
    echo "sync failed before probe." >&2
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
if [ "$AVAILABLE_KB" -lt 98304 ]; then
    echo "Need at least 96 MiB free on $DISK; found ${AVAILABLE_KB} KiB." >&2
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

# Stock-system state captures (read before chroot).
echo "Capturing stock system state"
uptime > "$OUT/uptime.txt" 2>&1 || true
ps > "$OUT/ps.txt" 2>&1 || true
if [ -d /proc/galois_shm ]; then
    ls -laR /proc/galois_shm > "$OUT/galois_shm_ls.txt" 2>&1 || true
    for f in /proc/galois_shm/meminfo /proc/galois_shm/baseinfo /proc/galois_shm/detail /proc/galois_shm/stat; do
        [ -r "$f" ] || continue
        cat "$f" > "$OUT/galois_shm_$(basename "$f").txt" 2>&1 || true
    done
else
    echo "/proc/galois_shm not present" > "$OUT/galois_shm_ls.txt"
fi
cat /proc/iomem > "$OUT/iomem.txt" 2>&1 || true
dmesg > "$OUT/dmesg.txt" 2>&1 || true
ls -l /dev > "$OUT/dev.txt" 2>&1 || true

mark_next() {
    # $1 = address, $2 = size (optional)
    if [ $# -ge 2 ]; then
        printf 'NEXT=%s %s\n' "$1" "$2" > "$DISK/probe/NEXT"
    else
        printf 'NEXT=%s\n' "$1" > "$DISK/probe/NEXT"
    fi
    sync
}

dump_range() {
    # $1=name $2=address $3=size
    mark_next "$2" "$3"
    echo "Dumping $1 at $2 ($3 bytes)"
    if ! "$READER" --dump "$2" "$3" >"$OUT/$1.raw"; then
        echo "Dump failed for $1 at $2." >&2
        return 1
    fi
    actual=$(wc -c <"$OUT/$1.raw")
    if [ "$actual" -ne "$3" ]; then
        echo "Short dump $1: expected $3, got $actual" >&2
        return 1
    fi
}

read_registers() {
    # $1=name $2=address $3=words
    mark_next "$2" "$3"
    echo "Reading $1 at $2 ($3 words)"
    "$READER" "$2" "$3" 2000 >"$OUT/$1.txt"
}

MODE=${MODE:-full}

# --- resolve exactly... (keep existing) ---

# Stock-state captures (read before chroot).
echo "Capturing stock system state"
uptime > "$OUT/uptime.txt" 2>&1 || true
ps > "$OUT/ps.txt" 2>&1 || true
if [ -d /proc/galois_shm ]; then
    ls -laR /proc/galois_shm > "$OUT/galois_shm_ls.txt" 2>&1 || true
    for f in /proc/galois_shm/meminfo /proc/galois_shm/baseinfo /proc/galois_shm/detail /proc/galois_shm/stat; do
        [ -r "$f" ] || continue
        cat "$f" > "$OUT/galois_shm_$(basename "$f").txt" 2>&1 || true
    done
else
    echo "/proc/galois_shm not present" > "$OUT/galois_shm_ls.txt"
fi
cat /proc/iomem > "$OUT/iomem.txt" 2>&1 || true
dmesg > "$OUT/dmesg.txt" 2>&1 || true
ls -l /dev > "$OUT/dev.txt" 2>&1 || true

# VPP/HDMI/CPCB register captures (contiguous ranges, NEXT= breadcrumbs).
read_registers VPP_BLOCK 0xF7F70000 128 || exit 1
read_registers VPP_PLANES 0xF7F70400 64 || exit 1
read_registers DHUB_CH0_CTL 0xF7F50B00 4 || exit 1
read_registers DHUB_CH0_CMD 0xF7F50D00 8 || exit 1
read_registers DHUB_BUSY 0xF7F50C00 1 || exit 1
read_registers DHUB_PENDING 0xF7F50C04 1 || exit 1
read_registers DHUB_CH_ST 0xF7F50F40 16 || exit 1
read_registers VPP_QUEUE 0xF7F40000 1024 || exit 1

if [ "$MODE" != "vpp" ]; then
    # Full probe: non-cache pool + AG dHub + AG TCM
    dump_range noncache_pool_0 0x1E000000 0x00800000 || exit 1
    dump_range noncache_pool_1 0x1E800000 0x00800000 || exit 1
    dump_range noncache_pool_2 0x1F000000 0x00800000 || exit 1
    dump_range noncache_pool_3 0x1F800000 0x00800000 || exit 1

    read_registers LDR_BG 0xF7F70400 5 || exit 1
    read_registers LDR_MAIN 0xF7F70414 5 || exit 1
    read_registers LDR_PIP 0xF7F70428 5 || exit 1
    read_registers LDR_PG 0xF7F70800 5 || exit 1
    read_registers LDR_IG 0xF7F71000 5 || exit 1
    read_registers LDR_CURSOR 0xF7F71800 5 || exit 1
    read_registers LDR_MOSD 0xF7F72400 5 || exit 1

    read_registers AG_CH9_CTL 0xF7D10B90 4 || exit 1
    read_registers AG_CH9_CMD2D 0xF7D10E20 8 || exit 1
    read_registers AG_BUSY_1D 0xF7D10C00 1 || exit 1
    read_registers AG_BUSY_2D 0xF7D10F00 1 || exit 1
    read_registers AG_CH_ST 0xF7D10F40 16 || exit 1

    dump_range ag_tcm 0xF7D00000 0x00006000 || true
fi

if ! timeout_run 20 sync; then
    echo "sync failed before kexec." >&2
    exit 1
fi

# Mark probe complete, then signal imminent kexec.
echo DONE > "$DISK/probe/DONE"
echo KEXEC_NEXT > "$DISK/probe/KEXEC_NEXT"
sync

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