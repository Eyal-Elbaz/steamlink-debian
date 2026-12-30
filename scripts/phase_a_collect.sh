#!/usr/bin/env bash

set -euo pipefail
umask 077

usage() {
    printf 'Usage: %s <stock-device-ip>\n' "${0##*/}" >&2
    printf 'Optional: SSH_USER=root\n' >&2
}

if [[ $# -ne 1 || ! $1 =~ ^[0-9A-Fa-f:.]+$ ]]; then
    usage
    exit 2
fi

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd)
DEVICE_IP=$1
SSH_USER=${SSH_USER:-root}
READER="$REPO_ROOT/rootfs/steamlink/factory_test/read_regs"

if [[ ! $SSH_USER =~ ^[A-Za-z_][A-Za-z0-9._-]*$ ]]; then
    printf 'Invalid SSH_USER: use a simple login name.\n' >&2
    exit 2
fi
REMOTE="${SSH_USER}@${DEVICE_IP}"

if [[ ! -x $READER ]]; then
    printf 'Static reader is missing or not executable: %s\n' "$READER" >&2
    exit 1
fi
if ! command -v timeout >/dev/null 2>&1; then
    printf 'Host timeout command is required.\n' >&2
    exit 1
fi
if ! git -C "$REPO_ROOT" check-ignore -q stock_firmware; then
    printf 'Refusing to save capture: stock_firmware/ is not git-ignored.\n' >&2
    exit 1
fi

STAMP=$(date -u +%Y%m%dT%H%M%SZ)-$$
OUT_DIR="$REPO_ROOT/stock_firmware/phaseA-${STAMP}-${DEVICE_IP//:/_}"
REMOTE_READER="/tmp/steamlink-read_regs-$$"
CONTROL_DIR=$(mktemp -d "${TMPDIR:-/tmp}/steamlink-phase-a.XXXXXX")
CONTROL_SOCKET="$CONTROL_DIR/control"
SSH_OPTS=(
    -o PreferredAuthentications=publickey,keyboard-interactive,password
    -o ControlMaster=auto
    -o ControlPersist=5m
    -o "ControlPath=$CONTROL_SOCKET"
    -o ConnectTimeout=10
    -o ServerAliveInterval=15
    -o ServerAliveCountMax=2
)

cleanup() {
    ssh "${SSH_OPTS[@]}" -O exit "$REMOTE" >/dev/null 2>&1 || true
    rm -f -- "$CONTROL_SOCKET"
    rmdir -- "$CONTROL_DIR" 2>/dev/null || true
}
trap cleanup EXIT

mkdir -p "$OUT_DIR"/{ram,registers,logs}
LOG="$OUT_DIR/phase_a.log"
log() {
    printf '%s\t%s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$LOG"
}

PRECHECK_COMMAND='uname -a; cat /proc/version; awk '\''($2 == "/" || $2 == "/tmp" || index("/tmp", $2 "/") == 1) && length($2) > best { best=length($2); type=$3; options=$4; mountpoint=$2 } END { if (!best) { print "No mount covers /tmp"; exit 1 } printf "/tmp filesystem: %s (mount %s, %s)\n", type, mountpoint, options; if (type != "tmpfs" && type != "ramfs") exit 1 }'\'' /proc/mounts'
if ! timeout 20 ssh -T "${SSH_OPTS[@]}" "$REMOTE" "$PRECHECK_COMMAND" \
    > "$OUT_DIR/stock-version.txt" 2> "$OUT_DIR/logs/preflight.stderr"; then
    log "FAILED stock kernel or /tmp tmpfs/ramfs preflight; see stock-version.txt and logs/preflight.stderr"
    exit 1
fi
if ! grep -q '3\.8' "$OUT_DIR/stock-version.txt"; then
    log "Refusing reads: target does not identify as the expected stock Linux 3.8 system"
    exit 1
fi
if ! grep -Eq '^/tmp filesystem: (tmpfs|ramfs) ' "$OUT_DIR/stock-version.txt"; then
    log "Refusing reader copy: /tmp is not tmpfs or ramfs"
    exit 1
fi
log "Confirmed stock kernel; capture directory: $OUT_DIR"

printf '\nPhase A device actions (after stock-kernel and /tmp tmpfs checks):\n'
printf '  scp -p %s %s:%s\n' "$READER" "$REMOTE" "$REMOTE_READER"
for address_size in "0x12032000 2073600" "0x1222C400 2073600" "0x1E250000 2097152"; do
    read -r address size <<< "$address_size"
    printf '  %s --dump %s %s  # %s raw bytes\n' "$REMOTE_READER" "$address" "$size" "$size"
done
printf '  repeat the three dump commands above for snapshot2 after sleep 5; reader timeout is 30 seconds per call\n'
printf '  %s 0xF7F50D00 3 2000  # DHUB, 12 output bytes\n' "$REMOTE_READER"
printf '  %s 0xF7F70414 4 2000  # FE, 16 output bytes\n' "$REMOTE_READER"
printf '  %s 0xF7F72C04 6 2000  # DMX, 24 output bytes\n' "$REMOTE_READER"
printf '  Expected RAM output: 12488704 bytes (about 12.5 MB / 11.9 MiB), plus register text.\n\n'

if ! timeout 20 scp "${SSH_OPTS[@]}" -p "$READER" "$REMOTE:$REMOTE_READER" \
    2> "$OUT_DIR/logs/scp-reader.stderr"; then
    log "FAILED to copy the static reader to $REMOTE_READER"
    exit 1
fi
if ! timeout 20 ssh -T "${SSH_OPTS[@]}" "$REMOTE" "test -x '$REMOTE_READER'"; then
    log "FAILED reader executable preflight"
    exit 1
fi
log "Copied static reader to $REMOTE_READER on tmpfs/ramfs; RAM reads are bounded by 45-second host SSH timeouts"

read_ram() {
    local sample=$1
    local address=$2
    local size=$3
    local output="$OUT_DIR/ram/${sample}-${address}.raw"
    local error_file="$OUT_DIR/logs/${sample}-${address}.stderr"
    local actual_size

    log "Reading RAM $sample $address ($size bytes)"
    if ! timeout 45 ssh -T "${SSH_OPTS[@]}" "$REMOTE" \
        "$REMOTE_READER --dump $address $size" \
        > "$output" 2> "$error_file"; then
        log "FAILED RAM read $sample $address (see ${error_file#"$REPO_ROOT"/})"
        return 1
    fi
    actual_size=$(wc -c < "$output")
    if (( actual_size != size )); then
        log "FAILED RAM size check $sample $address: expected $size, got $actual_size"
        return 1
    fi
}

read_registers() {
    local name=$1
    local address=$2
    local words=$3
    local output="$OUT_DIR/registers/${name}.txt"
    local error_file="$OUT_DIR/logs/${name}.stderr"

    log "Reading register range $name at $address ($words words)"
    if ! timeout 20 ssh -T "${SSH_OPTS[@]}" "$REMOTE" \
        "$REMOTE_READER $address $words 2000" \
        > "$output" 2> "$error_file"; then
        log "FAILED register read $name (see ${error_file#"$REPO_ROOT"/})"
        return 1
    fi
}

RAM_ERRORS=0
REGISTER_ERRORS=0

for sample in snapshot1 snapshot2; do
    if [[ $sample == snapshot2 ]]; then
        sleep 5
    fi
    read_ram "$sample" 0x12032000 2073600 || RAM_ERRORS=$((RAM_ERRORS + 1))
    read_ram "$sample" 0x1222C400 2073600 || RAM_ERRORS=$((RAM_ERRORS + 1))
    read_ram "$sample" 0x1E250000 2097152 || RAM_ERRORS=$((RAM_ERRORS + 1))
done

read_registers DHUB 0xF7F50D00 3 || REGISTER_ERRORS=$((REGISTER_ERRORS + 1))
read_registers FE 0xF7F70414 4 || REGISTER_ERRORS=$((REGISTER_ERRORS + 1))
read_registers DMX 0xF7F72C04 6 || REGISTER_ERRORS=$((REGISTER_ERRORS + 1))

log "Phase A attempts finished: RAM failures=$RAM_ERRORS register failures=$REGISTER_ERRORS"
printf 'Capture saved to %s\n' "$OUT_DIR"
if (( RAM_ERRORS != 0 || REGISTER_ERRORS != 0 )); then
    exit 1
fi
