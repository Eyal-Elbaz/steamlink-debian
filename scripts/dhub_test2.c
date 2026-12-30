#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/delay.h>

static void __iomem *tcm;
static void __iomem *ag_dhub;

static int __init dhub_test2_init(void)
{
    tcm = ioremap(0xF7D00000, 0x00010000);
    ag_dhub = ioremap(0xF7D10000, 0x00010000);
    if (!tcm || !ag_dhub) { pr_err("ioremap failed\n"); return -ENOMEM; }

    void __iomem *q = tcm + 0x4000; /* cmdQ base */
    void __iomem *ch9 = ag_dhub + 0x0E20;

    /* Save original TCM cmdQ */
    unsigned orig[8];
    for (int i = 0; i < 8; i++) orig[i] = readl(q + i*4);
    pr_info("dhub_test2: orig cmdQ: %08x %08x %08x %08x %08x %08x %08x %08x\n",
            orig[0], orig[1], orig[2], orig[3], orig[4], orig[5], orig[6], orig[7]);

    /* Read AG dHub busy bits before */
    pr_info("dhub_test2: pre  1D_BUSY=0x%08x 2D_BUSY=0x%08x CH_ST[9]=0x%08x CH9_MEM(read)=0x%08x\n",
            readl(ag_dhub + 0x0C00), readl(ag_dhub + 0x0F00),
            readl(ag_dhub + 0x0F64), readl(ch9 + 0x00));

    /* Write white to 0x13000000 */
    void __iomem *fb = ioremap(0x13000000, 1280*720*4);
    if (fb) {
        for (int i = 0; i < 1280*720; i++) iowrite32(0xFFFFFFFF, fb + i*4);
        pr_info("dhub_test2: wrote white to 0x13000000\n");
        iounmap(fb);
    }

    /* Update TCM cmdQ MEM fields to point to 0x13000000 */
    /* Each descriptor is 2 words: MEM, DESC. 4 descriptors = 8 words. */
    /* Write new MEM values (keep DESC as 0x00010028) */
    iowrite32(0x13000000, q + 0);   /* desc0 MEM */
    iowrite32(0x00010028, q + 4);   /* desc0 DESC */
    iowrite32(0x13001400, q + 8);   /* desc1 MEM (row 1) */
    iowrite32(0x00010028, q + 12);  /* desc1 DESC */
    iowrite32(0x13002800, q + 16);  /* desc2 MEM (row 2) */
    iowrite32(0x00010028, q + 20);  /* desc2 DESC */
    iowrite32(0x13003c00, q + 24);  /* desc3 MEM (row 3) */
    iowrite32(0x00010028, q + 28);  /* desc3 DESC */
    wmb();

    /* Also try writing to AG dHub ch9 MEM register directly */
    iowrite32(0x13000000, ch9 + 0x00);
    iowrite32(0x00000001, ch9 + 0x08); /* START */
    wmb();

    pr_info("dhub_test2: updated cmdQ + AG ch9 MEM. Waiting 5s...\n");
    msleep(5000);

    /* Read back TCM cmdQ (did dHub update the read pointer? cmdQ values should be unchanged) */
    pr_info("dhub_test2: after 5s cmdQ: %08x %08x %08x %08x %08x %08x %08x %08x\n",
            readl(q), readl(q+4), readl(q+8), readl(q+12),
            readl(q+16), readl(q+20), readl(q+24), readl(q+28));

    /* Read busy bits */
    pr_info("dhub_test2: post 1D_BUSY=0x%08x 2D_BUSY=0x%08x CH_ST[9]=0x%08x CH9_MEM(read)=0x%08x\n",
            readl(ag_dhub + 0x0C00), readl(ag_dhub + 0x0F00),
            readl(ag_dhub + 0x0F64), readl(ch9 + 0x00));

    /* Restore original TCM cmdQ */
    for (int i = 0; i < 8; i++) iowrite32(orig[i], q + i*4);
    wmb();
    pr_info("dhub_test2: restored original cmdQ\n");

    iounmap(tcm);
    iounmap(ag_dhub);
    pr_info("dhub_test2: done\n");
    return 0;
}

static void __exit dhub_test2_exit(void) { pr_info("dhub_test2: unloaded\n"); }
module_init(dhub_test2_init);
module_exit(dhub_test2_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("dHub test 2");
MODULE_AUTHOR("debug");
