# Mini display driver (plan, no code yet)

Goal: a mainline platform driver that brings up HDMI using the Marvell VPP/CPCB
path, modelled on the stock fastlogo kernel module. It would register a
`simple-framebuffer` (or fbdev) so fbcon works, using a reserved framebuffer.

## Reference: stock fastlogo

Source: `steamlink-sdk/kernel/arch/arm/mach-berlin/modules/fastlogo/`

- `fastlogo_driver.c:351-353`: inits **both** VPP dHub (`VPP_DHUB_BASE`) and AG dHub
  (`AG_DHUB_BASE`) via `DhubInitialization`.
- `fastlogo_driver.c:355-358`: `MV_THINVPP_Create/Reset/Config`.
- `fastlogo_driver.c:360`: `MV_THINVPP_SetCPCBOutputResolution(CPCB_1, RES_525P5994, 8-bit)`
  — 720x480 @ 59.94 Hz.
- `fastlogo_driver.c:362-369`: uses **MAIN plane**, 720x480, window at (0,0).
- `fastlogo_driver.c:371-376`: requests IRQ `IRQ_DHUBINTRAVIO0` (VPP dHub interrupt).
- `fastlogo_driver.c:385-388`: clears VPP dHub semaphore, enables CPCB ISR.
- `bcm_cmds.h`: BCM register-write sequence programs VPP registers including
  plane size/stride/format (`0xf7f70414/18/1c`) and CPCB FLD/LSIZE.
- `logo_frame_dma_cmd` (`bcm_cmds.h:532-537`): VPP dHub cmd2D (channel 0, MV_R):
  MEM=shm_phys, DESC=stride 0x05a0 (1440 words) / numLine 0x21e (~542), START=1.
  selfLoop on channel 0 (VPP_config `avio_dhub_drv.c:106`) replays it → one command
  covers a whole 720x480 frame and loops.
- Assumptions: VPP clocks available (clk_ignore_unused or stock left them on);
  display hardware configurable by the driver itself (it sets CPCB resolution).
  Memory: SHM pool or kmalloc for the logo buffer.

## Resources needed (mainline)

- **VPP registers:** base 0xF7F60000, size 0x20000 (MEMMAP_VPP_DHUB_REG_BASE +
  RA; `pe_memmap.h:34-36`). ioremap.
- **VPP dHub:** base 0xF7F50000 (MEMMAP_VPP_DHUB_REG_BASE 0xF7F40000 + 0x10000).
- **TCM (HBO SRAM):** 0xF7F50000? No — VPP TCM = MEMMAP_VPP_DHUB_REG_BASE +
  RA_vppDhub_tcm0 (0) = 0xF7F40000 (64 KiB). Registers at +0x10000.
- **AG dHub (if IG plane):** registers 0xF7D10000, TCM 0xF7D00000 (64 KiB).
- **Clocks:** refclk 25 MHz, chip_clk, VPP clock gate (need clock driver or
  clk_ignore_unused).
- **IRQ:** IRQ_DHUBINTRAVIO0 (platform IRQ for VPP dHub).

## Reserved framebuffer

- Reserve a `no-map` region in DT for the scanout buffer (e.g. 0x1394AD80..+0x384000
  or a chosen stable address). Mainline must not allocate over it.
- For a static test, pick one buffer; for production, allocate from CMA/SHM.

## Plane choice

- **MAIN (720x480):** simpler, matches fastlogo's CPCB 525P5994 mode, less memory
  (345600 px). Proven path. Downside: not the native 1280x720 UI.
- **IG (1280x720):** matches the stock UI resolution but requires the AG dHub GFX_R
  channel (untested in mainline) and a 1280-wide CPCB mode (unverified clock/timing).
  Larger buffer (3.6 MB).

Recommend: start with MAIN (720x480) as Phase 2 (prove the pipeline), then IG.

## What it needs from stock to survive kexec

