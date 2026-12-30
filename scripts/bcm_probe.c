#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>

static int __init bcm_probe_init(void)
{
    void __iomem *bcm = ioremap(0xF7B50000, 0x1000);
    if (!bcm) { pr_err("ioremap failed\n"); return -ENOMEM; }

    pr_info("bcm_probe: Q0_CMD=0x%08x %08x\n", readl(bcm+0x000), readl(bcm+0x004));
    pr_info("bcm_probe: Q13_CMD=0x%08x %08x\n", readl(bcm+0x068), readl(bcm+0x06C));
    pr_info("bcm_probe: FULL_STS=0x%08x EMP_STS=0x%08x\n", readl(bcm+0x144), readl(bcm+0x148));
    pr_info("bcm_probe: Q0_CMD+8=0x%08x %08x\n", readl(bcm+0x008), readl(bcm+0x00C));

    iounmap(bcm);
    return 0;
}

static void __exit bcm_probe_exit(void) { pr_info("bcm_probe: unloaded\n"); }
module_init(bcm_probe_init);
module_exit(bcm_probe_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("BCM probe");
MODULE_AUTHOR("debug");
