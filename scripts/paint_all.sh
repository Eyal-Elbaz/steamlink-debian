#!/bin/sh
# paint_all.sh - run ON the stock device (ARM/ash).
#
# Paints all four shell buffers with distinct colored markers, holds 10 s,
# restores all. Identifies which buffer (if any) is the live scanout.
#
# Usage (on device):
#   nohup sh /tmp/paint_all.sh > /tmp/paint_all.log 2>&1 &

set -u

SELF_DIR=$(dirname "$0")
case "$SELF_DIR" in ""|".") SELF_DIR=/tmp ;; esac
READER=${READER:-$SELF_DIR/read_regs}
PAINTER=${PAINTER:-$SELF_DIR/paint_buf}
[ -x "$PAINTER" ] || PAINTER=/tmp/paint_buf
OUT=${OUT:-/tmp/paint_all_sample.txt}

uptime_now() { read -r u _ < /proc/uptime; printf '%s' "$u"; }

# decimal buffer bases
B1=321138048; B2=324824448; B3=328510848; B4=338516800
BUF_SIZE=3686400

# --- resolve PE PID -----------------------------------------------------------
PE_PID=""; COUNT=0
for d in /proc/[0-9]*; do
    [ -r "$d/cmdline" ] || continue
    pid=${d##*/}
    cmd=$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)
    [ -n "$cmd" ] || continue
    case "$cmd" in *sshd*|*init*|*watchdog*) continue ;; esac
    case "$cmd" in *PE_Single_CPU*) PE_PID=$pid; COUNT=$((COUNT+1)) ;; esac
done
if [ "$COUNT" -ne 1 ]; then
    echo "Expected one PE_Single_CPU, found $COUNT" > "$OUT"; exit 1
fi
CMDLINE=$(tr '\0' ' ' < /proc/$PE_PID/cmdline 2>/dev/null)
case "$CMDLINE" in *sshd*|*init*|*watchdog*) echo "protected" >> "$OUT"; exit 1 ;; esac
[ -x "$PAINTER" ] || { echo "painter missing" >> "$OUT"; exit 1; }

BACKUPS="/tmp/pb_A.bin /tmp/pb_B.bin /tmp/pb_C.bin /tmp/pb_D.bin"
PAINTED=""

restore_all() {
    [ -z "$PAINTED" ] && return
    for b in $PAINTED; do
        case "$b" in
            A) "$PAINTER" $B1 restore /tmp/pb_A.bin >/dev/null 2>&1 ;;
            B) "$PAINTER" $B2 restore /tmp/pb_B.bin >/dev/null 2>&1 ;;
            C) "$PAINTER" $B3 restore /tmp/pb_C.bin >/dev/null 2>&1 ;;
            D) "$PAINTER" $B4 restore /tmp/pb_D.bin >/dev/null 2>&1 ;;
        esac
    done
    PAINTED=""
}
cont() { kill -CONT "$PE_PID" 2>/dev/null || true; }
trap 'restore_all; cont' 0 2 15 1

# --- stop ---------------------------------------------------------------------
STOP_UPTIME=$(uptime_now)
echo "PE_Single_CPU PID=$PE_PID" > "$OUT"
echo "STOP uptime=$STOP_UPTIME" >> "$OUT"
kill -STOP "$PE_PID" 2>/dev/null && echo "stopped $PE_PID" >> "$OUT"

# --- paint all four buffers with distinct markers -----------------------------
# A: red    (0xFFFF0000) bar row 100, col 640
# B: green  (0xFF00FF00) bar row 200, col 1280
# C: blue   (0xFF0000FF) bar row 300, col 1920
# D: yellow (0xFFFFFF00) bar row 400, col 2560
"$PAINTER" $B1 paint /tmp/pb_A.bin 100 640 0xFFFF0000 >> "$OUT" 2>&1 && PAINTED="$PAINTED A"
"$PAINTER" $B2 paint /tmp/pb_B.bin 200 1280 0xFF00FF00 >> "$OUT" 2>&1 && PAINTED="$PAINTED B"
"$PAINTER" $B3 paint /tmp/pb_C.bin 300 1920 0xFF0000FF >> "$OUT" 2>&1 && PAINTED="$PAINTED C"
"$PAINTER" $B4 paint /tmp/pb_D.bin 400 2560 0xFFFFFF00 >> "$OUT" 2>&1 && PAINTED="$PAINTED D"
echo "PAINTED:$PAINTED" >> "$OUT"

# --- hold 10 s ----------------------------------------------------------------
PAINT_TIME=$(uptime_now)
while :; do
    NOW_UPTIME=$(uptime_now)
    ELAPSED=$(awk -v s="$PAINT_TIME" -v n="$NOW_UPTIME" 'BEGIN{printf "%.3f", n-s}')
    DONE=$(awk -v e="$ELAPSED" 'BEGIN{print (e>=10)?1:0}')
    [ "$DONE" = "1" ] && break
    sleep 1
done
echo "HELD 10s" >> "$OUT"

# --- restore all --------------------------------------------------------------
echo "RESTORE uptime=$(uptime_now)" >> "$OUT"
restore_all
echo "RESTORED" >> "$OUT"

# --- resume ------------------------------------------------------------------
CONT_UPTIME=$(uptime_now)
echo "CONT uptime=$CONT_UPTIME" >> "$OUT"
cont
trap - 0 2 15 1
echo "RESUMED" >> "$OUT"