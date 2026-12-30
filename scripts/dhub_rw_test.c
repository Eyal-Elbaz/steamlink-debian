#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/delay.h>

#define AG_DHUB_BASE  0xF7D10000
#define AG_DHUB_SIZE  0x00010000

static void __iomem *ag_dhub;

static int __init dhub_rw_test_init(void)
{
    ag_dhub = ioremap(AG_DHUB_BASE, AG_DHUB_SIZE);
    if (!ag_dhub) return -ENOMEM;

    void __iomem *ch9 = ag_dhub + 0x0E20;

    /* Read current (should be 0 if write-only or zeroed) */
    pr_info("dhub_rw_test: PRE  MEM=0x%08x DESC=0x%08x START=0x%08x\n",
            readl(ch9 + 0x00), readl(ch9 + 0x04), readl(ch9 + 0x08));

    /* Write a known value to MEM */
    iowrite32(0xDEADBEEF, ch9 + 0x00);
    msleep(10);
    pr_info("dhub_rw_test: after write 0xDEADBEEF, MEM reads 0x%08x\n", readl(ch9 + 0x00));

    /* Write to DESC */
    iowrite32(0x12345678, ch9 + 0x04);
    msleep(10);
    pr_info("dhub_rw_test: after write 0x12345678, DESC reads 0x%08x\n", readl(ch9 + 0x04));

    /* Write to START */
    iowrite32(0x00000001, ch9 + 0x08);
    msleep(10);
    pr_info("dhub_rw_test: after write 1, START reads 0x%08x\n", readl(ch9 + 0x08));

    /* Read busy bits */
    pr_info("dhub_rw_test: 1D_BUSY=0x%08x 2D_BUSY=0x%08x CH_ST[9]=0x%08x\n",
            readl(ag_dhub + 0x0C00), readl(ag_dhub + 0x0F00),
            readl(ag_dhub + 0x0F64));

    return 0;
}

static void __exit dhub_rw_test_exit(void)
{
    if (ag_dhub) iounmap(ag_dhub);
    pr_info("dhub_rw_test: unloaded\n");
}

module_init(dhub_rw_test_init);
module_exit(dhub_rw_test_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("dHub read/write test");
MODULE_AUTHOR("debug");
