# HDMI bring-up audit

Phase 0 findings for the Steam Link mainline HDMI investigation. This is a
source/configuration audit only; no device access or register reads were done.

## Kernel and image build

- The repo has full configs for Linux `5.10.228` and `6.1.115`, not config
  fragments. The GitHub Actions workflow defaults to `5.10.228` / `v5.x` /
  Debian Bullseye; building `6.1.115` requires selecting the `v6.x` kernel
  branch. See `kernel/6.1.115.config`, `kernel/5.10.228.config`, and
  `.github/workflows/build-debian-image.yml:5-16,35-47`.
- `kernel/` contains only those two configs and `build.sh`; there are no
  project patches. The workflow downloads an unmodified kernel.org source
  tarball, copies the selected config, and calls `build.sh`. That script sets
  `ARCH=arm` and `LOCALVERSION=-steam`, sources the SDK environment, runs
  `make oldconfig`, `make`, and `make modules`, and installs modules under
  `/tmp/build-modules` (`kernel/build.sh:5-15`). The SDK environment selects
  its bundled `armv7a-cros-linux-gnueabi-` compiler rather than
  `arm-linux-gnueabihf-` (`steamlink-sdk/setenv.sh`).
- CI collects the module tree, `zImage`, `berlin2cd-valve-steamlink.dtb`, and
  final `.config` into `boot/` (`.github/workflows/build-debian-image.yml:49-63`).
  It does not explicitly call `make dtbs`. The rootfs Docker build adds those
  artifacts, creates an initramfs, and exports a rootfs tarball
  (`rootfs/Dockerfile:7-12,26-27`). Image assembly makes a 1 GiB DOS-partitioned
  image with one ext3 partition and compresses it (`rootfs/build.sh:5-9,18-37`).
- The workflow's Debian default is Bullseye, while the repository README
  describes Bookworm. Also, sourcing `steamlink-sdk/setenv.sh` writes Qt config
  and edits toolchain `.la` files in the SDK submodule; the SDK should remain
  read-only when running builds locally.

## Device Tree used by the build

