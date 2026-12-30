obj-m := vpp_probe.o
KDIR ?= /build/linux-6.1.115
all:
	make -C $(KDIR) M=$(PWD) modules
clean:
	make -C $(KDIR) M=$(PWD) clean