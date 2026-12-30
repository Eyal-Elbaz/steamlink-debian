#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/delay.h>
#include <linux/dma-mapping.h>

#define VPP_BASE   0xF7F60000
#define VPP_SIZE   0x00020000
#define BCM_BASE   0xF7B50000
#define BCM_SIZE   0x00001000
#define AG_DHUB    0xF7D10000
#define AG_SIZE    0x00010000

/* List memory layout (u32 offsets) */
#define VPP_LIST     0
#define VPP_LEN      5
#define DMA_LIST(i)  (16 + (i) * 32)
#define DMA_LEN      10
#define DMA_ADDR_WORD 12
#define DMA_DESC_WORD 14
#define DMA_HDR_WORD  16
#define CHAIN_LIST   96
#define CHAIN_LEN    4
#define CHAIN_DMA_WORD 4

#define BCM_Q0_CMD   0x000
#define BCM_Q13_CMD  0x068
#define BCM_FULL_STS 0x144
#define BCM_EMP_STS  0x148
#define BCM_LIST_FLAG 0x10000000

#define VPP_REG_12C64 0xf7f72c64
#define VPP_REG_10420 0xf7f70420
#define IG_LDR_SIZE   0xf7f71000
#define IG_LDR_CROP   0xf7f71004
#define IG_LDR_START  0xf7f7100c
#define VDH2D_CH0     0xf7f50d00
#define AGDH2D_CH9    0xf7d10e20
#define DH2D_MEM      0x00
#define DH2D_DESC     0x04
#define DH2D_START    0x08
#define DH2D_HDR      0x10

#define IG_W 1280
#define IG_H 720
#define IG_STRIDE (IG_W * 4)
#define MTU 128

#define FB_BASE 0x13000000
#define FB_SIZE (IG_W * IG_H * 4)

static void __iomem *vpp, *bcm, *ag_dhub;
static u32 *lists;
static dma_addr_t lists_dma;

static u32 *put(u32 *l, u32 val, u32 reg) {
    *l++ = val;
    *l++ = reg;
    return l;
}

static bool q0_idle(void) {
    return (readl(bcm + BCM_EMP_STS) & 1) && !(readl(bcm + BCM_FULL_STS) & 1);
}

static void build_dma_list(u32 *l, dma_addr_t mv_dma) {
    l = put(l, 0, VDH2D_CH0 + DH2D_START);
    l = put(l, mv_dma, VDH2D_CH0 + DH2D_MEM);
    l = put(l, 1 << 29 | 480 << 16 | 1440, VDH2D_CH0 + DH2D_DESC);
    l = put(l, 1440, VDH2D_CH0 + DH2D_HDR);
    l = put(l, 1, VDH2D_CH0 + DH2D_START);
    l = put(l, 0, AGDH2D_CH9 + DH2D_START);
    l = put(l, (u32)FB_BASE, AGDH2D_CH9 + DH2D_MEM);
    l = put(l, 1 << 29 | IG_H << 16 | IG_STRIDE, AGDH2D_CH9 + DH2D_DESC);
    l = put(l, 1 << 16 | IG_STRIDE / MTU, AGDH2D_CH9 + DH2D_HDR);
    put(l, 1, AGDH2D_CH9 + DH2D_START);
}

