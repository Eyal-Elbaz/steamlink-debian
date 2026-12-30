#!/bin/sh
#
# Late kexec hand-over, adapted from steamlink-linux-revival for the Debian
# 6.1.115 USB layout (initramfs + /usr/bin/kexec inside the rootfs).
# Started in the background by run.sh from /tmp (S01config unmounts the drive
# once run.sh returns). Waits for the full Steam UI/display pipeline, captures
# HDMI amplitude, freezes the UI, tears down stock Wi-Fi/BT, extends the
# watchdog timeout, waits for BCM Q0 to drain, then kexec -e into mainline.
# On failure it restores the watchdog and resumes stock.
#
#   late-kexec.sh DEVICE   DEVICE: USB partition run.sh was started from (e.g. /dev/sda1)

DEV=$1
DISK=/mnt/disk
FACT=$DISK/steamlink/factory_test
BOOT=$DISK/boot
P=/tmp/slprobe
TLOG=/tmp/late-kexec.log
SETTLE=${SETTLE:-8}

log() { echo "[late $(cut -d' ' -f1 /proc/uptime)s] $*" >> "$TLOG"; }
r32() { "$P" --r32 "$1" | cut -d' ' -f2; }

log "waiting for the Steam UI (device $DEV)"
display=0
for i in $(seq 180); do
	if pidof PE_Single_CPU >/dev/null && pidof shell >/dev/null &&
	   [ $(( 0x$(r32 0xF7D10F00) & 0x200 )) -ne 0 ]; then
		display=1
		break
	fi
	sleep 1
done
if [ $display = 1 ]; then
	log "Steam UI is up, settling for ${SETTLE}s"
	sleep "$SETTLE"
else
	# No HDMI connected, or the UI failed: hand over anyway, without display params.
	log "Steam UI did not come up within 180 s; handing over without a display"
fi

grep -q " $DISK " /proc/mounts || mount "$DEV" "$DISK" || { log "mount $DEV failed"; exit 1; }
cat "$TLOG" >> "$FACT/late-kexec.log" 2>/dev/null
: > "$TLOG"
exec >>"$FACT/late-kexec.log" 2>&1

echo "--- late hand-over: display state"
"$P" | head -3
"$P" --r32 0xF7B50148
"$P" > "$FACT/probe-late.txt" 2>&1

CMDLINE="root=/dev/sda1 rootwait rw init=/lib/systemd/systemd console=ttyS0,115200n8 console=tty0 loglevel=8 clk_ignore_unused usbcore.autosuspend=-1 netconsole=,6666@192.168.1.242/"
HDMI_CTRL=""
if [ $display = 1 ]; then
	# The stock galois_pe reboot notifier zeroes HDMI TX amplitude (VPP
	# HDMI_ctrl) during kexec, killing the signal. Pass current values to
	# steamlink-drm, which writes them back at probe. For a built-in driver
	# these apply from the kernel cmdline; for the =m module they are
	# best-effort (also recorded in this log for a manual modprobe).
	HDMI_CTRL="0x$(r32 0xF7F700C0),0x$(r32 0xF7F700C4)"
	echo "HDMI_CTRL=$HDMI_CTRL"
	CMDLINE="$CMDLINE steamlink.handoff=late steamlink_drm.hdmi_ctrl=$HDMI_CTRL"
fi
echo "kexec cmdline: $CMDLINE"

mount -t proc proc "$DISK/proc" 2>/dev/null
mount -o rbind /sys "$DISK/sys" 2>/dev/null
mount -o rbind /dev "$DISK/dev" 2>/dev/null
insmod "$BOOT/kexec_load.ko" || echo "insmod kexec_load.ko failed (already loaded?)"

if ! chroot "$DISK" /usr/bin/kexec -l /boot/zImage \
	--dtb /boot/berlin2cd-valve-steamlink.dtb \
	--command-line "$CMDLINE"; then
	echo "kexec -l failed; staying on stock firmware"
	umount -l "$DISK/dev" "$DISK/sys" "$DISK/proc" 2>/dev/null
	exit 1
fi

# Freeze the Steam UI and the display process (PE_Single_CPU) so the picture
# stays put and nothing reacts to Wi-Fi going away below.
UI=$(pidof shell)
PE=$(pidof PE_Single_CPU)
[ -n "$UI$PE" ] && kill -STOP $UI $PE 2>/dev/null

# Stock Wi-Fi/Bluetooth leaves the SD8897 firmware running; mainline mwifiex
# then skips firmware download and times out, and btmrvl floods the log. Do
# what the stock S10wifi/S13bluetooth scripts do to recover the chip.
echo "--- stopping stock Wi-Fi/Bluetooth"
WRAP=$(pgrep -f '[w]pa_supplicant.sh|[c]onnmand.sh|[b]luetooth.sh' 2>/dev/null)
[ -n "$WRAP" ] && kill -9 $WRAP 2>/dev/null
killall -9 connmand wpa_supplicant bluetoothd bluealsa 2>/dev/null
hciconfig hci0 down 2>/dev/null
for i in mlan0 uap0 wfd0; do ifconfig $i down 2>/dev/null; done
for m in bt8xxx sd8897 8897mlan; do rmmod $m 2>/dev/null; done
/bin/wifi_reset 2>/dev/null
grep -E '^(bt8xxx|sd8897|8897mlan) ' /proc/modules && echo "warning: stock Wi-Fi/BT modules still loaded"

# The stock watchdog daemon runs the DesignWare watchdog at 0xf7e82000 with a
# 4 s timeout, and a DesignWare watchdog cannot be stopped once enabled. Kill
# the daemon without letting it close the device, set the longest timeout
# (TORR top = 15: 2^31 cycles, ~21 s) and re-kick, so the new kernel's dw_wdt
# (wdt4, enabled in the DTB and built into the kernel) has time to take over.
WDT=0xF7E82000
killall -9 watchdog 2>/dev/null
"$P" --w32 0xF7E82004 0xff 2>/dev/null
"$P" --w32 0xF7E8200C 0x76 2>/dev/null
echo "watchdog: CR $(r32 $WDT) TORR $(r32 0xF7E82004) CCVR $(r32 0xF7E82008)"

# PE_Single_CPU keeps one command list queued in BCM Q0; wait for it to run so
# the hardware does not fetch lists from memory the new kernel will reuse.
i=0
while [ $(( 0x$(r32 0xF7B50148) & 1 )) -eq 0 ] && [ $i -lt 50 ]; do
	usleep 20000 2>/dev/null || sleep 1
	i=$((i + 1))
done
echo "BCM EMP_STS after freeze: $(r32 0xF7B50148) (waited $i x 20 ms)"
echo "kexec -e"
sync
"$P" --w32 0xF7E8200C 0x76 2>/dev/null
chroot "$DISK" /usr/bin/kexec -e

echo "kexec -e returned; resuming the stock firmware"
watchdog -t 2 -T 4 /dev/watchdog 2>/dev/null
[ -n "$UI$PE" ] && kill -CONT $PE $UI 2>/dev/null
umount -l "$DISK/dev" "$DISK/sys" "$DISK/proc" 2>/dev/null
/etc/init.d/startup/S10wifi 2>/dev/null
/etc/init.d/startup/S13bluetooth.sh 2>/dev/null
/etc/init.d/wpa_supplicant.sh </dev/null >/dev/null 2>&1 &
/etc/init.d/connmand.sh </dev/null >/dev/null 2>&1 &
exit 1
