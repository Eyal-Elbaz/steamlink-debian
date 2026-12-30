#!/usr/bin/env bash

set -u
umask 077

usage() {
    printf 'Usage: %s <device-ip>\n' "${0##*/}" >&2
    printf 'Optional: SSH_USER=root ALLOW_NON_STOCK=1 COLLECT_RAM=1\n' >&2
}

if [[ $# -ne 1 || ! $1 =~ ^[0-9A-Fa-f:.]+$ ]]; then
    usage
    exit 2
fi

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd)
DEVICE_IP=$1
SSH_USER=${SSH_USER:-root}
ALLOW_NON_STOCK=${ALLOW_NON_STOCK:-0}
COLLECT_RAM=${COLLECT_RAM:-0}

if [[ ! $SSH_USER =~ ^[A-Za-z_][A-Za-z0-9._-]*$ ]]; then
    printf 'Invalid SSH_USER: use a simple login name.\n' >&2
    exit 2
fi
if [[ $COLLECT_RAM != 0 && $COLLECT_RAM != 1 ]]; then
    printf 'Invalid COLLECT_RAM: use 0 or 1.\n' >&2
    exit 2
fi

if ! git -C "$REPO_ROOT" check-ignore -q stock_firmware; then
    printf 'Refusing to collect: stock_firmware/ is not git-ignored.\n' >&2
    exit 1
fi

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
OUT_DIR="$REPO_ROOT/stock_firmware/${STAMP}-${DEVICE_IP//:/_}"
REMOTE="${SSH_USER}@${DEVICE_IP}"
SSH_CONTROL_DIR=$(mktemp -d "${TMPDIR:-/tmp}/steamlink-ssh.XXXXXX") || {
    printf 'Could not create temporary SSH control directory.\n' >&2
    exit 1
}
SSH_CONTROL_SOCKET="$SSH_CONTROL_DIR/control"
SSH_CMD=(ssh -T
    -o PubkeyAuthentication=no
    -o PreferredAuthentications=keyboard-interactive,password
    -o ControlMaster=auto
    -o ControlPersist=10m
    -o "ControlPath=$SSH_CONTROL_SOCKET"
    -o ConnectTimeout=10
    -o ServerAliveInterval=15
    -o ServerAliveCountMax=2)

cleanup_ssh() {
    ssh -S "$SSH_CONTROL_SOCKET" -O exit "$REMOTE" >/dev/null 2>&1 || true
    rm -f -- "$SSH_CONTROL_SOCKET"
    rmdir -- "$SSH_CONTROL_DIR" 2>/dev/null || true
}
trap cleanup_ssh EXIT

mkdir -p "$OUT_DIR"/{logs,system,proc,display,framebuffer,clocks,devicetree,userspace,firmware,ram}
LOG="$OUT_DIR/pull.log"

log() {
    printf '%s\t%s\n' "$(date -u +%FT%TZ)" "$*" >> "$LOG"
}

capture() {
    local relative_path=$1
    local remote_command=$2
    local output="$OUT_DIR/$relative_path"
    local error_file="$OUT_DIR/logs/${relative_path//\//_}.stderr"
    local rc

    mkdir -p "$(dirname -- "$output")"
    if "${SSH_CMD[@]}" "$REMOTE" "$remote_command" > "$output" 2> "$error_file"; then
        log "OK $relative_path"
    else
        rc=$?
        log "FAILED rc=$rc $relative_path (see logs/${relative_path//\//_}.stderr)"
    fi
}

capture_ram_range() {
    local sample=$1
    local address_hex=$2
    local size_bytes=$3
    local address_value
    local offset_blocks
    local count_blocks
    local relative_path="ram/${sample}-${address_hex}.raw"
    local output="$OUT_DIR/$relative_path"
    local error_file="$OUT_DIR/logs/${relative_path//\//_}.stderr"
    local remote_command
    local actual_size
    local rc

    if [[ ! $address_hex =~ ^0x[0-9A-Fa-f]+$ || ! $size_bytes =~ ^[0-9]+$ ]]; then
        log "FAILED invalid RAM range $address_hex size=$size_bytes"
        return 2
    fi

    address_value=$((address_hex))
    if (( address_value % 1024 != 0 || size_bytes % 1024 != 0 )); then
        log "FAILED unaligned RAM range $address_hex size=$size_bytes"
        return 2
    fi

    offset_blocks=$((address_value / 1024))
    count_blocks=$((size_bytes / 1024))
    remote_command="dd if=/dev/mem bs=1024 skip=$offset_blocks count=$count_blocks"

    if "${SSH_CMD[@]}" "$REMOTE" "$remote_command" > "$output" 2> "$error_file"; then
        actual_size=$(wc -c < "$output")
        if (( actual_size == size_bytes )); then
            log "OK $relative_path ($actual_size bytes)"
        else
            printf 'Expected %s bytes, received %s bytes.\n' "$size_bytes" "$actual_size" >> "$error_file"
            log "FAILED size mismatch $relative_path (expected $size_bytes, received $actual_size)"
            return 1
        fi
    else
        rc=$?
        log "FAILED rc=$rc $relative_path (see logs/${relative_path//\//_}.stderr)"
        return "$rc"
    fi
}

archive_path() {
    local relative_path=$1
    local remote_path=$2
    local output="$OUT_DIR/$relative_path"
    local error_file="$OUT_DIR/logs/${relative_path//\//_}.stderr"
    local rc

    mkdir -p "$(dirname -- "$output")"
    if "${SSH_CMD[@]}" "$REMOTE" \
        "if [ -d '$remote_path' ]; then tar -C '$remote_path' -cf - .; else echo 'missing: $remote_path' >&2; exit 1; fi" \
        > "$output" 2> "$error_file"; then
        if tar -tf "$output" > /dev/null 2>&1; then
            log "OK $relative_path"
        else
            log "FAILED invalid archive $relative_path"
        fi
    else
        rc=$?
        log "FAILED rc=$rc $relative_path (see logs/${relative_path//\//_}.stderr)"
    fi
}

log "Collection started for $REMOTE. Read-only commands only; no register reads or writes."

if ! "${SSH_CMD[@]}" "$REMOTE" 'uname -a; cat /proc/version' \
    > "$OUT_DIR/system/preflight.txt" 2> "$OUT_DIR/logs/preflight.stderr"; then
    log "FAILED SSH preflight; see logs/preflight.stderr"
    printf 'SSH preflight failed. See %s\n' "$OUT_DIR/logs/preflight.stderr" >&2
    exit 1
fi
log "OK system/preflight.txt"

if ! grep -q '3\.8' "$OUT_DIR/system/preflight.txt" && [[ $ALLOW_NON_STOCK != 1 ]]; then
    log "STOPPED: target did not identify as Linux 3.8; no dumps collected"
    printf 'Target does not look like the expected stock Linux 3.8 system.\n' >&2
    printf 'No collection was performed. Confirm the target or set ALLOW_NON_STOCK=1.\n' >&2
    exit 1
fi

capture system/uname.txt 'uname -a'
capture proc/version.txt 'cat /proc/version'
capture proc/cmdline.txt 'cat /proc/cmdline'
capture proc/cpuinfo.txt 'cat /proc/cpuinfo'
capture proc/config.gz-or-boot-config.txt '
if [ -r /proc/config.gz ]; then
    cat /proc/config.gz
else
    found=0
    for f in /boot/config*; do
        [ -r "$f" ] || continue
        printf "# %s\n" "$f"
        cat "$f"
        found=1
    done
    [ "$found" -eq 1 ] || exit 1
fi'

for proc_file in iomem ioports interrupts devices modules mtd partitions; do
    capture "proc/$proc_file.txt" "cat /proc/$proc_file"
done

capture system/dmesg.txt 'dmesg'
capture system/mount.txt 'mount'
capture system/ps.txt 'ps'
capture system/lsmod.txt 'lsmod'

capture framebuffer/proc-fb.txt 'cat /proc/fb'
capture framebuffer/fb-sysfs.txt '
for d in /sys/class/graphics/fb*; do
    [ -d "$d" ] || continue
    printf "\n=== %s ===\n" "$d"
    for a in virtual_size stride bits_per_pixel modes name; do
        if [ -r "$d/$a" ]; then
            printf "%s: " "$a"
            cat "$d/$a"
        else
            printf "%s: MISSING\n" "$a"
        fi
    done
done'
capture framebuffer/fbset.txt '
if command -v fbset >/dev/null 2>&1; then
    fbset -i
else
    echo "fbset not installed" >&2
    exit 127
fi'
capture framebuffer/fb0.raw '
if [ -r /dev/fb0 ]; then
    cat /dev/fb0
else
    echo "/dev/fb0 not present/readable" >&2
    exit 1
fi'
capture display/classes.txt '
for p in /sys/class/drm /sys/class/display* /sys/class/video*; do
    [ -e "$p" ] || continue
    printf "\n=== %s ===\n" "$p"
    ls -la "$p" 2>&1
    for d in "$p"/*; do
        [ -e "$d" ] || continue
        printf "\n--- %s ---\n" "$d"
        ls -la "$d" 2>&1
    done
done'
capture system/dev-nodes.txt '
ls -la /dev
printf "\n=== Marvell/AMP/Berlin-like names ===\n"
for p in /dev/*marvell* /dev/*amp* /dev/*berlin* /dev/*pe*; do
    [ -e "$p" ] || continue
    ls -ld "$p"
done'
capture system/devmem-availability.txt '
if command -v devmem >/dev/null 2>&1; then
    printf "devmem command: "
    command -v devmem
else
    echo "No standalone devmem command"
fi
if command -v busybox >/dev/null 2>&1; then
    printf "\nBusyBox: "
    busybox 2>&1 | head -n 1
    if busybox --list 2>/dev/null | grep -x devmem; then
        echo "BusyBox devmem applet is available"
    else
        echo "BusyBox devmem applet is not listed"
    fi
else
    echo "BusyBox is not installed"
fi
exit 0'
capture proc/galois-shm.txt '
if [ -d /proc/galois_shm ]; then
    ls -laR /proc/galois_shm
    for f in /proc/galois_shm/meminfo /proc/galois_shm/baseinfo \
             /proc/galois_shm/detail /proc/galois_shm/stat; do
        [ -r "$f" ] || continue
        printf "\n=== %s ===\n" "$f"
        cat "$f"
    done
else
    echo "/proc/galois_shm not present"
fi'

capture clocks/clk-summary-or-proc-clocks.txt '
if [ -r /sys/kernel/debug/clk/clk_summary ]; then
    cat /sys/kernel/debug/clk/clk_summary
elif [ -r /proc/clocks ]; then
    cat /proc/clocks
else
    echo "No readable debugfs clk_summary or /proc/clocks; debugfs was not mounted." >&2
    exit 1
fi'
capture clocks/debugfs-listing.txt '
if [ -d /sys/kernel/debug ]; then
    ls -laR /sys/kernel/debug
else
    echo "/sys/kernel/debug not present" >&2
    exit 1
fi'
capture clocks/regulator-power-listing.txt '
for p in /sys/class/regulator /sys/class/power_supply /sys/devices/*/power \
         /sys/kernel/debug/regulator /sys/kernel/debug/power; do
    [ -e "$p" ] || continue
    printf "\n=== %s ===\n" "$p"
    ls -laR "$p" 2>&1
done'

capture devicetree/status.txt '
if [ -d /proc/device-tree ] || [ -d /sys/firmware/devicetree/base ]; then
    echo "Device Tree export paths present"
else
    echo "No Device Tree paths; this stock kernel may not be DT-based"
fi'
archive_path devicetree/proc-device-tree.tar /proc/device-tree
archive_path devicetree/sys-firmware-devicetree-base.tar /sys/firmware/devicetree/base

capture userspace/amp-marvell-berlin-paths.txt '
find / \( -path /proc -o -path /sys -o -path /dev -o -path /run \) -prune -o \
    -type f \( -iname "*amp*" -o -iname "*marvell*" -o -iname "*berlin*" \
        -o -iname "PE_Single_CPU" -o -iname "libPE.so*" \) -print 2>/dev/null'
capture userspace/marvell-amp-berlin-files.tar '
cd / &&
find . \( -path ./proc -o -path ./sys -o -path ./dev -o -path ./run \) -prune -o \
    -type f \( -iname "*amp*" -o -iname "*marvell*" -o -iname "*berlin*" \
        -o -iname "PE_Single_CPU" -o -iname "libPE.so*" \) -print 2>/dev/null |
tar -cf - -T -'
capture userspace/readelf-metadata.txt '
if ! command -v readelf >/dev/null 2>&1; then
    echo "readelf not installed" >&2
    exit 127
fi
find / \( -path /proc -o -path /sys -o -path /dev -o -path /run \) -prune -o \
    -type f \( -iname "*amp*" -o -iname "*marvell*" -o -iname "*berlin*" \
        -o -iname "PE_Single_CPU" -o -iname "libPE.so*" \) -print 2>/dev/null |
while IFS= read -r f; do
    printf "\n=== %s ===\n" "$f"
    readelf -h -d "$f" 2>&1 || true
done'
capture userspace/devmem-mappings.txt '
found=0
for d in /proc/[0-9]*; do
    [ -r "$d/maps" ] || continue
    matches=$(grep "/dev/mem" "$d/maps" 2>/dev/null || true)
    [ -n "$matches" ] || continue
    cmd=$(tr "\000" " " < "$d/cmdline" 2>/dev/null)
    printf "\n=== pid %s: %s ===\n" "${d##*/}" "$cmd"
    printf "%s\n" "$matches"
    found=1
done
if [ "$found" -eq 0 ]; then
    echo "No process maps /dev/mem."
fi'
capture userspace/display-process-maps.txt '
for d in /proc/[0-9]*; do
    [ -r "$d/cmdline" ] || continue
    cmd=$(tr "\000" " " < "$d/cmdline" 2>/dev/null)
    case "$cmd" in
        *amp*|*AMP*|*PE*|*Display*|*Video*|*video*)
            printf "\n=== pid %s: %s ===\n" "${d##*/}" "$cmd"
            cat "$d/maps" 2>&1
            ;;
    esac
