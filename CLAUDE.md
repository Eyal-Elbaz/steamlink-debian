# CLAUDE.md

Fork of `djmuted/steamlink-debian`: runs Debian Bookworm (armv7l) on a Valve Steam Link, booted from a USB stick via `kexec` out of Valve's stock firmware.

**Current goal:** working HDMI video (then audio) on the mainline Linux 6.1+ kernel. Today HDMI output dies the moment the mainline kernel starts. SSH over LAN works and is the only way in.

## Hardware

- Device: Valve Steam Link (model 1003), Marvell Berlin BG2CD SoC, ARMv7 (Cortex-A9).
- GPU: Vivante GC1000 (etnaviv is the mainline driver; GPU work is out of scope until display works).
- Display path on the stock system: Marvell AMP stack in userspace (`ampservice`, `libPE.so`) drives the Video Post-Processor (VPP) and HDMI transmitter. Mainline has no driver for any of this.
- Stock kernel: Linux 3.8 (Marvell BSP). Mainline target: 6.1.x (`armv7l`, `berlin2cd` platform).
- Known broken on mainline: NAND, DMA controller, video/audio output, suspend/resume/halt/reboot, RTC.

## Repo layout

- `kernel/` - mainline kernel config, patches, and the Device Tree (`berlin2cd-valve-steamlink.dts`). This is where most changes go.
- `rootfs/` - Debian Bookworm rootfs build scripts (Docker + debootstrap based).
- `steamlink-sdk/` - git submodule of `ValveSoftware/steamlink-sdk` (toolchain, headers, stock userspace pieces, docs). Treat as read-only reference.
- `.github/workflows/` - CI that builds the images.
- `stock_firmware/` - (create locally, git-ignored) dumps pulled from the physical device. See below.

## Boot flow

1. Steam Link boots Valve's stock firmware (kernel 3.8), which starts and initializes the display through the AMP userspace stack.
2. Stock firmware finds the USB stick and runs a script that `kexec`s the mainline kernel + DTB + initramfs/rootfs from the stick.
3. Mainline kernel boots Debian from the USB stick. LAN comes up; HDMI is dead.

Implication: anything the stock system programmed (clocks, VPP, HDMI TX, framebuffer memory) is either still live across `kexec` or is torn down by stock shutdown hooks. Finding out which is the core of the investigation.

## Rules

### Safety (hard rules)
- Never perform writes over SSH. Device commands default to read-only; do not run register writes (`devmem` with a value, writes via `/dev/mem`, writes to `/sys`/debugfs) without showing the exact command and getting explicit approval first.
- Do not flash firmware or directly write NAND, MTD, or other flash partitions. The existing USB stock launcher `rootfs/steamlink/factory_test/run.sh` calls `fts-set steamlink.crashcounter 0`; this is an accepted exception in the stock launch flow. Preserve it unless explicitly asked otherwise. This does not authorize writes over SSH or other flash writes.
- Boot is USB-only and must stay recoverable by pulling the stick.
- Do not bake-in or commit proprietary Marvell/Valve binaries. `stock_firmware/` must be in `.gitignore`.
- Do not modify `steamlink-sdk/` contents; it is a pinned submodule.
- Never invent register addresses, clock names, or IP block layouts. Every register or bit claim must cite a file and line in the stock source, the SDK, or a dump in `stock_firmware/`. If it can't be sourced, say "unknown" and list what dump would resolve it.

### Build
- Cross-compile for `arm-linux-gnueabihf` (`ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-`). Prefer the existing Docker/CI flow over ad-hoc host toolchains.
- Build out-of-tree (`O=build/`), never in-source.
- Keep kernel changes as discrete patches under `kernel/` rather than editing a vendored tree in place.
- Validate DT changes with `dtc` (`-W no-unit_address_vs_reg` is acceptable noise) and `make dtbs` before handing anything over for hardware testing.

### Testing
- Test loop: build kernel + DTB, copy to the USB stick, boot, observe. Human does the physical boot; Claude prepares artifacts and says exactly what to copy where.
- Without working video, evidence comes from SSH: `dmesg`, `/proc/iomem`, `/sys/kernel/debug/clk/clk_summary`, `/sys/class/drm`, `/sys/class/graphics`. Ask for these after each test boot.
- Useful boot args to try during bring-up: `clk_ignore_unused`, `earlycon` if a UART is available, `loglevel=8`.
- Change one thing per test boot and record the result in `docs/hdmi-bringup-log.md` (what changed, what was observed).

### Style
- Short, direct answers. Infer intent; ask only when blocked.
- Code comments describe what the code does. No references to the conversation or to instructions.
- On multi-file work, hand over working files at safe checkpoints instead of batching everything to the end.
