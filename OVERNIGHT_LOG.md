# Overnight work log

## 2026-12-21

### Completed
- **Docker installed** (Manjaro): docker 29.10.2, qemu-user-static, binfmt_misc registered.
- **Kernel built** in Docker (Debian Bookworm container): 6.1.115-steam, with Phase 1 SHM reservation patch + phase1-simplefb.config merged. zImage 4.7MB, DTB 10.5KB, modules in 6.1.115-steam/.
- **Rootfs Docker image built** (arm32v7/debian:bookworm-slim): SSH, DHCP (eth0+eth1), systemd, mkinitramfs, netconsole config.
- **Disk image created** (steamlink-debian.img.xz, 95MB): MBR + ext3 partition, all artifacts.
- **Image flashed** to USB stick (/dev/sdb), filesystem cleaned with e2fsck.
- **Late-kexec attempted**: insmod + kexec -l succeeded, kexec -e timed out (device rebooted). Device did not come up on network (likely initramfs/root mount failure or missing Ethernet driver). Recovered by power-cycle to stock.

### Files changed
| File | Change |
|---|---|
| `kernel/6.1.115.config` | Debug: NETCONSOLE=y, LOG_BUF_SHIFT=17, CMDLINE with netconsole |
| `rootfs/Dockerfile` | eth0+eth1 → eth0 only (corrected: board uses eth0) |
| `scripts/fastlogo_port.c` | VPP probe + bcm_cmd_0 replay + TG_MODE/CPCB enable + white pattern + readback + clock refcounting attempt |
| `scripts/fastlogo_port.ko` | Built module (22KB, ARM, 6.1.115-steam) |
| `scripts/bcm_cmds.h` | SDK BCM command tables (copied) |
| `scripts/paint_buf.c` | Static ARM buffer painter (page-aligned mmap, color/position args) |
| `scripts/paint_buf` | Built binary |
| `scripts/paint_test.sh` | Single-buffer paint test (trap-safe) |
| `scripts/paint_all.sh` | Multi-buffer paint test (distinct colors) |
| `scripts/vpp_probe.c` | VPP register probe module |
| `rootfs/steamlink/factory_test/run_probe.sh` | Expanded VPP/HDMI/CPCB capture + VPP-only mode + NEXT= breadcrumbs |
| `scripts/pull_stock_dumps.sh` | Added devmem-mappings collector |
| `docs/late-kexec-simplefb-test.md` | Offset correction (base+0x80), unsafe warning, runtime variant selection |
| `docs/mini-display-driver.md` | Milestones M0-M3, unknowns, scanout unverified |
| `docs/hdmi_setenable_disasm.txt` | Full disassembly of MV_VPPOBJ_SetHDMIEnable |
| `OVERNIGHT_LOG.md` | This file |

### Test results
- **Paint test (Test 2):** Painted all 4 shell buffers with distinct colored markers. Screen showed "small blue bars" — none of the markers appeared. Conclusion: shell buffers are NOT the live scanout.
- **fastlogo_port module:** VPP registers writable (write-readback 0x12345678→0x12345678). bcm_cmd_0 replayed. TG_MODE set to 1. White pattern at 0x90000000. Screen unchanged (green bars). HDMI_sts=0 (no sync).
- **Clock state:** VPP clock at 212.5 MHz, enable Y, count 0. clk_get("vpp") failed in module (no device node).

### HDMI TX reverse engineering: make_cmd analysis
- `make_cmd` (libDrivers.so 0x00088f2c) is trivial: `str r1,[r0],#4; lsl r2,r2,#2; mov r1,r3; b memcpy`. It stores a function pointer at cmd_buf[0], then copies params.
- The "command table" passed to make_cmd is actually a **function pointer** (e.g., VPP_SetPatternSize at 0x00051f88), not a register address table.
- The command queue is a **software** queue (cmdq_push/cmdq_commit at 0x00088f5c/0x00089090), not hardware dHub. Each entry is 48 bytes (12 words).
- MV_VPPOBJ_SetHDMIEnable calls make_cmd 4 times, each with a different function pointer loaded from GOT (runtime-resolved). The GOT entries are all zero in the unrelocated binary.
- **Conclusion:** Static analysis cannot extract the init sequence. The function pointers and their parameters are resolved at runtime via the GOT. Full reverse engineering requires runtime analysis (QEMU+gdb or LD_PRELOAD on stock).