done'
capture userspace/pe-stack-files.tar '
files=$(
for d in /proc/[0-9]*; do
    [ -r "$d/cmdline" ] && [ -r "$d/maps" ] || continue
    cmd=$(tr "\000" " " < "$d/cmdline" 2>/dev/null)
    case "$cmd" in
        *PE_Single_CPU*|*ampservice*)
            while IFS= read -r line; do
                case "$line" in
                    *" /home/steam/"*)
                        file="/${line##* /}"
                        case "$file" in
                            *" (deleted)") file=${file% (deleted)} ;;
                        esac
                        [ -f "$file" ] && printf "%s\n" "$file"
                        ;;
                esac
            done < "$d/maps"
            ;;
    esac
done | sort -u
)
if [ -z "$files" ]; then
echo "No mapped PE/AMP files under /home/steam were found." >&2
exit 1
fi
printf "%s\n" "$files" | tar -C / -cf - -T -'
capture userspace/pe-stack-readelf.txt '
if ! command -v readelf >/dev/null 2>&1; then
    echo "readelf not installed" >&2
    exit 127
fi
for d in /proc/[0-9]*; do
    [ -r "$d/cmdline" ] && [ -r "$d/maps" ] || continue
    cmd=$(tr "\000" " " < "$d/cmdline" 2>/dev/null)
    case "$cmd" in
        *PE_Single_CPU*|*ampservice*)
            while IFS= read -r line; do
                case "$line" in
                    *" /home/steam/"*)
                        file="/${line##* /}"
                        case "$file" in
                            *" (deleted)") file=${file% (deleted)} ;;
                        esac
                        if [ -f "$file" ]; then
                            printf "\n=== %s ===\n" "$file"
                            readelf -h -d "$file" 2>&1 || true
                        fi
                        ;;
                esac
            done < "$d/maps"
            ;;
    esac
