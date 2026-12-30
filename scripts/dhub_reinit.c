#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/delay.h>

#define AG_DHUB_BASE  0xF7D10000
#define AG_TCM_BASE   0xF7D00000

static void __iomem *ag_dhub;
static void __iomem *tcm;

static int __init dhub_reinit_init(void)
{
    ag_dhub = ioremap(AG_DHUB_BASE, 0x00010000);
    tcm = ioremap(AG_TCM_BASE, 0x00010000);
    if (!ag_dhub || !tcm) { pr_err("ioremap failed\n"); return -ENOMEM; }

    void __iomem *ch9_ctl = ag_dhub + 0x0B90; /* channel 9: CFG/START/CLEAR/FLUSH */
    void __iomem *busy = ag_dhub + 0x0C00;
    void __iomem *ch_st = ag_dhub + 0x0F64; /* CH_ST[9] */

    pr_info("dhub_reinit: PRE  1D_BUSY=0x%08x CH_ST[9]=0x%08x\n",
            readl(busy), readl(ch_st));
    pr_info("dhub_reinit: PRE  CH9 CFG=0x%08x START=0x%08x CLEAR=0x%08x FLUSH=0x%08x\n",
            readl(ch9_ctl), readl(ch9_ctl+4), readl(ch9_ctl+8), readl(ch9_ctl+12));

    /* Step 1: Disable channel (START=0) */
    iowrite32(0, ch9_ctl + 4); /* START */
    msleep(10);

    /* Step 2: Clear channel (CLEAR=1) */
    iowrite32(1, ch9_ctl + 8); /* CLEAR */
    msleep(100);

    /* Step 3: Wait for busy bit 9 to clear (poll 100 times) */
    int i;
    for (i = 0; i < 100; i++) {
        uint32_t b = readl(busy);
        if (!(b & 0x0200)) break;
        msleep(10);
    }
    pr_info("dhub_reinit: after clear, 1D_BUSY=0x%08x (waited %d iterations)\n", readl(busy), i);

    /* Step 4: Configure channel (CFG = MTU_128(2) | QoS(1) | selfLoop(1)) */
    /* CFG bits: MTU[1:0]=2, QoS[2]=1, selfLoop[3]=1 → 0x0000000F */
    iowrite32(0x0000000F, ch9_ctl); /* CFG */
    msleep(10);

    /* Step 5: Set cmdQ base in TCM (bank2 = 0x4000 offset) */
    /* The HBO queue config is complex; try writing cmdQ base to the channel */
    /* Actually, the channelCtl CFG register doesn't hold the cmdQ base. */
    /* The cmdQ base is in the HBO SRAM queue control (separate registers). */
    /* Let me try writing to the channel start to enable */
    iowrite32(1, ch9_ctl + 4); /* START = 1 */
    msleep(10);

    pr_info("dhub_reinit: POST CH9 CFG=0x%08x START=0x%08x\n",
            readl(ch9_ctl), readl(ch9_ctl+4));
    pr_info("dhub_reinit: POST 1D_BUSY=0x%08x CH_ST[9]=0x%08x\n",
            readl(busy), readl(ch_st));

    /* Write white to 0x13000000 */
    void __iomem *fb = ioremap(0x13000000, 1280*720*4);
    if (fb) {
        for (int j = 0; j < 1280*720; j++) iowrite32(0xFFFFFFFF, fb + j*4);
        pr_info("dhub_reinit: wrote white to 0x13000000\n");
        iounmap(fb);
    }

    /* Write new cmdQ entry in TCM */
    void __iomem *q = tcm + 0x4000;
    iowrite32(0x13000000, q + 0);  /* MEM */
    iowrite32(0x00010028, q + 4);  /* DESC */
    iowrite32(0x13001400, q + 8);
    iowrite32(0x00010028, q + 12);
    wmb();
    pr_info("dhub_reinit: updated cmdQ. Waiting 3s...\n");
    msleep(3000);

    pr_info("dhub_reinit: after 3s 1D_BUSY=0x%08x CH_ST[9]=0x%08x\n",
            readl(busy), readl(ch_st));

    iounmap(tcm);
    iounmap(ag_dhub);
    pr_info("dhub_reinit: done\n");
    return 0;
}

static void __exit dhub_reinit_exit(void) { pr_info("dhub_reinit: unloaded\n"); }
module_init(dhub_reinit_init);
module_exit(dhub_reinit_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("dHub reinit test");
MODULE_AUTHOR("debug");
