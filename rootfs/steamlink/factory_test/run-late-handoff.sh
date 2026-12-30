#!/bin/sh
# steamlink late hand-over boot hook (Debian 6.1.115 layout).
# The stock Valve firmware runs /steamlink/factory_test/run.sh from
# /etc/init.d/startup/S01config very early, when it finds this USB drive
# (mounted /mnt/disk). We background late-kexec.sh and RETURN so stock keeps
# booting into the Steam UI / display pipeline; late-kexec then freezes it and
# kexecs into mainline. Unplug the stick + power-cycle to get normal stock back;
# nothing is written to NAND.

DISK=/mnt/disk
FACT=$DISK/steamlink/factory_test
LOG=$FACT/late-boot.log

mkdir -p "$FACT" 2>/dev/null
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null)" -gt 262144 ]; then
	mv "$LOG" "$LOG.old" 2>/dev/null
fi
exec >>"$LOG" 2>&1
echo "===== late run.sh, stock uptime $(cut -d' ' -f1 /proc/uptime)s ====="

echo "Resetting crash counter"
fts-set steamlink.crashcounter 0 2>/dev/null

# Optional escape hatches (Valve/revival compatible): drop an empty
# stay_stock or stay_stock.once file in /steamlink/factory_test to skip hand-over.
if [ -f "$FACT/stay_stock" ] || [ -f "$FACT/stay_stock.once" ]; then
	[ -f "$FACT/stay_stock.once" ] && rm -f "$FACT/stay_stock.once"
	echo "stay_stock: not handing over this boot"
	exit 0
fi

# Device (partition) the drive is mounted from; S01config unmounts /mnt/disk
# once run.sh returns, and late-kexec re-mounts it after the UI is up.
DEV=$(awk -v d="$DISK" '$2 == d { print $1 }' /proc/mounts)
echo "Late hand-over: DEV=$DEV"

cp "$FACT/late-kexec.sh" "$FACT/slprobe" /tmp/ 2>>"$LOG"
chmod +x /tmp/late-kexec.sh /tmp/slprobe 2>/dev/null

sh /tmp/late-kexec.sh "$DEV" </dev/null >/dev/null 2>&1 &
exit 0