done'
capture userspace/ldd-not-run.txt '
echo "ldd was not run: it may execute an unknown target binary. Static readelf output is collected instead."'
capture userspace/kexec-references.txt '
found=0
for p in /etc /steamlink /mnt /root /usr/local; do
    [ -d "$p" ] || continue
    if grep -R -n -I -E "kexec|initramfs|berlin2cd" "$p" 2>/dev/null; then
        found=1
    fi
done
if [ "$found" -eq 0 ]; then
    echo "No kexec/initramfs/berlin2cd references found in searched paths."
fi'
capture userspace/stock-S99steam.txt '
found=0
for f in /etc/init.d/S99steam /etc/init.d/startup/S99steam; do
    [ -r "$f" ] || continue
    printf "\n=== %s ===\n" "$f"
    cat "$f"
    found=1
done
if [ "$found" -eq 0 ]; then
    echo "S99steam was not readable at either known path." >&2
    exit 1
fi'
capture userspace/stock-rc-local.txt '
if [ -r /home/steam/rc.local ]; then
    cat /home/steam/rc.local
else
    echo "/home/steam/rc.local is missing or unreadable." >&2
    exit 1
fi'
capture userspace/display-startup-references.txt '
found=0
for root in /etc/init.d /etc/rc.d /etc/rcS.d /home/steam /steamlink; do
    [ -e "$root" ] || continue
    matches=$(grep -R -n -I -i -E "logo|fastlogo|vpp" "$root" 2>/dev/null || true)
    if [ -n "$matches" ]; then
        printf "%s\n" "$matches"
        found=1
    fi