The board DTS is not tracked under this repo's `kernel/`; it is supplied by the
downloaded Linux tree. The v6.1.115 source is
[`berlin2cd-valve-steamlink.dts`](https://github.com/gregkh/linux/blob/v6.1.115/arch/arm/boot/dts/berlin2cd-valve-steamlink.dts),
which includes
[`berlin2cd.dtsi`](https://github.com/gregkh/linux/blob/v6.1.115/arch/arm/boot/dts/berlin2cd.dtsi).
The BG2CD DTS does **not** include `berlin2.dtsi`; that file describes the
different BG2 variant and was not used to resolve this board. It likewise has
no display pipeline node; its tree is not part of this board's effective DT.

- **Memory:** the board DTS has one memory node at physical `0x00000000`, size
  `0x20000000` (512 MiB), lines 14-17. There is no `reserved-memory` node.
- **Chosen:** neither the board DTS nor its BG2CD include defines `chosen` or
  bootargs.
- **Clocks/control:** the include has a fixed 25 MHz `refclk` and `chip_clk`,
  a `marvell,berlin2-clk` provider nested under the chip-control MFD, and a
  reset provider. The `sysctrl` node is a system-controller MFD with pinctrl,
  not a clock provider. There is no display clock consumer.
- **Enabled nodes after board overrides:** CPU and PMU; fixed `refclk`; L2,
  SCU, GIC, global/local timers and local timer watchdog; GPIO banks 0-3 and
  their ports; APB interrupt controller; APB timers 0 and 1; chip-control,
  chip clock, SoC pinctrl and reset; PWM; APB watchdog 0; system GPIO banks and
  ports, system-controller/pinctrl and system interrupt controller. The board
  additionally enables I2C0 (with its regulator child), SDHCI0, UART0,
  USB PHY1, USB1, and Ethernet1 (including its Ethernet PHY child), and adds a
  GPIO restart node. The remaining optional MMC, Ethernet0, USB0/PHY0, I2C/SPI,
  extra watchdog/timer and UART nodes are disabled in the base include.
- **Display:** there is no HDMI transmitter, VPP/display-controller, or
  framebuffer node in this board DTS/include. No display-related compatibles
  or mode/scanout properties were found in `berlin2cd.dtsi`.
- Source line references: board memory and chosen absence can be checked at
  DTS lines 10-27; board enables at lines 37-79. In `berlin2cd.dtsi`, see the
  refclock and peripheral declarations around lines 51-58, 65-159, timers at
  300-382, chip clock/reset at 382-402, USB/PWM at 408-434, and system APB at
  436 onward.

## SDK and stock-kernel material

- The SDK identifies the stock firmware as Linux 3.8 (`steamlink-sdk/README.md:13-15`)
  and contains the corresponding 3.8.13 source, including
  `arch/arm/configs/bg2cd_penguin_mlc_defconfig`. That defconfig enables the
  vendor `CONFIG_BERLIN_PE=m` (`.../bg2cd_penguin_mlc_defconfig:282-308`).
  The source includes Berlin PE implementation under
  `kernel/arch/arm/mach-berlin/modules/pe/` and VPP/fast-logo material under
  `kernel/arch/arm/mach-berlin/modules/fastlogo/`. Its legacy DT includes
  `mrvl,berlin-pe` and `mrvl,berlin-amp` nodes
  (`kernel/arch/arm/boot/dts/berlin2cd.dtsi:326-344`). This is vendor BSP
  source, not the mainline implementation. The SDK has defconfigs, not a
  generated/running stock `.config`.
- The SDK has no dedicated Steam Link framebuffer/HDMI developer guide or
  framebuffer-control example found in its headers/examples. It does ship
  general GLES, Qt and SDL examples and APIs, which are not evidence of a
  framebuffer interface.
- The SDK rootfs contains proprietary-looking shared libraries
  `libDisplay.so`, `libPEAgent.so`, `libPEServer.so`, `libSLVideo.so.1`, and
  `libVideo.so` under `steamlink-sdk/rootfs/usr/lib/`. No file named
  `ampservice` or `libPE.so` was found by basename. These blobs were not
  analyzed or copied.
- SSH instructions are in `steamlink-sdk/README.md:71-78`: place
  `enable_ssh.txt` on FAT32 USB under `steamlink/config/system` and boot the
  device. The SDK says SSH remains enabled until factory reset; treat its
  documented default root password as sensitive and change it on-device.

## Mainline config options

The checked-in target config is a full `.config`; these options are not enabled
in either `kernel/6.1.115.config` or `kernel/5.10.228.config`:

| Option | State |
| --- | --- |
| `CONFIG_DRM` | Explicitly not set |
| `CONFIG_DRM_SIMPLEDRM` | Not enabled / absent |
| `CONFIG_FB_SIMPLE` | Not enabled / absent |
| `CONFIG_SYSFB_SIMPLEFB` | Not enabled / absent |
| `CONFIG_FRAMEBUFFER_CONSOLE` | Not enabled / absent |
| `CONFIG_COMMON_CLK_BERLIN` | Not enabled / absent |
| `CONFIG_DRM_ETNAVIV` | Not enabled / absent |

`CONFIG_DRM` is explicitly disabled at `kernel/6.1.115.config:2096` and
`kernel/5.10.228.config:1996`; the other listed symbols do not appear in
either config. The target config therefore currently has no simple framebuffer,
DRM console, Berlin common-clock driver, or etnaviv support selected.

## Open questions for the next checkpoint

- Does stock boot leave a scanned-out framebuffer in RAM at the kexec handoff?
  Its physical address, allocation size, width, height, stride, pixel format,
  and whether it is linear must come from a stock-system dump.
- Does the stock handoff/teardown sequence disable AMP, VPP, HDMI, or their
  clocks before kexec? The SDK does not identify which runtime hook runs on
  this device's USB boot path.
- Which display-related `/dev` nodes, loaded modules, firmware, and startup
  scripts are present on the actual stock device? SDK rootfs contents alone do
  not establish the running image.
- Which clock provider outputs feed the active display path, and are they
  currently represented in mainline? The DT contains a chip clock provider but
  no display consumers or display-specific clock definitions.
- The live stock kernel config, runtime clock state, memory map, and device
  register ranges remain unknown until collected from the device and supported
  by stock source. No register addresses or framebuffer values are inferred
  here.