- VPP/CPCB/HDMI clocks left enabled (clk_ignore_unused or proper clock driver).
- HDMI TX not powered off by stock shutdown hooks.
- The framebuffer memory reserved (no-map) so mainline doesn't clobber it.
- The VPP registers reprogrammed by the driver (fastlogo does this itself).

## simple-framebuffer registration for fbcon

- Register a `simple-framebuffer` platform device (or DT node) pointing at the
  reserved buffer: width, height, stride, format (a8r8g8b8), reg = <phys size>.
- Requires CONFIG_FB_SIMPLE, CONFIG_FRAMEBUFFER_CONSOLE, CONFIG_VT,
  CONFIG_VT_CONSOLE, CONFIG_FONTS, CONFIG_FONT_8x8 (already in phase1-simplefb.config).
- fbcon then renders the console on top of the framebuffer.

## Milestones and decision gates

- **M0 — Capture fastlogo state (read-only):** dump VPP/dHub/TCM registers and the
  logo buffer on stock; confirm plane, CPCB mode, and dHub channel config.
  Gate: evidence captured; no mainline change yet.
- **M1 — Replay fastlogo in mainline:** port the fastlogo module to mainline as a
  module (VPP MAIN plane, 720x480, 525P5994). Register simplefb. Test whether the
  boot logo appears after kexec.
  Gate: logo visible on screen → proceed to M2; else debug clocks/VPP state.
- **M2 — Late-kexec survival:** run the late-kexec test (B1 kernel + DTB) to confirm
  the display survives kexec with clk_ignore_unused. Confirm /sys/class/graphics/fb0.
  Gate: framebuffer present after kexec → proceed to M3.
- **M3 — Console:** enable fbcon on the simplefb; verify a shell prompt on screen.
  Gate: interactive console usable → Phase 2 complete.

## HDMI TX init: reverse engineering status

`MV_VPPOBJ_SetHDMIEnable` is in `libDrivers.so` at `0x4a454`. It uses a command
queue (make_cmd + cmdq_push/commit) with runtime-computed register addresses.
The value 0x4927cc00 (VPP_HDMI_ctrl) is not stored as a literal — it's computed.
Static analysis (objdump, nm, strings) cannot extract the init sequence.
Full disassembly saved to `docs/hdmi_setenable_disasm.txt`.

**UNVERIFIED:** HDMI TX init sequence. Needs either strace on stock ampservice
(not available) or full reverse engineering of make_cmd's data tables.

## What's in the SDK vs. what's missing

| Component | In SDK? | Status |
|---|---|---|
| VPP register definitions | Yes (vpp.h) | Documented |
| CPCB timing (fastlogo) | Yes (THINVPP) | Component output only |
| AG dHub channel config | Yes (avio_dhub_drv.c) | Init-time only |
| HDMI TX init sequence | **No** | Proprietary ampservice |
| VPP_HDMI_ctrl bit meanings | **No** | Not documented |
## Unknowns
- Whether stock's kexec path tears down VPP/HDMI clocks or display state.
- CPCB timing for 1280x720 (clock, sync polarities) — only 525P5994/480p is
  documented in the SDK.
- HDMI TX init sequence (VPP_HDMI_ctrl bits) — not documented in the SDK headers.
- AG dHub GFX_R runtime behaviour (only configured in init arrays; command writes
  are in userspace, not in the SDK).
- Whether the VPP LDR_IG start=1 is an enable bit or an address index.
- Stride of the stock shell buffers (5120 assumed; queue line 0 at base+0x80
  suggests an offset, unverified).
- 0x000001d0 command kind (unseen in live captures).

## Plan (no code yet)

Phase 2a: port fastlogo to mainline as a module — VPP MAIN plane, 720x480,
525P5994, using stock's leftover clocks (clk_ignore_unused). Register simplefb.
Test: does the boot logo appear on screen after kexec?

Phase 2b: if 2a works, switch to IG plane 1280x720, find CPCB timing, test
simplefb at the higher resolution.

Phase 2c: replace the static buffer with a real allocator and add page-flip.

## Wait for go

No device access. Awaiting explicit go.