done
if [ "$found" -eq 0 ]; then
    echo "No logo/fastlogo/VPP references found in readable startup paths."
fi'
capture system/display-dmesg-references.txt '
matches=$(dmesg 2>&1 | grep -i -E "logo|fastlogo|vpp" || true)
if [ -n "$matches" ]; then
    printf "%s\n" "$matches"
else
    echo "No logo/fastlogo/VPP references found in dmesg."
fi'

archive_path userspace/etc.tar /etc
archive_path userspace/steamlink.tar /steamlink
archive_path userspace/boot.tar /boot
capture userspace/startup-script-list.txt '
for root in /etc /steamlink /mnt; do
    [ -d "$root" ] || continue
    find "$root" -type f \( -iname "*kexec*" -o -name "*.sh" -o -name "*.service" -o -name "S[0-9]*" \) -print 2>/dev/null
done'
capture userspace/startup-scripts.tar '
for root in /etc /steamlink /mnt; do
    [ -d "$root" ] || continue
    find "$root" -type f \( -iname "*kexec*" -o -name "*.sh" -o -name "*.service" -o -name "S[0-9]*" \) -print 2>/dev/null
done | tar -C / -cf - -T -'
archive_path firmware/lib-firmware.tar /lib/firmware

capture system/register-read-status.txt '
echo "Not collected. Register access via /dev/mem is intentionally excluded pending explicit approval of exact ranges."'

if [[ $COLLECT_RAM == 1 ]]; then
    log "Starting first read-only RAM snapshot set from the stock system."
    for range in "0x12032000 2073600" "0x1222C400 2073600" "0x1E250000 2097152"; do
        read -r address size <<< "$range"
        capture_ram_range snapshot1 "$address" "$size" || true
    done
    sleep 5
    log "Starting second read-only RAM snapshot set after 5 seconds."
    for range in "0x12032000 2073600" "0x1222C400 2073600" "0x1E250000 2097152"; do
        read -r address size <<< "$range"
        capture_ram_range snapshot2 "$address" "$size" || true
    done
else
    log "Skipped RAM snapshots; set COLLECT_RAM=1 to opt in on the stock system."
fi

log "Collection finished. Review pull.log and logs/*.stderr for missing or failed items."
printf 'Collection finished: %s\nReview %s and logs/*.stderr for missing items.\n' "$OUT_DIR" "$LOG"
