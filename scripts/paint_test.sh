#!/bin/sh
# paint_test.sh - run ON the stock device (ARM/ash).
#
# Extends pause_test.sh: stop PE_Single_CPU, re-read the queue to vote the
# active buffer, paint a marker into it, hold, restore, resume.
#
# Usage (on device):
#   nohup sh /tmp/paint_test.sh > /tmp/paint_test.log 2>&1 &
#
# Env:
#   READER    path to read_regs  (default: next to script, else /tmp)
#   PAINTER   path to paint_buf  (default: next to script, else /tmp)
#   OUT       sample log (default: /tmp/paint_sample.txt)
#   BACKUP    backup file (default: /tmp/paint_backup.bin)

set -u

SELF_DIR=$(dirname "$0")
case "$SELF_DIR" in ""|".") SELF_DIR=/tmp ;; esac
READER=${READER:-$SELF_DIR/read_regs}
[ -x "$READER" ] || READER=/tmp/read_regs
PAINTER=${PAINTER:-$SELF_DIR/paint_buf}
[ -x "$PAINTER" ] || PAINTER=/tmp/paint_buf
OUT=${OUT:-/tmp/paint_sample.txt}
BACKUP=${BACKUP:-/tmp/paint_backup.bin}

BUF_SIZE=3686400

uptime_now() { read -r u _ < /proc/uptime; printf '%s' "$u"; }

# --- resolve exactly one PE_Single_CPU PID -----------------------------------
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
    echo "Expected exactly one PE_Single_CPU PID, found $COUNT; aborting." > "$OUT"
    exit 1
fi
CMDLINE=$(tr '\0' ' ' < /proc/$PE_PID/cmdline 2>/dev/null)
case "$CMDLINE" in *sshd*|*init*|*watchdog*)
    echo "REFUSING to stop protected pid $PE_PID" >> "$OUT"; exit 1 ;; esac
if [ ! -x "$READER" ] || [ ! -x "$PAINTER" ]; then
    echo "missing reader or painter" >> "$OUT"; exit 1
fi

PAINTED=0
ACTIVE_BUF=""

restore_and_cont() {
    if [ "$PAINTED" = "1" ] && [ -n "$ACTIVE_BUF" ]; then
        "$PAINTER" "$ACTIVE_BUF" restore "$BACKUP" >> "$OUT" 2>&1 || true
        PAINTED=0
    fi
    kill -CONT "$PE_PID" 2>/dev/null || true
}
trap restore_and_cont 0 2 15 1

# --- stop ---------------------------------------------------------------------
STOP_UPTIME=$(uptime_now)
echo "PE_Single_CPU PID=$PE_PID" > "$OUT"
echo "STOP uptime=$STOP_UPTIME" >> "$OUT"
kill -STOP "$PE_PID" 2>/dev/null && echo "stopped $PE_PID" >> "$OUT"

# --- re-read queue and vote (DESC 0x00010028 only) ---------------------------
QUEUE=/tmp/queue_snap.txt
"$READER" 0xF7D04000 8 2000 > "$QUEUE" 2>/dev/null
v1=$(sed -n '1p' "$QUEUE" | awk '{print $2}')
v2=$(sed -n '2p' "$QUEUE" | awk '{print $2}')
v3=$(sed -n '3p' "$QUEUE" | awk '{print $2}')
v4=$(sed -n '4p' "$QUEUE" | awk '{print $2}')
v5=$(sed -n '5p' "$QUEUE" | awk '{print $2}')
v6=$(sed -n '6p' "$QUEUE" | awk '{print $2}')
v7=$(sed -n '7p' "$QUEUE" | awk '{print $2}')
v8=$(sed -n '8p' "$QUEUE" | awk '{print $2}')

# decimal buffer bases (ash [ ] does not parse hex)
B1=321138048   # 0x13242D80
B2=324824448   # 0x135C6D80
B3=328510848   # 0x1394AD80
B4=338516800   # 0x142D5B40

best_buf=""; best_n=0
for buf in $B1 $B2 $B3 $B4; do
    lo=$buf; hi=$((buf + BUF_SIZE))
    n=0
    if [ "$v2" = "0x00010028" ]; then m=$((v1)); [ $m -ge $lo ] && [ $m -lt $hi ] && n=$((n+1)); fi
    if [ "$v4" = "0x00010028" ]; then m=$((v3)); [ $m -ge $lo ] && [ $m -lt $hi ] && n=$((n+1)); fi
    if [ "$v6" = "0x00010028" ]; then m=$((v5)); [ $m -ge $lo ] && [ $m -lt $hi ] && n=$((n+1)); fi
    if [ "$v8" = "0x00010028" ]; then m=$((v7)); [ $m -ge $lo ] && [ $m -lt $hi ] && n=$((n+1)); fi
    echo "vote buf=$(printf '0x%x' $buf) hits=$n" >> "$OUT"
    if [ "$n" -gt "$best_n" ]; then best_n=$n; best_buf=$buf; fi
done
ACTIVE_BUF=$best_buf
echo "ACTIVE_BUF=$(printf '0x%x' $ACTIVE_BUF) (hits=$best_n)" >> "$OUT"

# --- paint -------------------------------------------------------------------
echo "PAINT uptime=$(uptime_now)" >> "$OUT"
"$PAINTER" "$ACTIVE_BUF" paint "$BACKUP" >> "$OUT" 2>&1
PAINTED=1

# --- hold 10 s ---------------------------------------------------------------
STOP_UPTIME=$(uptime_now)  # reuse as paint time reference
PAINT_TIME=$(uptime_now)
while :; do
    NOW_UPTIME=$(uptime_now)
    ELAPSED=$(awk -v s="$PAINT_TIME" -v n="$NOW_UPTIME" 'BEGIN{printf "%.3f", n-s}')
    DONE=$(awk -v e="$ELAPSED" 'BEGIN{print (e>=10)?1:0}')
    [ "$DONE" = "1" ] && break
    sleep 1
done
echo "HELD 10s" >> "$OUT"

# --- restore -----------------------------------------------------------------
echo "RESTORE uptime=$(uptime_now)" >> "$OUT"
"$PAINTER" "$ACTIVE_BUF" restore "$BACKUP" >> "$OUT" 2>&1
PAINTED=0

# --- resume ------------------------------------------------------------------
CONT_UPTIME=$(uptime_now)
echo "CONT uptime=$CONT_UPTIME" >> "$OUT"
kill -CONT "$PE_PID" 2>/dev/null || true
trap - 0 2 15 1
echo "RESUMED" >> "$OUT"