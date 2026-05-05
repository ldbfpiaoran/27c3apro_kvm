obj-m += rtk_hid2.o

KDIR ?=
ARCH ?= arm64

ccflags-y += -I$(M)

.PHONY: all clean

all:
	@if [ -z "$(KDIR)" ]; then echo "KDIR is required"; exit 2; fi
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=$(ARCH) modules

clean:
	@if [ -n "$(KDIR)" ]; then $(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=$(ARCH) clean; fi
