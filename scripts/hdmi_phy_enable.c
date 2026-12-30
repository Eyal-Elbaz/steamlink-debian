#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/delay.h>

#define VPP_BASE  0xF7F60000
#define VPP_SIZE  0x00020000

static void __iomem *vpp;

static int __init hdmi_phy_enable_init(void)
{
    u32 ctrl, r5;

    vpp = ioremap(VPP_BASE, VPP_SIZE);
    if (!vpp) return -ENOMEM;

    pr_info("hdmi_phy_enable: PRE  HDMI_ctrl=0x%08x HDMI_sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* BE_HDMIPHY_EnableTmds sequence (enable=1, from disassembly 0x81148-0x811d4): */
    ctrl = readl(vpp + 0x100C0);
    pr_info("hdmi_phy_enable: current ctrl=0x%08x\n", ctrl);

    /* Step 1: clear bits 2-5 */
    ctrl = ctrl & ~0x3c;
    iowrite32(ctrl, vpp + 0x100C0);
    msleep(10);
    pr_info("hdmi_phy_enable: step1 (ctrl & ~0x3c) = 0x%08x, sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Step 2: read back, clear bit 1, force bit 1 set */
    r5 = readl(vpp + 0x100C0) & ~2;
    iowrite32(r5 | 2, vpp + 0x100C0);
    msleep(10);
    pr_info("hdmi_phy_enable: step2 (r5|2) = 0x%08x, sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Step 3: write r5 (bit 1 cleared) */
    iowrite32(r5, vpp + 0x100C0);
    msleep(10);
    pr_info("hdmi_phy_enable: step3 (r5) = 0x%08x, sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Step 4: BE_HDMIPHY_SetDAMP (0x492) - set bits 19-26 */
    ctrl = readl(vpp + 0x100C0);
    ctrl = ctrl & ~0x7f000000 & ~0x00f80000;  /* clear bits 19-30 */
    ctrl = ctrl | ((0x492 & 0x1ff) << 19);     /* set DAMP bits */
    iowrite32(ctrl, vpp + 0x100C0);
    msleep(10);
    pr_info("hdmi_phy_enable: step4 (DAMP 0x492) = 0x%08x, sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Step 5: BE_HDMIPHY_SetEAMP (0x249) - set bits 0-11 of HDMI_ctrl+4 */
    uint32_t ctrl4 = readl(vpp + 0x100C4);
    ctrl4 = (ctrl4 & ~0xff0 & ~0x0f) | (0x249 & 0xfff);
    iowrite32(ctrl4, vpp + 0x100C4);
    msleep(10);
    pr_info("hdmi_phy_enable: step5 (EAMP 0x249) ctrl+4=0x%08x, sts=0x%08x\n",
            readl(vpp + 0x100C4), readl(vpp + 0x100D0));

    pr_info("hdmi_phy_enable: done\n");
    return 0;
}

static void __exit hdmi_phy_enable_exit(void)
{
    if (vpp) iounmap(vpp);
    pr_info("hdmi_phy_enable: unloaded\n");
}

module_init(hdmi_phy_enable_init);
module_exit(hdmi_phy_enable_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("HDMI PHY enable for Steam Link");
MODULE_AUTHOR("debug");
