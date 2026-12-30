#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/delay.h>

#define VPP_BASE  0xF7F60000
#define VPP_SIZE  0x00020000

static void __iomem *vpp;

static int __init fastlogo_port_init(void)
{
    u32 ctrl, r5;

    vpp = ioremap(VPP_BASE, VPP_SIZE);
    if (!vpp) return -ENOMEM;

    pr_info("fastlogo_port: PRE  HDMI_ctrl=0x%08x HDMI_sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* BE_HDMIPHY_EnableTmds sequence (from disassembly at 0x81148-0x811d4): */
    ctrl = readl(vpp + 0x100C0);
    pr_info("fastlogo_port: current HDMI_ctrl=0x%08x\n", ctrl);

    /* Step 1: clear bits 2-5 */
    ctrl = ctrl & ~0x3c;
    iowrite32(ctrl, vpp + 0x100C0);
    msleep(10);
    pr_info("fastlogo_port: step1 (ctrl & ~0x3c) = 0x%08x, sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Step 2: read back, clear bit 1, force bit 1 set */
    r5 = readl(vpp + 0x100C0) & ~2;
    iowrite32(r5 | 2, vpp + 0x100C0);
    msleep(10);
    pr_info("fastlogo_port: step2 (r5|2) = 0x%08x, sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Step 3: write r5 (bit 1 cleared) */
    iowrite32(r5, vpp + 0x100C0);
    msleep(10);
    pr_info("fastlogo_port: step3 (r5) = 0x%08x, sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Also try BE_HDMIPHY_SetDAMP (0x492) and SetEAMP (0x249) values */
    /* These are called with specific values; try writing them to nearby registers */
    /* Actually, they're likely PHY registers at a different base. Skip for now. */

    pr_info("fastlogo_port: done (HDMI PHY enable sequence)\n");
    return 0;
}

static void __exit fastlogo_port_exit(void)
{
    if (vpp) iounmap(vpp);
    pr_info("fastlogo_port: unloaded\n");
}

module_init(fastlogo_port_init);
module_exit(fastlogo_port_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("HDMI PHY enable for Steam Link");
MODULE_AUTHOR("debug");
