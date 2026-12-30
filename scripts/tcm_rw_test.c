#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/delay.h>

static int __init tcm_rw_test_init(void)
{
    void __iomem *tcm = ioremap(0xF7D00000, 0x00010000);
    if (!tcm) { pr_err("ioremap failed\n"); return -ENOMEM; }

    void __iomem *q = tcm + 0x4000; /* cmdQ base */
    pr_info("tcm_rw_test: PRE  q[0]=0x%08x q[1]=0x%08x\n", readl(q), readl(q+4));

    /* Write a known value */
    iowrite32(0xDEADBEEF, q);
    msleep(10);
    pr_info("tcm_rw_test: after write 0xDEADBEEF, q[0]=0x%08x\n", readl(q));

    /* Write to all 4 descriptors */
    iowrite32(0x13000000, q + 0);  /* desc0 MEM */
    iowrite32(0x00010028, q + 4);  /* desc0 DESC */
    iowrite32(0x13001400, q + 8);  /* desc1 MEM */
    iowrite32(0x00010028, q + 12); /* desc1 DESC */
    msleep(10);
    pr_info("tcm_rw_test: after write, q[0]=0x%08x q[1]=0x%08x q[2]=0x%08x q[3]=0x%08x\n",
            readl(q), readl(q+4), readl(q+8), readl(q+12));

    /* Write white to the framebuffer */
    void __iomem *fb = ioremap(0x13000000, 1280*720*4);
    if (fb) {
        for (int i = 0; i < 1280*720; i++) iowrite32(0xFFFFFFFF, fb + i*4);
        pr_info("tcm_rw_test: wrote white to 0x13000000\n");
        iounmap(fb);
    }

    iounmap(tcm);
    pr_info("tcm_rw_test: done\n");
    return 0;
}

static void __exit tcm_rw_test_exit(void) { pr_info("tcm_rw_test: unloaded\n"); }
module_init(tcm_rw_test_init);
module_exit(tcm_rw_test_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("TCM read/write test");
MODULE_AUTHOR("debug");
