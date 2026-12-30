#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>

#define VPP_BASE  0xF7F60000
#define VPP_SIZE  0x00020000

static void __iomem *vpp;

static int __init tg_mode_test_init(void)
{
    vpp = ioremap(VPP_BASE, VPP_SIZE);
    if (!vpp) return -ENOMEM;

    pr_info("tg_mode_test: PRE  TG_MODE=0x%08x HDMI_ctrl=0x%08x HDMI_sts=0x%08x\n",
            readl(vpp + 0x10158), readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Only set TG_MODE=1, nothing else */
    iowrite32(0x00000001, vpp + 0x10158);
    msleep(100);

    pr_info("tg_mode_test: POST TG_MODE=0x%08x HDMI_ctrl=0x%08x HDMI_sts=0x%08x\n",
            readl(vpp + 0x10158), readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    return 0;
}

static void __exit tg_mode_test_exit(void)
{
    if (vpp) iounmap(vpp);
    pr_info("tg_mode_test: unloaded\n");
}

module_init(tg_mode_test_init);
module_exit(tg_mode_test_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("TG mode test");
MODULE_AUTHOR("debug");
