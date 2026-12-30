#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/delay.h>

#define AG_DHUB_BASE  0xF7D10000
#define AG_DHUB_SIZE  0x00010000
#define FB_BASE       0x13000000  /* within reserved no-map region */
#define FB_SIZE       (1280 * 720 * 4)

static void __iomem *ag_dhub;
static void __iomem *fb;

static int __init ig_scanout_init(void)
{
    ag_dhub = ioremap(AG_DHUB_BASE, AG_DHUB_SIZE);
    if (!ag_dhub) {
        pr_err("ig_scanout: ioremap AG dHub failed\n");
        return -ENOMEM;
    }
    pr_info("ig_scanout: mapped AG dHub=%p\n", ag_dhub);

    /* Read current channel 9 (GFX_R) state */
    void __iomem *ch9 = ag_dhub + 0x0E20; /* cmd2D ch9 */
    pr_info("ig_scanout: CH9 MEM=0x%08x DESC=0x%08x START=0x%08x CLEAR=0x%08x\n",
            readl(ch9 + 0x00), readl(ch9 + 0x04),
            readl(ch9 + 0x08), readl(ch9 + 0x0C));

    /* Write white pattern to framebuffer */
    fb = ioremap(FB_BASE, FB_SIZE);
    if (!fb) {
        pr_err("ig_scanout: ioremap FB failed\n");
        iounmap(ag_dhub);
        return -ENOMEM;
    }
    for (int i = 0; i < FB_SIZE / 4; i++) {
        iowrite32(0xFFFFFFFF, fb + i * 4);
    }
    pr_info("ig_scanout: wrote white pattern to 0x%08x\n", FB_BASE);

    /* Update channel 9 MEM to point at our framebuffer */
    iowrite32(FB_BASE, ch9 + 0x00);  /* MEM */
    iowrite32(0x00000001, ch9 + 0x08); /* START */
    msleep(100);

    /* Read back */
    pr_info("ig_scanout: CH9 MEM=0x%08x DESC=0x%08x START=0x%08x\n",
            readl(ch9 + 0x00), readl(ch9 + 0x04),
            readl(ch9 + 0x08));

    pr_info("ig_scanout: done (check screen for white)\n");
    return 0;
}

static void __exit ig_scanout_exit(void)
{
    if (fb) iounmap(fb);
    if (ag_dhub) iounmap(ag_dhub);
    pr_info("ig_scanout: unloaded\n");
}

module_init(ig_scanout_init);
module_exit(ig_scanout_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("IG scanout test for Steam Link");
MODULE_AUTHOR("debug");
