# HDMI bring-up log

No mainline test boot has been run. The Phase 1 B1 DTB reserves the stock shared
memory pools and has no display node or display driver. A simple-framebuffer
test remains blocked until the stock scanout address, size, mode, stride, and
pixel format are confirmed.

| Date (UTC) | Kernel / DTB | Change | Boot arguments | Observation | Next step |
|---|---|---|---|---|---|
| — | — | Phase 1 preparation only; no device access | — | Prepared a placeholder DTS and dump collector | Collect stock-system state before filling framebuffer values |
| 2026-12-20 | Stock Linux 3.8.13-mrvl; read-only capture only | No mainline test boot | — | No `/proc/fb`, `/dev/fb0`, framebuffer sysfs, or DRM classes. `PE_Single_CPU` owns candidate SHM allocations including 2,073,600-byte blocks at `0x12032000` and `0x1222C400`, plus a 2 MiB non-cache block at `0x1E250000`; active scanout, mode, stride, and format remain unknown. Stock RAM ends at `0x11ffffff`, but SHM pools start at `0x12000000` (192 MiB) and `0x1E000000` (32 MiB), so mainline's 512 MiB memory declaration must not be boot-tested without appropriate reservations. Debugfs clocks and exported DT are unavailable. Evidence: `stock_firmware/20261220T100731Z-192.168.1.168/proc/iomem.txt`, `proc/galois-shm.txt:30–34,47–48,450`. | B1 no-driver test DTB is built; await user test |
| 2026-12-20 | Linux 6.1.115 B1 no-driver DTB | Reserved `0x12000000`–`0x1fffffff` as `no-map`; added test bootargs; no framebuffer node | `clk_ignore_unused console=tty0 loglevel=8` | `make zImage dtbs` succeeded. Decompiling the DTB confirms `reg = <0x12000000 0x0e000000>` and `no-map`; no `simple-framebuffer` node is present. `CONFIG_FB_SIMPLE`, `CONFIG_FRAMEBUFFER_CONSOLE`, `CONFIG_FONTS`, and `CONFIG_FONT_8x8` are enabled; `CONFIG_DRM` is disabled. This is build-only evidence, not a device boot. | Copy the matching `zImage` and DTB to USB only when its initramfs/rootfs match Linux 6.1.115; capture SSH evidence after the test |

## Latest stock capture

The read-only capture at `stock_firmware/20261220T105428Z-192.168.1.168/`
successfully collected the PE process maps and archived `PE_Single_CPU` plus
its mapped libraries. The process maps show `/dev/mem` mapped at physical
offset `0xf6000000` for `0x03000000` bytes; this is mapping evidence only, not a
register dump. The two 2,073,600-byte SHM allocations remain candidates, not
confirmed scanout buffers. The process-map extents for `/dev/shm_cache` and
`/dev/shm_noncache` appear opposite in size to the pools reported by
`/proc/galois_shm`; this discrepancy is unresolved.

No framebuffer/DRM interfaces, debugfs clock summary, or exported device tree
were available. `/mnt/disk`, `/boot`, and `/steamlink` were not mounted/present,
so the USB kexec launcher was not captured. Register reads were intentionally
not performed. Framebuffer address, dimensions, stride, format, and active
scanout remain unknown; no simple-framebuffer values can be filled from this
capture. See `pull.log` and `logs/*.stderr` for the expected missing-item
details.

## Test-boot evidence checklist

After a future test boot, capture these read-only SSH outputs:

```sh
uname -a
cat /proc/cmdline
dmesg
cat /proc/iomem
cat /sys/kernel/debug/clk/clk_summary
find /sys/class/drm -maxdepth 2 -type f -print -exec cat {} \;
find /sys/class/graphics -maxdepth 2 -type f -print -exec cat {} \;
```

If `clk_summary` is unavailable because debugfs is not mounted, note that rather
than mounting it as part of this test.
