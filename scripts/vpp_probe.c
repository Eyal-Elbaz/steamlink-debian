#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/platform_device.h>

#define VPP_BASE  0xF7F60000
#define VPP_SIZE  0x00020000

static void __iomem *vpp;

static int __init vpp_probe_init(void)
{
    vpp = ioremap(VPP_BASE, VPP_SIZE);
    if (!vpp) {
        pr_err("vpp_probe: ioremap failed\n");
        return -ENOMEM;
    }
    pr_info("vpp_probe: mapped VPP at %p (phys 0x%x)\n", vpp, VPP_BASE);

    /* LDR_IG: size/crop/format/start/clear at 0xF7F71000 */
    void __iomem *ldr_ig = vpp + 0x10400 + 0x0C00;
    pr_info("vpp_probe: LDR_IG size=0x%08x crop=0x%08x format=0x%08x start=0x%08x clear=0x%08x\n",
            readl(ldr_ig + 0x00), readl(ldr_ig + 0x04),
            readl(ldr_ig + 0x08), readl(ldr_ig + 0x0C),
            readl(ldr_ig + 0x10));

    /* LDR_MAIN at 0xF7F70414 */
    void __iomem *ldr_main = vpp + 0x10400 + 0x0014;
    pr_info("vpp_probe: LDR_MAIN size=0x%08x crop=0x%08x format=0x%08x start=0x%08x clear=0x%08x\n",
            readl(ldr_main + 0x00), readl(ldr_main + 0x04),
            readl(ldr_main + 0x08), readl(ldr_main + 0x0C),
            readl(ldr_main + 0x10));

    /* VPP_HDMI_ctrl at 0xF7F700C0 */
    pr_info("vpp_probe: HDMI_ctrl=0x%08x\n", readl(vpp + 0x100C0));

    /* Timing generator at 0xF7F70130 */
    pr_info("vpp_probe: TG_SIZE=0x%08x TG_HS=0x%08x TG_HB=0x%08x TG_MODE=0x%08x\n",
            readl(vpp + 0x10134), readl(vpp + 0x10138),
            readl(vpp + 0x1013C), readl(vpp + 0x10158));

    return 0;
}

static void __exit vpp_probe_exit(void)
{
    if (vpp) iounmap(vpp);
    pr_info("vpp_probe: unloaded\n");
}

module_init(vpp_probe_init);
module_exit(vpp_probe_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("VPP probe for Steam Link");
MODULE_AUTHOR("debug");