static int __init bcm_feeder_init(void)
{
    int i;
    vpp = ioremap(VPP_BASE, VPP_SIZE);
    bcm = ioremap(BCM_BASE, BCM_SIZE);
    ag_dhub = ioremap(AG_DHUB, AG_SIZE);
    if (!vpp || !bcm || !ag_dhub) {
        pr_err("bcm_feeder: ioremap failed\n");
        return -ENOMEM;
    }
    pr_info("bcm_feeder: mapped VPP=%p BCM=%p AG=%p\n", vpp, bcm, ag_dhub);

    /* Read pre-state */
    pr_info("bcm_feeder: PRE  BCM Q0=%08x %08x FULL=0x%08x EMP=0x%08x\n",
            readl(bcm + BCM_Q0_CMD), readl(bcm + BCM_Q0_CMD + 4),
            readl(bcm + BCM_FULL_STS), readl(bcm + BCM_EMP_STS));
    pr_info("bcm_feeder: PRE  LDR_MAIN: size=0x%08x start=0x%08x\n",
            readl(vpp + 0x10414), readl(vpp + 0x10420));
    pr_info("bcm_feeder: PRE  LDR_IG: size=0x%08x start=0x%08x\n",
            readl(vpp + 0x11000), readl(vpp + 0x1100C));
    pr_info("bcm_feeder: PRE  TG_MODE=0x%08x HDMI_ctrl=0x%08x HDMI_sts=0x%08x\n",
            readl(vpp + 0x10158), readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Enable VPP clock gate + TG_MODE + CPCB enables */
    iowrite32(0x00000001, vpp + 0x1001C);
    iowrite32(0x00000001, vpp + 0x10158);
    iowrite32(0x00000001, vpp + 0x12C1C);
    iowrite32(0x00000001, vpp + 0x12C20);

    /* HDMI PHY pulse (BE_HDMIPHY_EnableTmds) */
    uint32_t hdmi_ctrl = readl(vpp + 0x100C0);
    iowrite32(hdmi_ctrl & ~0x3E, vpp + 0x100C0);
    msleep(10);
    iowrite32((hdmi_ctrl & ~0x3E) | 0x02, vpp + 0x100C0);
    msleep(10);
    iowrite32(hdmi_ctrl, vpp + 0x100C0);
    msleep(50);
    pr_info("bcm_feeder: HDMI_ctrl=0x%08x HDMI_sts=0x%08x\n",
            readl(vpp + 0x100C0), readl(vpp + 0x100D0));

    /* Allocate framebuffer in reserved region (0x13000000) */
    lists = (u32 *)ioremap(0x13000000, 4096);
    if (!lists) {
        pr_err("bcm_feeder: cannot map list memory\n");
        return -ENOMEM;
    }
    lists_dma = 0x13000000;
    memset(lists, 0, 4096);

    /* Write white pattern to framebuffer at 0x13100000 (after lists) */
    u32 *fb = (u32 *)ioremap(0x13100000, 1280*720*4);
    if (fb) {
        for (i = 0; i < 1280*720; i++) iowrite32(0xFFFFFFFF, fb + i);
        pr_info("bcm_feeder: wrote white pattern to 0x13100000\n");
        iounmap(fb);
    }

    /* Build command lists */
    u32 *l = lists + VPP_LIST;
    l = put(l, 0, VPP_REG_12C64);
    l = put(l, 1, VPP_REG_10420);
    l = put(l, IG_W << 16 | IG_H, IG_LDR_SIZE);
    l = put(l, (IG_STRIDE / 8) << 16, IG_LDR_CROP);
    put(l, 1, IG_LDR_START);

    /* DMA lists point at black video plane (0x13100000 is white, use a separate black buffer) */
    /* Actually, use 0x13000000+4096 for the lists, 0x13100000 for the white framebuffer */
    /* The video plane (MV) should be black: use 0x13200000 */
    dma_addr_t mv_dma = 0x13200000;
    u32 *mv_fb = (u32 *)ioremap(mv_dma, 720*480*2);
    if (mv_fb) {
        for (i = 0; i < 720*480/2; i++) iowrite32(0x10801080, mv_fb + i);
        iounmap(mv_fb);
    }
    build_dma_list(lists + DMA_LIST(0), mv_dma);
    build_dma_list(lists + DMA_LIST(1), mv_dma);

    /* Chain list */
    l = lists + CHAIN_LIST;
    l = put(l, lists_dma + VPP_LIST * 4, BCM_BASE + BCM_Q13_CMD);
    l = put(l, BCM_LIST_FLAG | VPP_LEN * 8, BCM_BASE + BCM_Q13_CMD + 4);
    l = put(l, lists_dma + DMA_LIST(0) * 4, BCM_BASE + BCM_Q13_CMD);
    put(l, BCM_LIST_FLAG | DMA_LEN * 8, BCM_BASE + BCM_Q13_CMD + 4);

    wmb();

    /* Point the IG plane LDR at our white buffer */
    iowrite32(IG_W << 16 | IG_H, vpp + 0x11000);  /* LDR_IG size */
    iowrite32((IG_STRIDE / 8) << 16, vpp + 0x11004);  /* LDR_IG crop */
    iowrite32(0x00000001, vpp + 0x1100C);  /* LDR_IG start */

    /* Wait for Q0 to be idle, then feed the chain */
    for (i = 0; i < 100 && !q0_idle(); i++) msleep(1);
    pr_info("bcm_feeder: Q0 idle=%d after %d waits\n", q0_idle(), i);

    /* Feed Q0 with the chain list */
    iowrite32(lists_dma + CHAIN_LIST * 4, bcm + BCM_Q0_CMD);
    iowrite32(BCM_LIST_FLAG | CHAIN_LEN * 8, bcm + BCM_Q0_CMD + 4);
    wmb();

    pr_info("bcm_feeder: Q0 fed, FULL_STS=0x%08x EMP_STS=0x%08x\n",
            readl(bcm + BCM_FULL_STS), readl(bcm + BCM_EMP_STS));
    pr_info("bcm_feeder: done (check screen)\n");
    return 0;
}

static void __exit bcm_feeder_exit(void)
{
    if (vpp) iounmap(vpp);
    if (bcm) iounmap(bcm);
    if (ag_dhub) iounmap(ag_dhub);
    if (lists) iounmap(lists);
    pr_info("bcm_feeder: unloaded\n");
}

module_init(bcm_feeder_init);
module_exit(bcm_feeder_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("BCM feeder for Steam Link");
MODULE_AUTHOR("debug");
