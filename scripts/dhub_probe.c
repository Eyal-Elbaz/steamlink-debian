#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>

#define VPP_DHUB_BASE 0xF7F50000
#define VPP_DHUB_SIZE 0x00010000
#define AG_DHUB_BASE  0xF7D10000
#define AG_DHUB_SIZE  0x00010000

static void __iomem *vpp_dhub, *ag_dhub;

static int __init dhub_probe_init(void)
{
    vpp_dhub = ioremap(VPP_DHUB_BASE, VPP_DHUB_SIZE);
    ag_dhub = ioremap(AG_DHUB_BASE, AG_DHUB_SIZE);
    if (!vpp_dhub || !ag_dhub) {
        pr_err("dhub_probe: ioremap failed\n");
        return -ENOMEM;
    }

    pr_info("dhub_probe: VPP dHub ch0 MEM=0x%08x DESC=0x%08x START=0x%08x\n",
            readl(vpp_dhub + 0x0D00), readl(vpp_dhub + 0x0D04),
            readl(vpp_dhub + 0x0D08));
    pr_info("dhub_probe: VPP dHub BUSY=0x%08x PENDING=0x%08x\n",
            readl(vpp_dhub + 0x0C00), readl(vpp_dhub + 0x0C04));
    pr_info("dhub_probe: AG dHub ch9 MEM=0x%08x DESC=0x%08x START=0x%08x\n",
            readl(ag_dhub + 0x0E20), readl(ag_dhub + 0x0E24),
            readl(ag_dhub + 0x0E28));
    pr_info("dhub_probe: AG dHub 1D_BUSY=0x%08x 2D_BUSY=0x%08x CH_ST[9]=0x%08x\n",
            readl(ag_dhub + 0x0C00), readl(ag_dhub + 0x0F00),
            readl(ag_dhub + 0x0F64));

    /* Also read AG dHub TCM at 0xF7D04000 */
    void __iomem *tcm = ioremap(0xF7D00000, 0x00010000);
    if (tcm) {
        pr_info("dhub_probe: TCM[0]=0x%08x TCM[1]=0x%08x TCM[2]=0x%08x TCM[3]=0x%08x\n",
                readl(tcm + 0x4000), readl(tcm + 0x4004),
                readl(tcm + 0x4008), readl(tcm + 0x400C));
        iounmap(tcm);
    }

    return 0;
}

static void __exit dhub_probe_exit(void)
{
    if (vpp_dhub) iounmap(vpp_dhub);
    if (ag_dhub) iounmap(ag_dhub);
    pr_info("dhub_probe: unloaded\n");
}

module_init(dhub_probe_init);
module_exit(dhub_probe_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("dHub probe for Steam Link");
MODULE_AUTHOR("debug");