### What's been tried
- QEMU user-mode: PE_Single_CPU crashes (needs /dev/mem). LD_PRELOAD on PE_Single_CPU fails (needs stock environment).
- GOT analysis: command table pointers are GOT entries (runtime-resolved, zero in file).
- HDMI bit scan: toggling bits 0-7 of VPP_HDMI_ctrl doesn't change HDMI_sts.
- fastlogo_port: VPP registers writable, bcm_cmd_0 replayed, TG_MODE=1, CPCB enables set. Screen unchanged (green bars). HDMI TX dead.

### HDMI TX reverse engineering: make_cmd + FE_PATGEN analysis
- `make_cmd` (0x88f2c) stores a function pointer at cmd_buf[0], then copies params. The "command table" is actually a **function pointer** (e.g., VPP_SetPatternSize), not a register address table.
- The command queue is a **software** queue (cmdq_push/cmdq_commit at 0x88f5c/0x89090), not hardware dHub. Each entry is 48 bytes (12 words).
- `FE_PATGEN_SetTiming` (0x631ac) uses `VPP_BCMBUF_Write` to program registers via BCM buffers (not direct writes).
- `MV_VPPOBJ_SetHDMIEnable` calls `make_cmd` 4 times with function pointers loaded from GOT (runtime-resolved). The GOT entries are all zero in the unrelocated binary.
- **Conclusion:** The HDMI TX init is a multi-layer abstraction: command queue → make_cmd → function pointers → BCM buffers → register writes. Extracting the actual register sequence requires runtime analysis (QEMU+gdb or strace on stock). Static analysis cannot resolve the GOT entries or the command table data.

### What's been tried (all failed to produce HDMI sync)
| Approach | Result |
|---|---|
| Replay bcm_cmd_0 (3776 words) | Registers writable, screen unchanged |
| Set TG_MODE=1, CPCB enables, VPP clock gate | No screen change |
| Toggle bits 0-7 of HDMI_ctrl (0x4927cc00) | HDMI_sts stayed 0 for all |
| Write white to 0x90000000 (plane buffer) | No visible change |
| Paint all 4 shell buffers (distinct colors) | No markers on screen |
| QEMU user-mode (got_dump) | GOT entries runtime-resolved, zero in file |
| QEMU + LD_PRELOAD (make_cmd hook) | PE_Single_CPU crashes (needs /dev/mem) |
| strace build | Too complex (ustat.h missing, timer_create issues) |

### Remaining options for HDMI
1. **QEMU + gdb**: Load libDrivers.so, set breakpoint on make_cmd, dump arguments at runtime. Requires constructing a valid VPP object.
2. **strace on stock**: Compile strace for ARM, run on ampservice. Highest-value but complex.
3. **Component output (fastlogo/CPCB)**: Port the full THINVPP init for 480p component. Only useful if monitor accepts component.
4. **Accept SSH-only**: Mainline boots, SSH works, but no display. Usable for development via SSH.

### Test results (HDMI bit scan)
- Toggled bits 0-7 of VPP_HDMI_ctrl (0x4927cc00). HDMI_sts remained 0 for all. No single low bit enables HDMI.
- VPP clock gate (VP_CLKEN_CTRL) set to 1, TG_MODE set to 1, CPCB0/CPCB1_PL_EN set to 1. No screen change.
- Conclusion: HDMI TX requires a multi-step init sequence not reproducible by single register writes.

### Commands to validate on hardware (when available)
1. `insmod /tmp/fastlogo_port.ko` → check dmesg for register readback and screen change.
2. `cat /sys/kernel/debug/clk/clk_summary | grep -i "vpp\|video"` → verify VPP clock state.
3. `MODE=vpp sh /mnt/disk/steamlink/factory_test/run_probe.sh` → capture stock VPP/HDMI registers (on stock, not mainline).
4. `python3 -c "import socket; s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.bind(('0.0.0.0',6666)); [print(s.recvfrom(4096)[0].decode('utf-8','replace'),end='') for _ in iter(int,1)]"` → netconsole listener.