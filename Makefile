# SPDX-License-Identifier: GPL-2.0-only
obj-m := tcp_andybbr.o

# Probe the target tree, including distribution backports.
tcp_header := $(srctree)/include/net/tcp.h
random_header := $(srctree)/include/linux/random.h
ifneq ($(shell grep -E 'cong_control.*u32[[:space:]]+ack' $(tcp_header)),)
ccflags-y += -DANDY_ACK_FLAGS
endif
ifneq ($(shell grep 'cwnd_event_tx_start' $(tcp_header)),)
ccflags-y += -DANDY_TX_START
endif
ifneq ($(shell grep 'tcp_snd_cwnd_set' $(tcp_header)),)
ccflags-y += -DANDY_CWND_HELPERS
endif
ifneq ($(shell grep 'get_random_u32_below' $(random_header)),)
ccflags-y += -DANDY_RANDOM_BELOW
endif
