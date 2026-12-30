#!/bin/sh
# pause_test.sh - run ON the stock device (ARM/ash).
#
# Pauses the single PE_Single_CPU process, samples the AG dHub queues while
# frozen, then resumes. Designed to be run detached (nohup) so SIGCONT always
# fires.
#
# Usage (on device):
#   nohup sh /tmp/pause_test.sh > /tmp/pause_test.log 2>&1 &
#
# Env:
#   READER    path to read_regs binary (default: next to this script, else /tmp)
#   OUT       output file (default: /tmp/pause_sample.txt)

set -u

SELF_DIR=$(dirname "$0")
case "$SELF_DIR" in
    ""|".") SELF_DIR=/tmp ;;
esac
READER=${READER:-$SELF_DIR/read_regs}
[ -x "$READER" ] || READER=/tmp/read_regs
OUT=${OUT:-/tmp/pause_sample.txt}

uptime_now() {
    # /proc/uptime first field, ~10 ms resolution
    read -r u _ < /proc/uptime
    printf '%s' "$u"
}

# --- resolve exactly one PE_Single_CPU PID -----------------------------------
PE_PID=""
COUNT=0
for d in /proc/[0-9]*; do
    [ -r "$d/cmdline" ] || continue
    pid=${d##*/}
    cmd=$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)
    [ -n "$cmd" ] || continue
    case "$cmd" in
        *sshd*|*init*|*watchdog*) continue ;;
    esac
    case "$cmd" in
        *PE_Single_CPU*)
            PE_PID=$pid
            COUNT=$((COUNT + 1))
            ;;
    esac
done

if [ "$COUNT" -ne 1 ]; then
    echo "Expected exactly one PE_Single_CPU PID, found $COUNT; aborting." > "$OUT"
    exit 1
fi

CMDLINE=$(tr '\0' ' ' < /proc/$PE_PID/cmdline 2>/dev/null)
WCHAN=$(cat /proc/$PE_PID/wchan 2>/dev/null)
{
    echo "PE_Single_CPU PID=$PE_PID"
    echo "cmdline=$CMDLINE"
    echo "wchan=$WCHAN"
} > "$OUT"

# --- safety: refuse protected names -----------------------------------------
case "$CMDLINE" in
    *sshd*|*init*|*watchdog*)
        echo "REFUSING to stop protected pid $PE_PID: $CMDLINE" >> "$OUT"
        exit 1
        ;;
esac

# --- ensure reader exists ------------------------------------------------------
if [ ! -x "$READER" ]; then
    echo "reader missing: $READER" >> "$OUT"
    exit 1
fi

# --- trap: always CONT on exit/signal -----------------------------------------
cont_all() {
    kill -CONT "$PE_PID" 2>/dev/null || true
}
trap cont_all 0 2 15 1

# --- stop ---------------------------------------------------------------------
STOP_UPTIME=$(uptime_now)
echo "STOP uptime=$STOP_UPTIME" >> "$OUT"
kill -STOP "$PE_PID" 2>/dev/null && echo "stopped $PE_PID" >> "$OUT"

# --- sample while stopped (10 s budget, 50 samples, shortest interval) --------
i=0
while [ $i -lt 50 ]; do
    NOW_UPTIME=$(uptime_now)
    ELAPSED=$(awk -v s="$STOP_UPTIME" -v n="$NOW_UPTIME" 'BEGIN{printf "%.3f", n-s}')
    echo "SAMPLE $i uptime=$NOW_UPTIME elapsed=${ELAPSED}" >> "$OUT"
    "$READER" 0xF7D04000 8 2000 >> "$OUT" 2>/dev/null
    "$READER" 0xF7D10F40 16 2000 >> "$OUT" 2>/dev/null
    i=$((i + 1))
done

# --- hold the freeze for the full 10 s ---------------------------------------
while :; do
    NOW_UPTIME=$(uptime_now)
    ELAPSED=$(awk -v s="$STOP_UPTIME" -v n="$NOW_UPTIME" 'BEGIN{printf "%.3f", n-s}')
    DONE=$(awk -v e="$ELAPSED" 'BEGIN{print (e>=10)?1:0}')
    [ "$DONE" = "1" ] && break
    sleep 1
done

# --- resume (unconditional) ---------------------------------------------------
CONT_UPTIME=$(uptime_now)
echo "CONT uptime=$CONT_UPTIME" >> "$OUT"
cont_all
trap - 0 2 15 1
echo "RESUMED" >> "$OUT"