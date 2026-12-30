# Late-kexec simple-framebuffer test (design, UNSAFE)

WARNING: This procedure is UNSAFE. Stock has a hardware watchdog (`watchdog -t 2 -T 4
/dev/watchdog`) and a crash counter (`fts-set steamlink.crashcounter 0`). Kexec can
trigger the watchdog or leave the crash counter in a bad state, bricking recovery.
Do not run on a device you cannot power-cycle. The late_kexec.sh script has been
removed.

Goal: on a running stock system, pick the buffer the VPP is currently scanning out,
then kexec into a mainline kernel that displays it via `simple-framebuffer`.

## Choosing the buffer (after a pause)

Pause PE with `scripts/pause_test.sh`, then read the TCM queue (0xF7D04000, 32 B)
5-10 times ~1 s apart. For each MEM word in the queue:

- Only commands with DESC == `0x00010028` (stride 40 words, 1 line) are small blits
  whose MEM address is a line inside a shell allocation.
- Commands with DESC == `0x000001d0` are ignored for the vote.

Vote: for each of the four shell allocations (0x13242D80, 0x135C6D80, 0x1394AD80,
0x142D5B40, each 3,686,400 B), count how many queue MEM words (from 0x00010028
commands only) fall inside it. Pick the allocation with the most hits. That buffer
is the active scanout target.

## Scanout source (unverified)

The identity of the buffer the VPP is actually scanning (address, stride, format) is
**unverified** until the paint test (Test 2) confirms it. Do not assume the voted
buffer is the live scanout until paint_buf markers are observed on screen.

The active buffer is NOT fixed to variant B. It must be re-read from the queue at
runtime (after a pause) and the matching variant chosen then. The four variants
(A/B/C/D) are build artifacts; the one used is selected by the queue vote.

The scanout buffer rotates (TCM queue at `0xF7D04000` changes MEM addresses every
frame). Choosing the DTB ahead of time risks kexecing against a buffer that is no
longer on screen. A late decision (read queue, then kexec within seconds) maximises
the chance the chosen buffer is still live.

## Manual sequence (over SSH from running stock)

1. SSH into stock (password `steamlink123`).
2. Mount the USB stick by hand if not already mounted:
   ```
   mkdir -p /mnt/disk
   mount /dev/sda1 /mnt/disk   # or the correct partition
   ```
   Confirm the kexec pieces exist:
   ```
   ls -l /mnt/disk/boot/kexec_load.ko /mnt/disk/usr/bin/kexec
   test -x /mnt/disk/usr/bin/kexec && echo "kexec OK"
   test -r /mnt/disk/boot/kexec_load.ko && echo "kexec_load.ko OK"
   ```
   Also confirm zImage, initramfs, and the chosen DTB are present under
   /mnt/disk/boot/.
3. Read the AG TCM command queue 5-10 times, ~1 s apart:
   `read_regs 0xF7D04000 8 2000` (32 B: 4 descriptors of MEM/DESC).
   Vote per "Choosing the buffer (after a pause)" to pick the active buffer.
4. Optionally verify: dump that buffer and render as 1280x720 argb8888-le to confirm
   it contains the UI.
5. Prepare the USB stick with `zImage`, initramfs, and the matching DTB.
6. kexec:
   ```
   insmod /mnt/disk/boot/kexec_load.ko
   chroot /mnt/disk /usr/bin/kexec -l /boot/zImage \
     --initrd /boot/initramfs-linux-steam.img --dtb /boot/<chosen>.dtb \
     --command-line "root=/dev/sda1 rootwait rw init=/lib/systemd/systemd \
       console=tty0 loglevel=8 clk_ignore_unused usbcore.autosuspend=-1"
   chroot /mnt/disk /usr/bin/kexec -e
   ```
7. After boot, SSH in and check `/sys/class/graphics/fb0`, `dmesg | grep -i simplefb`,
   `/sys/kernel/debug/clk/clk_summary`.

