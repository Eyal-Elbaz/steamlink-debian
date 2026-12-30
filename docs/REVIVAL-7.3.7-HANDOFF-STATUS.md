# Revival v7.3.7 late hand-off — status / resume notes (2026-12-30)

## What was built
- Kernel: Linux **7.3.7-steamlink** from the `steamlink-linux-revival` tree
  (`/tmp/steamlink-linux-revival`, patches `0001..0004` + its `kernel/config`),
  built with the SDK `armv7a-cros-linux-gnueabi-` toolchain.
  - `0001` DTS: `wdt4` (DesignWare watchdog @0xF7E82000), Vivante GPU node,
    reserved `valve,steamlink-ig-memory` @ **0x1fa00000 / 0x600000** (top 6 MiB).
  - `0002` etnaviv clock ungate; `0003` `steamlink-drm`; `0004` HDMI audio.
- Host build outputs (ephemeral `/tmp`): `/tmp/revival-build/linux-7.3.7` (built tree),
  `/tmp/revival-build/modout/lib/modules/7.3.7-steamlink` (stripped modules, 11 MiB).
- Deployed to the USB rootfs: `/boot/zImage` + `berlin2cd-valve-steamlink.dtb`,
  `/lib/modules/7.3.7-steamlink`, the late `run.sh`/`late-kexec.sh`,
  `steamlink-display.service` (gated on `steamlink.handoff=late`) and
  `/etc/modprobe.d/steamlink-hdmi.conf`.

## Stock-side hand-off is proven (late-kexec.log)
Stock boots S01config -> factory_test/run.sh (~5-7 s), backgrounds late-kexec,
returns so the Steam UI comes up (~22-25 s). Captured each run:
- mode 1080p60, htotal 2199, vtotal 1124; BCM `0xF7B50148` = `000ffffe` -> `000fffff` after freeze/Q0 drain.
- Watchdog: TORR `0xF7E82004` = `0x0d -> 0x0f` (~21 s), kick `0xF7E8200C = 0x76`, CR `0x09`.
- HDMI amplitude `0xF7F700C0/C4` read live before kexec.
  - Known-good / revival test-unit value (also our Dec-28 capture): **`0x5b6fcc00, 0x06666249`**.
  - Dec-30 run captured a degraded `0x4927cc00, 0x04444249`; the galois reboot notifier
    leaves the regs near `0x0007cc00 / 0x04444000` after the jump.
- `kexec -l` (Debian `/usr/bin/kexec` + stock `kexec_load.ko`, SHA256
  `b1b8a7964a06d7ebcd45170b6565f6d9e348c5fc885eba3ae7fc818f404b1956`, identical to revival's pinned blob)
  and `kexec -e` are reached with no error.

## Result of the 7.3.7 late jump (best state reached)
Mainline **7.3.7-steamlink booted after the late kexec** (SSH `debian@192.168.1.165`,
uptime ~2-4 min). Verified:
- `steamlink-display.service` active(exited); `modprobe steamlink_drm` + `snd_steamlink_hdmi` OK.
- `steamlink_drm` + `drm_dma_helper` loaded; `/dev/dri/card0` (display), `card1` + `renderD128` (etnaviv 1.4.0 GPU).
- `/dev/fb0 = steamlinkdrmfb`, 1280x720 @32 bpp, stride 5120; connector HDMI-A-1 connected+enabled;
  CRTC `enable=1 active=1`; fbcon `vtcon1 bind=1`; no DRM errors.
- HDMI audio: `steamlink-hdmi ... VPP dHub channel 7, irq 41`.
- Driver restored HDMI_CTRL from the cmdline values; direct `slprobe --w32` of the known-good
  `0x5b6fcc00/0x06666249` reads back correctly.

## OPEN / parked (the actual remaining gap)
**TV still reports "no signal"** even with connector enabled, fbcon bound, CRTC active and
HDMI amplitude written/read back. So the KMS objects + register writes are accepted but the
final VPP/BCM -> HDMI-PHY output is not re-locked/re-fed after the late hand-off.
Next levers to try (not done):
1. After amplitude write, force an HDMI PHY reset / modeset (DRM connector disable+enable,
   or the Berlin HDMI TX power/PHY sequence) rather than only writing the two CTRL words.
2. Push a full-screen frame to `/dev/fb0` + force fbcon repaint (`chvt` away/back,
   `echo 0 > /sys/class/graphics/fb0/blank`) to confirm whether scanout is live at all.
3. Compare the running 7.3.7 VPP/BCM/HDMI register dump against the stock dump in
   `stock_firmware/phaseA2-*/` and revival `docs/register-dumps/`.
4. Consider building the full revival **Arch** image verbatim (their `build-image.sh`) to remove
   the Debian-rootfs variable; the kernel/handoff/driver pieces above are already proven on our unit.

## Recovery to the known-good headless baseline
The USB `factory_test/run.sh` on the deployed stick is the LATE hook. The immediate early-kexec
script is preserved in git as `rootfs/steamlink/factory_test/run.sh` (600 B) in commit `7fea0ae`;
copy it back over the stick's `run.sh` (and restore `/boot/zImage` from `zImage.pre-aplus.bak`,
the 6.1.115 `952fc…` build) for the reliable ~1 min early kexec -> SSH `.165` + `steamlink-drm`.