## Recovery

If kexec fails or the screen stays black: power-cycle the Steam Link (pull USB,
replug). Stock firmware reboots from NAND; the device is recoverable by removing
the stick. No persistent state is written by this test.

## DTB variants

Four candidate buffers (from galois_shm, each 3,686,400 B = 1280x720x4):

| Variant | Buffer base | Reserved range (no-map) |
|---|---|---|
| A | 0x13242D80 | 0x13242D80..0x135C6D7F |
| B | 0x135C6D80 | 0x135C6D80..0x1394AD7F |
| C | 0x1394AD80 | 0x1394AD80..0x13CCED7F |
| D | 0x142D5B40 | 0x142D5B40..0x14659B3F |

Option 1: build 4 DTBs, one per variant, each with a `simple-framebuffer` node
pointing at that buffer, plus a `reserved-memory` `no-map` entry for that range.

Option 2 (preferred, less rebuild): one base DTB with a placeholder node, patch
on the device with `fdtput`:
```
fdtput -t x <dtb> /chosen stdout-path "..."   # (if needed)
# Add reserved-memory child and simple-framebuffer node via fdtput
# or use a small fdt patch blob applied with fdtapply
```
fdtput can set properties (`width`, `height`, `stride`, `format`) but adding nodes is
awkward; a prebuilt 4-variant set is simpler and less error-prone. Recommend 4 DTBs.

## simple-framebuffer node (per variant)

Note: the queue indicates line 0 starts at buffer base + 0x80 (not offset 0).
Keep the full allocation (base..base+0x384000) reserved; point the framebuffer at
base+0x80. Stride/format remain unverified until Test 2.

```
/ {
    reserved-memory {
        #address-cells = <1>;
        #size-cells = <1>;
        ranges;
        shm-buf@<BASE> {
            reg = <<BASE> 0x00384000>;
            no-map;
        };
    };
    chosen { };
    framebuffer@<BASE+0x80> {
        compatible = "simple-framebuffer";
        reg = <<BASE+0x80> 0x00383F80>;
        width = <1280>;
        height = <720>;
        stride = <5120>;          /* 1280 * 4 (a8r8g8b8) — unverified */
        format = "a8r8g8b8";
        status = "okay";
    };
};
```

Kernel config: `CONFIG_FB_SIMPLE`, `CONFIG_FRAMEBUFFER_CONSOLE`, `CONFIG_VT`,
`CONFIG_VT_CONSOLE`, `CONFIG_FONTS`, `CONFIG_FONT_8x8` (already in
`phase1-simplefb.config`). Disable `CONFIG_DRM` (already unset).

## Risks

- Buffer rotation race: the active MEM may change between queue read and kexec;
  the chosen buffer could be overwritten mid-flight. Mitigate by reading the queue
  several times and picking the stable value, and kexecing immediately.
- Memory clobber: mainline's memory node declares 512 MiB (0x00000000..0x1FFFFFFF).
  Without a `no-map` reservation for the chosen buffer range, mainline may allocate
  over it. The reservation must be in the DTB used for kexec.
- Scanout survival: simplefb only displays if the framebuffer memory remains valid
  and the display pipeline keeps scanning. If stock's kexec path tears down VPP/HDMI
  clocks or powers off the transmitter, the screen goes black regardless of the
  buffer. `clk_ignore_unused` helps; HDMI TX / VPP state survival is unverified.
- Stride/format mismatch: if stock's actual stride differs from 5120, or pixel format
  differs from a8r8g8b8, the image is skewed or wrongly coloured. Confirmed from
  IG LDR size register (1280x720) but stride/format are hypotheses.
- Kernel config mismatch: the DTB must match the kernel actually booted (6.1.115);
  a DTB built for a different version may fail to parse.
- Partial/old frame: the chosen buffer may be mid-update (tearing) at kexec time.

## Wait for go

No device access performed by this doc. Awaiting explicit "go" to execute.