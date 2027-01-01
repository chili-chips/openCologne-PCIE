# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Co-simulation of the openCologne-PCIE test bench, in Verilator, Icarus or JanusHDL
#
#   Run FROM THIS FOLDER, on Linux or WSL:
#     make          build the C/C++ models and the simulation
#     make run      build and run
#     make clean
#
#   Open-source simulators: Verilator (default) or Icarus (SIM); JanusHDL, free but
#   closed source, is an option. The VIP is the same as on openPCIE: VProc, the
#   pcieVHost PCIE model, mem_model, from openPCIE_BFM (the submodule
#   vip/openPCIE_BFM: upstream copies, our PIPE wrappers, the host), built by its
#   4.build/build-vip.sh into ~/.cache. models/ holds our own models.
#
#   Nodes: VProc node 2 is the host, RCPIPEx1__pcieVHost, a pcieVHost in RC mode
#   running openPCIE's Artix-7 RC model, from openPCIE_BFM (3.sw/a7rc):
#   VUserMain2.cpp, the checker, 3.sw/ltssm/ltssm.c, and pcieVHost and VProc built with
#   pcievhost-speed.patch and vproc-coroutine.patch. What it expects of our EP RTL: usercode/a7rc_ep.h.
#   The EP is selected with EP: the EP RTL + firmware, or the EP model
#   EPPIPEx1__pcieVHost_DUT, a pcieVHost in EP mode at node 1 (stubs/,
#   usercode/VUserMain1.cpp), which proves the test bench and the host on their own.
#==========================================================================

# ---- simulator ------------------------------------------------------------------
#   verilator  (default) compiled to a native executable; the models talk DPI-C
#   icarus     Icarus Verilog; the same C/C++ models talk VPI
#   janushdl   JanusHDL (jhdl, 0.31 or later); the models talk DPI-C, as with
#              Verilator (openPCIE_BFM_pkg imports VProc by DPI-C on every
#              simulator but Icarus): VProc.so, loaded with --sv-lib. EP=rtl
#              runs too, since 0.34.0 (openCologne-PCIE#59)
SIM           ?= verilator

# ---- EP and IFACE: what the endpoint is, and where the host meets it ---------
#   EP=model    (default) a pcieVHost in EP mode at node 1, program VUserMain1.cpp:
#               EPPIPEx1__pcieVHost_DUT at the PIPE, PcieVhostSerial on the line
#   EP=rtl      the EP RTL + firmware: pcie_top (../2.rtl/pcie_top.filelist,
#               and ep_rtl.f, the test bench's additions); the firmware is copied
#               in for the run. Icarus 14 reads eduBOS5 through sv2v (ICA_CPU,
#               below)
#   IFACE=pipe  (default) the host at the PIPE; with EP=rtl in the phy_top
#               socket (models/phy_vproc_rc.sv)
#   IFACE=serial the host on the serial line, 8b/10b and scrambling on. It adds
#               the PHY: with EP=rtl all of top (../2.rtl/top.filelist: phy_top,
#               the PIPE logic; the opensource SerDes BFM, its bfm.filelist;
#               CDR_MODEL=FAST), with
#               EP=model pcieVHost's own serialiser
#   IFACE=phy   EP=model only: the host on the serial line, the EP model behind
#               our PHY: phy_top as in EP=rtl IFACE=serial, with the EP model
#               on its PIPE through openPCIE_BFM's pipe_mac_adapter.sv in place of
#               pcie_top (ep_phy.f). A failure points at the PHY
ifneq ($(origin DUT)$(origin PHY),undefinedundefined)
  $(error DUT and PHY are now EP=model|rtl and IFACE=pipe|serial (PHY=rtl and PHY=mock become IFACE=serial))
endif
ifeq ($(EP),mock)
  $(error EP=mock is now EP=model)
endif
EP            ?= model
IFACE         ?= pipe
# A top_pkg option of this checkout, 0 or 1 (2.rtl/top_pkg.sv). Another
# option set: a copy of the checkout (top-copy.sh)
TOP_OPT        = $(shell sed -n 's/^ *localparam bit $(1) = 1.b\([01]\);.*/\1/p' $(CURDIR)/../2.rtl/top_pkg.sv)
TOP_INT        = $(shell sed -n 's/^ *localparam int $(1) = \([0-9]*\);.*/\1/p' $(CURDIR)/../2.rtl/top_pkg.sv)
ifeq ($(EP),model)
  USER_C      ?= VUserMain1.cpp
else ifeq ($(EP),rtl)
  # our EP scrambles at the PIPE too; SCRAMBLE=0: the RC sets Disable Scrambling (#10)
  A7RC_EXPECT  = -DA7RC_EP_EXPECT='"a7rc_ep.h"' $(if $(filter 0,$(SCRAMBLE)),,-DA7RC_PIPE_SCRAMBLE) $(TOP_DEFS)
  # what the host expects of top_pkg's options (a7rc_ep.h): no BAR2, or BAR0
  # through the firmware as the only BAR; BAR1 and its size with PLUS_BAR1_PIO;
  # BAR2 64-bit prefetchable (BAR2_PF: BAR2 on, BAR2_PREFETCH 1, BAR2_SOC_IF 0)
  TOP_DEFS     = $(if $(filter 0,$(call TOP_OPT,PLUS_BAR2_BURSTPIO)),-DEP_NO_BAR2 \
                   $(if $(filter 1,$(call TOP_OPT,PLUS_EDUBOS5)),-DEP_FW_BAR0)) \
                 $(if $(filter 1,$(call TOP_OPT,PLUS_BAR1_PIO)),-DEP_BAR1_BITS=$(call TOP_INT,BAR1_SIZE_BITS)) \
                 $(if $(filter 110,$(call TOP_OPT,PLUS_BAR2_BURSTPIO)$(call TOP_OPT,BAR2_PREFETCH)$(call TOP_OPT,BAR2_SOC_IF)),-DEP_BAR2_64)
  EP_LISTS     = ../2.rtl/pcie_top.filelist ep_rtl.f
  EP_VLT       = --assert models/ep_sva.sv
  # the user's logic behind a hw_pio (top_pkg BARn_SOC_IF 1): a memory model in
  # place of pcie_top's tie-off (models/soc_user_model.sv); Verilator only
  EP_VLT      += $(if $(filter 1,$(foreach n,0 1 2,$(call TOP_OPT,BAR$(n)_SOC_IF))), \
                   +define+SOC_USER_MODEL models/soc_user_model.sv)
  # Cologne Chip's models of the GateMate cells, in Yosys (CC_FIFO_40K, CC_BUFG).
  # Last in every list: the file sets `timescale 1ps/1ps for those after it
  YOSYS_CONFIG ?= yosys-config
  EP_CELLS     = $(shell $(YOSYS_CONFIG) --datdir)/gatemate/cells_sim.v
  ifeq ($(wildcard $(EP_CELLS)),)
    $(error EP=rtl needs Yosys's GateMate cell models: no $(EP_CELLS) ($(YOSYS_CONFIG) on PATH?))
  endif
  # JanusHDL: ep_sva.sv in the list
  EP_JHDL_SV   = models/ep_sva.sv
  EP_OBJ       = _rtl
  FW_IN        = cp $(CURDIR)/../4.build/sw_build/firmware.hex firmware.hex &&
  FW_OUT       = rm -f firmware.hex;
else
  $(error EP must be model or rtl (got "$(EP)"))
endif
ifeq ($(IFACE),serial)
  ifeq ($(EP),rtl)
    EP_LISTS   = ../2.rtl/top.filelist $(SERDES_BFM) ep_rtl.f
    EP_VLT    += +define+CDR_MODEL=$(CDR)
  endif
  EP_OBJ      := $(EP_OBJ)_serial
else ifeq ($(IFACE),phy)
  ifneq ($(EP),model)
    $(error IFACE=phy is the EP model behind our PHY: EP=rtl IFACE=serial already runs our EP behind it)
  endif
  # the host scrambles on the line; the EP model scrambles at the PIPE, our
  # PHY does 8b/10b (usercode/VUserMain1.cpp)
  EP_VLT      += +define+CDR_MODEL=$(CDR) --assert
  EP_LISTS     = ep_phy.f
  IFACE_DEFS   = -DIFACE_PHY
  EP_OBJ      := $(EP_OBJ)_phy
else ifneq ($(IFACE),pipe)
  $(error IFACE must be pipe, serial or phy (got "$(IFACE)"))
endif

# ---- host ---------------------------------------------------------------------
# openPCIE's Artix-7 RC model, from openPCIE_BFM: at the PIPE, or on the serial
# line (IFACE=serial) with 8b/10b and scrambling on
BFM            = $(CURDIR)/vip/openPCIE_BFM
A7RC_DIR       = $(BFM)/3.sw/a7rc
LTSSM_DIR      = $(BFM)/3.sw/ltssm
# A7RC=0 (default): the host is a tester: the lab RC's sequence, then what its
# firmware never sends but the spec allows (README.md, Tester and literal).
# A7RC=1: literal, only what the lab RC sends
# DMA=0 (default): the tester skips its EP DMA stage (our EP has no DMA, #14);
# DMA=1: runs it
# LITEPCIE=1 (EP=rtl, top_pkg PLUS_DMA = 1): the tester's LitePCIe stage,
# what LitePCIe's driver and dma_test do, on our DMA registers at BAR0
# LITEPCIE_CSR (openPCIE_BFM litepcie_host.h)
# SEED: the seed of the tester's random stimulus (default 1), read at run time
# (A7RC_SEED): no rebuild. make regress SEEDS=N runs seeds 1 to N, each with a
# wall-clock limit of REGRESS_S seconds, again (up to REGRESS_TRIES times) after
# that limit or a crash, not after the test bench's own time limit;
# REGRESS_JOBS at a time, each in
# REGRESS_DIR/<seed>/ (default obj/regress), the packet display off
# (REGRESS_QUIET=0: kept)
# INIT_SEED (Verilator): registers with no reset and no initial value start at
# random values, so a missing reset shows; the seed is printed (default: a
# random one). INIT_SEED=<n> repeats a run, INIT_SEED=off starts them at 0
# MIX: the tester's random mix, N writes and reads (default 64), read at run
# time (A7RC_MIX): sustained load, as the hardware BAR0 test. About 0.4 us a
# request with the EP model
# SCRAMBLE=0 (EP=rtl, at the PIPE): the RC sends Disable Scrambling in its TS
# and does not scramble; our EP must stop too (4.2.6.3.5, #10). Default 1
# BAR_HI=1: the host places 64-bit BARs above 4 GB (A7RC_BAR64_HI): requests
# to them in 4-DW headers. Default 0: below 4 GB, as the lab RC's firmware
A7RC          ?= 0
BAR_HI        ?= 0
SCRAMBLE      ?= 1
ifeq ($(SCRAMBLE),0)
  ifneq ($(EP)/$(IFACE),rtl/pipe)
    $(error SCRAMBLE=0 needs EP=rtl at the PIPE: the RC scrambles on the serial line, and the EP model never does at the PIPE)
  endif
else ifneq ($(SCRAMBLE),1)
  $(error SCRAMBLE must be 0 or 1 (got "$(SCRAMBLE)"))
endif
DMA           ?= 0
LITEPCIE      ?= 0
LITEPCIE_CSR  ?= 0x8000
SEED          ?= 1
ifndef INIT_SEED
  INIT_SEED   := $(shell bash -c 'echo $$((RANDOM + 1))')
endif
export INIT_SEED
INIT_ARGS      = $(if $(filter off,$(INIT_SEED)),,+verilator+rand+reset+2 +verilator+seed+$(INIT_SEED))
MIX           ?= 64
export A7RC_MIX = $(MIX)
BURST         ?= 64
export A7RC_BURST = $(BURST)
# SOAK: the tester's read soak, N 1-DW reads at the highest rate, read at run
# time (A7RC_SOAK); 0 (default): off. Past the 4096 sequence-number wrap with
# 5000, about 4 min
SOAK          ?= 0
export A7RC_SOAK = $(SOAK)
# CASE: run only this stage of the tester (openPCIE_BFM 3.sw/a7rc/README.md),
# e.g. CASE=txn-pend; read at run time (A7RC_CASE). Unset: every stage
CASE          ?=
export A7RC_CASE := $(or $(CASE),$(A7RC_CASE))
# CFG_RACE: the tester's silent-endpoint trigger (openPCIE_BFM CfgRace()): N
# reads of BAR0 and BAR2, all 32 tags busy, config reads of 00h-FFh among
# them; read at run time (A7RC_CFG_RACE); 0 (default): off; with
# A7RC_CASE=cfg-race alone, 4000. CFG_RACE_GAP: the first half of the reads
# gets a config read after 0 to 2 x G of them, by seed (default 8), the
# second half densely; 0: all densely
CFG_RACE      ?= 0
export A7RC_CFG_RACE = $(CFG_RACE)
CFG_RACE_GAP  ?=
export A7RC_CFG_RACE_GAP = $(CFG_RACE_GAP)
# CFG_RACE_DW: a memory read's DWs at most, 1 to 16 at random (default 16;
# 1: 1-DW reads only)
CFG_RACE_DW   ?=
export A7RC_CFG_RACE_DW = $(CFG_RACE_DW)
# CFG_DMA: config reads while the EP's DMA runs both ways (openPCIE_BFM
# CfgDma()): N reads, steady, then in bursts; read at run time (A7RC_CFG_DMA);
# 0 (default): off; with A7RC_CASE=cfg-dma alone, 1000. Needs LITEPCIE=1 or
# DMA=1
CFG_DMA       ?= 0
export A7RC_CFG_DMA = $(CFG_DMA)
# CFG_DMA_C2H: 1, the EP streams posted writes only, without pause: the
# LitePCIe Writer alone, fed by the source that C2H_SRC starts (BAR0 writes,
# "offset=value,..."; C2H_SRC_OFF stops it). Each read must complete within
# CFG_DMA_LIMIT_US (default 50; TL.CPL-WAIT)
CFG_DMA_C2H   ?= 0
export A7RC_CFG_DMA_C2H = $(CFG_DMA_C2H)
CFG_DMA_LIMIT_US ?=
export A7RC_CFG_DMA_LIMIT_US = $(CFG_DMA_LIMIT_US)
C2H_SRC       ?=
export A7RC_C2H_SRC = $(C2H_SRC)
C2H_SRC_OFF   ?=
export A7RC_C2H_SRC_OFF = $(C2H_SRC_OFF)
# FC_RATE: a slow host, the RC frees a credit every N symbol times (default 4;
# 24: about 167 MB/s of the EP's writes); read at run time (openPCIE_BFM)
FC_RATE       ?=
export A7RC_FC_RATE = $(FC_RATE)
# ORDER_PC: producer and consumer (openPCIE_BFM OrderPc()): the EP's DMA
# writes buffers, the host reads its count all along; each counted buffer in
# memory at the Completion (TL.ORDER-PC). About N reads; read at run time
# (A7RC_ORDER_PC); 0 (default): off; with A7RC_CASE=order-pc alone, 400.
# Needs LITEPCIE=1 or the EP model
ORDER_PC      ?= 0
export A7RC_ORDER_PC = $(ORDER_PC)
# BAR_DMA: host writes into BAR0 while the EP's DMA reads host memory
# (openPCIE_BFM BarDma()): N KB a phase, then again with D2a kept; the DMA's
# MB/s each time. Read at run time (A7RC_BAR_DMA); 0 (default): off; with
# A7RC_CASE=bar-dma alone, 16. BAR_DMA_TLP bytes a write (128),
# BAR_DMA_BURST bytes a burst (4096), BAR_DMA_GAP_NS between bursts (0).
# Needs LITEPCIE=1 or the EP model
BAR_DMA       ?= 0
export A7RC_BAR_DMA = $(BAR_DMA)
BAR_DMA_TLP   ?=
export A7RC_BAR_DMA_TLP = $(BAR_DMA_TLP)
BAR_DMA_BURST ?=
export A7RC_BAR_DMA_BURST = $(BAR_DMA_BURST)
BAR_DMA_GAP_NS ?=
export A7RC_BAR_DMA_GAP_NS = $(BAR_DMA_GAP_NS)
# TX_RACE: 1, EP=rtl on Verilator: tlp_tx with pci_eerie's arbiter race planted
# (its SIM_RACE, simulation only; a build of its own), which CFG_RACE and
# CFG_DMA must catch; 0 (default): off
TX_RACE       ?= 0
ifeq ($(TX_RACE),1)
  ifneq ($(EP)/$(SIM),rtl/verilator)
    $(error TX_RACE=1 needs EP=rtl SIM=verilator: the race is planted in our tlp_tx, tried on Verilator)
  endif
  EP_VLT      += +define+TLP_TX_SIM_RACE
  EP_OBJ      := $(EP_OBJ)_txrace
else ifneq ($(TX_RACE),0)
  $(error TX_RACE must be 0 or 1 (got "$(TX_RACE)"))
endif
# MSI_PASS: 1, EP=rtl on Verilator: cpl_gen's MSI planted to pass the posted
# TLPs before it (its SIM_MSI_PASS, simulation only; a build of its own), which
# the LitePCIe stage must catch with MSI_EVERY=1; 0 (default): off
MSI_PASS      ?= 0
ifeq ($(MSI_PASS),1)
  ifneq ($(EP)/$(SIM),rtl/verilator)
    $(error MSI_PASS=1 needs EP=rtl SIM=verilator: the bug is planted in our cpl_gen, tried on Verilator)
  endif
  EP_VLT      += +define+CPL_GEN_SIM_MSI_PASS
  EP_OBJ      := $(EP_OBJ)_msipass
else ifneq ($(MSI_PASS),0)
  $(error MSI_PASS must be 0 or 1 (got "$(MSI_PASS)"))
endif
# MSI_EVERY: the LitePCIe driver's interrupt rate, an IRQ every N buffers
# each way (1 to 128; openPCIE_BFM 3.sw/a7rc/README.md). Unset: 32, as
# LitePCIe's driver; 64 with RC_HOST=max_perf. Read at run time
MSI_EVERY     ?=
export A7RC_MSI_EVERY := $(or $(MSI_EVERY),$(A7RC_MSI_EVERY))
# IDLE_TO: 1, a Recovery whose Recovery.Idle has no Idle data from the RC: our
# EP must time out to Recovery.RcvrLock (PL.IDLE-TO, #34); 2-4 ms more, read at
# run time (A7RC_IDLE_TO); 0 (default): off
IDLE_TO       ?= 0
export A7RC_IDLE_TO = $(IDLE_TO)
# LOCK_TO: 1, a disturbed link: a Recovery in which the RC never sends 8 good TS1
# in a row. After 24 ms our EP must go from Recovery.RcvrLock to Configuration,
# LinkUp held (#46); read at run time (A7RC_LOCK_TO), needs a longer time limit
# (USRSIMFLAGS=-GRUN_SIM_US=40000); 0 (default): off
LOCK_TO       ?= 0
export A7RC_LOCK_TO = $(LOCK_TO)
# NO_SKP: 1, the RC sends no SKP Ordered Set in L0: after 128 us our EP must go to
# Recovery by itself (#48); read at run time (A7RC_NO_SKP); 0 (default): off
NO_SKP        ?= 0
export A7RC_NO_SKP = $(NO_SKP)
# HOT_RESET: 1, the RC directs a Hot Reset (4.2.6.11): DL_Down, the
# configuration space to its defaults, then Detect and enumeration again; read
# at run time (A7RC_HOT_RESET); 0 (default): off. Link Disable (4.2.6.9) runs
# always (A7RC_DISABLE=0 leaves it out)
HOT_RESET     ?= 0
export A7RC_HOT_RESET = $(HOT_RESET)
# PERST: 1, the host asserts PERST# in the run (a Fundamental Reset, 6.6.1): the
# EP silent through it, then trained from Detect at 2.5 GT/s and enumerated
# again, the configuration space at its defaults (PL.PERST); NOISE: US, line
# noise for US microseconds towards the EP, then the host, reads outstanding:
# the link back in L0, LinkUp held, every read completed (PL.NOISE; 20 is past
# four replay timers). Read at run time (A7RC_PERST, A7RC_NOISE); 0 (default): off
PERST         ?= 0
export A7RC_PERST = $(PERST)
NOISE         ?= 0
export A7RC_NOISE = $(NOISE)
# PROFILE: lite (default here), the rules a Linux host and its endpoint driver
# need, what our minimal endpoint targets; full, every rule of the tester
# (openPCIE_BFM 3.sw/a7rc/README.md). Read at run time (A7RC_PROFILE)
PROFILE       ?= lite
export A7RC_PROFILE = $(PROFILE)
# RC_HOST: the host behind the RC, a profile (openPCIE_BFM 3.sw/a7rc/README.md,
# Host profiles): max_perf, no host limit; cm5_rpi, a Raspberry Pi CM5;
# linux_pc, an x86 desktop. Unset: max_perf's host times, the link by SEED.
# MPS and ACK given here win. HOST_CPL_NS, HOST_CPL_BYTES: the host's
# memory read latency (MRd to the first CplD) and largest CplD (64 to 512),
# over the profile's. Read at run time. Not HOST: tcsh exports that
RC_HOST       ?=
export A7RC_HOST := $(or $(RC_HOST),$(A7RC_HOST))
HOST_CPL_NS   ?=
export A7RC_HOST_CPL_NS := $(or $(HOST_CPL_NS),$(A7RC_HOST_CPL_NS))
HOST_CPL_BYTES ?=
export A7RC_HOST_CPL_BYTES := $(or $(HOST_CPL_BYTES),$(A7RC_HOST_CPL_BYTES))
# MRRS, HOST_FC_EAGER, MPS_POLICY, RP_MPS: the host's read size, its eager
# UpdateFCs, Linux's MPS policy and the root port's MPS (openPCIE_BFM
# 3.sw/a7rc/README.md). Read at run time
MRRS          ?=
export A7RC_MRRS := $(or $(MRRS),$(A7RC_MRRS))
HOST_FC_EAGER ?=
export A7RC_HOST_FC_EAGER := $(or $(HOST_FC_EAGER),$(A7RC_HOST_FC_EAGER))
MPS_POLICY    ?=
export A7RC_MPS_POLICY := $(or $(MPS_POLICY),$(A7RC_MPS_POLICY))
RP_MPS        ?=
export A7RC_RP_MPS := $(or $(RP_MPS),$(A7RC_RP_MPS))
# BURST_ROUNDS: R rounds of the burst, each read back (default 1). ACK: the
# host's Ack delay in symbol times (default: the Artix-7 RC's, 92 at x1); a
# slow host, as the CM5 (1000), past the Ack latency limit; past the EP's replay
# timer (1400, at MPS 256 2480), it must replay
BURST_ROUNDS  ?= 1
export A7RC_BURST_ROUNDS = $(BURST_ROUNDS)
# START_US: the host idle so many us before it trains (default: by SEED, 0 to
# 100 us, none for seed 1), so the EP waits in Detect
ACK           ?=
START_US      ?=
export A7RC_START_US = $(START_US)
export A7RC_ACK_TICKS = $(ACK)
# MPS: the Max_Payload_Size the host sets, 128, 256 or 512 bytes, at most what the EP
# supports (default: 256 for odd seeds, 128 for even ones)
MPS           ?=
export A7RC_MPS = $(MPS)
# STREAM: the host's long transfers, us of link time each way and BAR (default 60;
# 0: none)
STREAM        ?=
export A7RC_STREAM = $(STREAM)
# CPL_TO: 1 (LITEPCIE=1), the host never answers the DMA Reader's reads: our
# EP's Completion Timeout, 50 us to 50 ms (Base 2.1, 2.8; TL.CPL-TO), then one
# buffer through the DMA; read at run time (A7RC_CPL_TO), up to 50 ms more of
# link time (USRSIMFLAGS=-GRUN_SIM_US=...); 0 (default): off
CPL_TO        ?= 0
export A7RC_CPL_TO = $(CPL_TO)
# SIM_FAULT (EP=model): none (default), or the EP model misbehaves, to drive
# the RC model's error paths: crs (CRS to the first 3 Configuration
# Requests), nocpl (no Completion for the request after the BAR0 write), late
# (electrically idle for 200 us after reset); usercode/VUserMain1.cpp
SIM_FAULT     ?= none
# PPM (IFACE=phy, EP=rtl IFACE=serial): the EP's REFCLK PPM off the host's
# clocks (default 0; + faster), as with separate reference clocks (SRNS).
# RETIME: the host's receiver for a partner on its own clock (default 1;
# 0: it samples on its own clock). CDR: the SerDes BFM's receiver, FAST
# (default) or ACCURATE, which tracks a frequency offset (use it with PPM)
PPM           ?= 0
# The host's checker: our EP has a common REFCLK only (#26), so with PPM its RX
# buffer slips and the Naks that follow are expected (openPCIE_BFM, A7RC_CLOCKING)
export A7RC_PPM = $(PPM)
export A7RC_CLOCKING = $(if $(filter rtl,$(EP)),common)
RETIME        ?= 1
CDR           ?= FAST
# POL (EP=rtl IFACE=serial): 1 swaps P and N on the host -> EP pair, so our
# MAC must invert its lane (RxPolarity). With SIM_ARGS=+serdes_rx_pol_lat=N
# the SerDes BFM applies RxPolarity N words late, as a slow PHY
POL           ?= 0
# SSC=1 (EP=rtl IFACE=serial): a spread-spectrum REFCLK, common clock, as a
# slot and its card. One ssc_refclk (openSERDES_BFM) at the serial rate; the
# host's clocks and our EP's REFCLK are divided from it. SSC_PPM down-spread
# (default 5000), SSC_KHZ modulation (default 31.5), read at run time. The
# SerDes BFM's ADPLL loop runs (+serdes_pll_loop=1): a PLL cycle slip fails
# the run (models/tb_glue_ep_rtl_serial.sv, #82)
SSC           ?= 0
SSC_PPM       ?= 5000
SSC_KHZ       ?= 31.5
SEEDS         ?= 10
REGRESS_S     ?= 900
REGRESS_TRIES ?= 3
REGRESS_JOBS  ?= 1
REGRESS_QUIET ?= 1
REGRESS_DUMP  ?= none
REGRESS_DIR   ?= $(CURDIR)/obj/regress
# regress.sh empties REGRESS_DIR: never this folder or one above it
ifneq ($(filter regress,$(MAKECMDGOALS)),)
  ifneq ($(filter $(patsubst %/,%,$(abspath $(REGRESS_DIR)))/%,$(CURDIR)/),)
    $(error REGRESS_DIR must not be empty, this folder or one above it (got "$(REGRESS_DIR)"))
  endif
endif
# make wavecrux SEED=N: that seed again with DUMP=1, in WCX_DIR/<N>/ (default
# obj/wavecrux), then
# its FST in WaveCrux at the checker's first violation (openPCIE_BFM 4.build/wavecrux.py; WaveCrux
# runs with --wcp-port 54321). WCX_OPEN=0: the dump only. REGRESS_DUMP=fail: after
# make regress, every failing seed dumped that way, in REGRESS_DIR-wavecrux/<N>/
WCX_DIR       ?= $(CURDIR)/obj/wavecrux
WCX_OPEN      ?= 1
WCX_FST        = $(if $(filter rtl,$(EP)),tb_rtl,tb)$(if $(filter pipe,$(IFACE)),,_$(IFACE)).fst
WCX_SIGNALS    = $(if $(filter serial phy,$(IFACE)),tb.ser_dn_line tb.ser_up_line,tb.downdata tb.updata \
                 tb.g_rc.u_rc.tx_tlp_valid tb.g_rc.u_rc.tx_tlp_data tb.g_rc.u_rc.rx_tlp_valid tb.g_rc.u_rc.rx_tlp_data)
ifeq ($(filter 0 1,$(A7RC)),)
  $(error A7RC must be 0 or 1 (got "$(A7RC)"))
endif
ifeq ($(filter FAST ACCURATE,$(CDR)),)
  $(error CDR must be FAST or ACCURATE (got "$(CDR)"))
endif
ifeq ($(filter 0 1,$(POL)),)
  $(error POL must be 0 or 1 (got "$(POL)"))
endif
ifeq ($(POL)$(EP)$(IFACE),1rtlserial)
else ifeq ($(POL),1)
  $(error POL=1 needs our MAC on our PHY: EP=rtl IFACE=serial (the EP model behind it does not drive RxPolarity))
endif
ifneq ($(PPM),0)
  ifeq ($(if $(filter phy,$(IFACE)),1,$(if $(filter rtlserial,$(EP)$(IFACE)),1)),)
    $(error PPM needs our PHY on the line: IFACE=phy, or EP=rtl IFACE=serial)
  endif
endif
ifeq ($(SSC),1)
  ifneq ($(EP)$(IFACE),rtlserial)
    $(error SSC=1 needs our EP on the serial line: EP=rtl IFACE=serial)
  endif
  ifneq ($(PPM),0)
    $(error SSC=1 is a common clock: PPM must be 0)
  endif
  SSC_SV       = ../2.rtl/1.phy/2.openSERDES_BFM/1.gatemate/1.model/ssc_refclk.sv
  SSC_ARGS     = +ssc_ppm=$(SSC_PPM) +ssc_khz=$(SSC_KHZ) +serdes_pll_loop=1
else ifneq ($(SSC),0)
  $(error SSC must be 0 or 1 (got "$(SSC)"))
endif
ifeq ($(filter none crs nocpl late,$(SIM_FAULT)),)
  $(error SIM_FAULT must be none, crs, nocpl or late (got "$(SIM_FAULT)"))
endif
ifneq ($(SIM_FAULT)$(EP),none$(EP))
  ifneq ($(EP),model)
    $(error SIM_FAULT=$(SIM_FAULT) needs EP=model: the EP model misbehaves)
  endif
endif
ifeq ($(filter 0 1,$(DMA)),)
  $(error DMA must be 0 or 1 (got "$(DMA)"))
endif
ifeq ($(filter 0 1,$(LITEPCIE)),)
  $(error LITEPCIE must be 0 or 1 (got "$(LITEPCIE)"))
endif
ifeq ($(LITEPCIE)$(call TOP_OPT,PLUS_DMA),10)
  $(error LITEPCIE=1 needs top_pkg PLUS_DMA = 1: a copy with it, top-copy.sh)
endif
# TL=1: a shadow of our Transaction Layer beside the EP model
# (models/tl_shadow.sv, bound into tb; tl.f). It gets the RC -> EP TLPs and
# DLLPs the EP model's TL gets (the host's dll_rx_* taps); each of its
# Configuration and I/O completions must match the EP model's, header for
# header. The run ends with "TL SHADOW: PASS" or "TL SHADOW: FAIL"
TL            ?= 0
ifeq ($(TL),1)
  ifneq ($(EP)$(IFACE),modelpipe)
    $(error TL=1 needs EP=model IFACE=pipe: it reads the host's PIPE wrapper's taps)
  endif
  ifneq ($(SIM),verilator)
    $(error TL=1 needs SIM=verilator: tried on it alone)
  endif
  ifneq ($(SIM_FAULT),none)
    $(error TL=1 needs SIM_FAULT=none: the misbehaving EP model's completions differ from our TL's by design)
  endif
  EP_LISTS    += tl.f
  EP_OBJ      := $(EP_OBJ)_tl
else ifneq ($(TL),0)
  $(error TL must be 0 or 1 (got "$(TL)"))
endif
# tb.sv's bar0_soc is a soc_if; EP=model without the TL reads no RTL list that has it
ifeq ($(EP)$(TL),model0)
  EP_LISTS    += ../2.rtl/7.soc/soc_if.filelist
endif
HOST_DEFS      = -DRC_GEN=2 -DA7RC_LITERAL=$(A7RC) $(A7RC_EXPECT) $(if $(filter serial phy,$(IFACE)),-DSIM_SERIAL) \
                 $(if $(filter 0,$(DMA)),-DA7RC_NO_DMA) $(if $(filter 1,$(BAR_HI)),-DA7RC_BAR64_HI) $(if $(filter 1,$(LITEPCIE)),-DEP_LITEPCIE_CSR=$(LITEPCIE_CSR)u) $(IFACE_DEFS) \
                 $(if $(filter 11,$(LITEPCIE)$(call TOP_OPT,PLUS_DMA_TEST)),-DA7RC_EP_CASES='"a7rc_dma_test.h"') \
                 $(if $(filter-out none,$(SIM_FAULT)),-DSIM_FAULT_$(shell echo $(SIM_FAULT) | tr a-z A-Z))
VIP_ENV        = VIP_PATCH=$(BFM)/1.upstream/patches/pcievhost-speed.patch \
                 VPROC_PATCH=$(BFM)/1.upstream/patches/vproc-coroutine.patch \
                 VIP_BUILD=$(HOME)/.cache/opencologne-pcie/vip

# ---- CPU ----------------------------------------------------------------------
#   rtl    (default) the eduBOS5 RTL core, running firmware.hex
#   vproc  VProc at node 0 (models/soc_cpu.VPROC.sv), running the 3.sw firmware
#          compiled for the host (usercode/VUserMain0.cpp calls its main)
#   iss    VProc at node 0, running the rv32 ISS on firmware.elf, with
#          eduBOS5's 2-stage timing (vusermain.cfg)
# Only the module in the soc_top CPU socket changes (SOC_CPU_VPROC).
CPU           ?= rtl
ifneq ($(CPU),rtl)
  ifneq ($(EP),rtl)
    $(error CPU=$(CPU) needs EP=rtl)
  endif
  ifneq ($(call TOP_OPT,PLUS_EDUBOS5),1)
    $(error CPU=$(CPU) needs top_pkg PLUS_EDUBOS5 = 1: a copy with it, top-copy.sh)
  endif
  CPU_SV       = models/soc_cpu.VPROC.sv
  EP_VLT      += +define+SOC_CPU_VPROC $(CPU_SV)
  EP_OBJ      := $(EP_OBJ)_$(CPU)
  FW_DIR       = $(CURDIR)/../3.sw
  ifeq ($(CPU),vproc)
    USER_C    += VUserMain0.cpp
    FW_HOST_C  = fw_pcie fw_main
  else ifeq ($(CPU),iss)
    ISS_C     = VUserMain0.cpp mem_vproc_api.cpp uart.cpp rv32_cache.cpp vuserutils.cpp
    ISSCODEDIR = $(CURDIR)/models/rv32/usercode
    RV32SRC    = $(CURDIR)/vip/rv32/iss/src
    RV32_CPP   = rv32i_cpu_elf rv32_cpu_gdb rv32i_cpu rv32csr_cpu rv32m_cpu rv32a_cpu \
                 rv32f_cpu rv32d_cpu rv32c_cpu rv32zba_cpu rv32zbb_cpu rv32zbs_cpu rv32zbc_cpu
  else
    $(error CPU must be rtl, vproc or iss (got "$(CPU)"))
  endif
endif

# ---- user code ----------------------------------------------------------------
# USER_C: our programs in USRCODEDIR (the EP model, the native CPU). The host,
# openPCIE's VUserMain2.cpp, its spec checker a7rc_check.cpp and its ltssm.c
# (openPCIE_BFM 3.sw),
# the link-training helper, are always compiled with them
USRCODEDIR    ?= $(CURDIR)/usercode
OPTFLAG       ?= -O2 -g
USRSIMFLAGS   ?=

# ---- models -------------------------------------------------------------------
# VIP_DIR: lib/, include/, hdl/ of the VIP; built once, then reused. Found
# once here; exported, so sub-makes and mutants.py's makes take it as it is
ifndef VIP_DIR
  VIP_DIR     := $(shell $(VIP_ENV) bash $(BFM)/4.build/build-vip.sh)
endif
$(if $(VIP_DIR),,$(error build-vip.sh failed))
export VIP_DIR

# ---- sources ------------------------------------------------------------------
# Every simulator reads the same files, the lists below rendered by
# ../4.build/hw_build/filelist.sh into $(OBJDIR)/hdl.f, in this order:
# openPCIE_BFM's models (its package first: the models import it) and the
# VIP's HDL ($(VIP_DIR)/vip.filelist, written by build-vip.sh), the EP's lists
# (EP_LISTS: the design's from ../2.rtl, the test bench's additions), the EP's
# WaveCrux views (VIEW_LISTS), then tb.f. Simulator-specific files stay on the
# command line: ep_sva.sv, tb.sv's glue, the CPU socket, Yosys's cells_sim.v,
# vmain.cpp
FILELIST       = bash $(CURDIR)/../4.build/hw_build/filelist.sh
SERDES_BFM     = ../2.rtl/1.phy/2.openSERDES_BFM/1.gatemate/1.model/bfm.filelist
HDL_LISTS      = $(BFM)/2.rtl/bfm.filelist $(VIP_DIR)/vip.filelist \
                 $(addprefix $(CURDIR)/,$(EP_LISTS) $(VIEW_LISTS) tb.f)
HDL_F          = $(OBJDIR)/hdl.f

# ---- tools --------------------------------------------------------------------
HOST_CC       ?= gcc
HOST_CXX      ?= g++
HOST_AR       ?= ar
VERILATOR     ?= verilator
IVERILOG      ?= iverilog
VVP           ?= vvp
SV2V          ?= sv2v
JHDL          ?= jhdl

CPPSTD         = -std=c++20
INCLPATHS      = -I$(USRCODEDIR) -I$(A7RC_DIR) -I$(VIP_DIR)/include
# OBJ_TAG: a build of its own, in OBJDIR_<tag> (e.g. for other USRSIMFLAGS).
# RUN_DIR: the simulator's working directory for make run (default here),
# with copies of the files it reads there; its FST goes there too
OBJ_TAG       ?=
RUN_DIR       ?= $(CURDIR)
OBJDIR         = $(CURDIR)/obj/$(SIM)$(EP_OBJ)$(if $(filter 1,$(A7RC)),_a7rc)$(if $(filter 1,$(DMA)),_dma)$(if $(filter 1,$(LITEPCIE)),_lp)$(if $(filter 1,$(DUMP)),_dump)$(if $(filter-out none,$(SIM_FAULT)),_fault-$(SIM_FAULT))$(if $(filter-out 0,$(PPM)),_ppm$(PPM))$(if $(filter-out 1,$(RETIME)),_rt$(RETIME))$(if $(filter-out FAST,$(CDR)),_$(CDR))$(if $(filter 1,$(POL)),_pol)$(if $(filter 1,$(SSC)),_ssc)$(if $(filter 0,$(SCRAMBLE)),_noscr)$(if $(filter 1,$(BAR_HI)),_barhi)$(if $(OBJ_TAG),_$(OBJ_TAG))
USERLIB        = $(OBJDIR)/libuser.a

USER_ALL       = $(USER_C) VUserMain2.cpp a7rc_check.cpp ltssm.c

ifeq ($(SIM),verilator)
  DEFS         = -DVPROC_SV -DVPROC -DEXCLUDE_LTSSM
  SIMEXE       = $(OBJDIR)/Vtb
else ifeq ($(SIM),janushdl)
  DEFS         = -DVPROC_SV -DVPROC -DEXCLUDE_LTSSM   # DPI-C, as Verilator
  VPROC_SO     = $(OBJDIR)/VProc.so
  SIMEXE       = $(VPROC_SO) $(ICA_FILES)   # JanusHDL compiles the sources at each run
else ifeq ($(SIM),icarus)
  ICA_INC      = $(dir $(shell command -v $(IVERILOG)))../include/iverilog
  ICA_LIB      = $(dir $(shell command -v $(IVERILOG)))../lib
  DEFS         = -DICARUS -DVPROC -DEXCLUDE_LTSSM -I$(ICA_INC)
  VPROC_SO     = $(OBJDIR)/VProc.vpi
  SIMEXE       = $(OBJDIR)/sim
else
  $(error SIM must be verilator, icarus or janushdl (got "$(SIM)"))
endif
DEFS          += $(HOST_DEFS)

VOBJS          = $(addprefix $(OBJDIR)/, $(patsubst %.cpp,%.o,$(patsubst %.c,%.o,$(notdir $(USER_ALL)))))
VOBJS         += $(addprefix $(OBJDIR)/, $(ISS_C:.cpp=.o) $(FW_HOST_C:=.o))

# CPU=iss: the rv32 ISS library, built from vip/rv32 (with rv32-openpcie.patch)
RV32OBJDIR     = $(OBJDIR)/rv32
RV32LIB        = $(if $(RV32SRC),$(RV32OBJDIR)/librv32.a)
RV32OBJS       = $(addprefix $(RV32OBJDIR)/, $(RV32_CPP:=.o))

# ---- Verilator ----------------------------------------------------------------
# The C/C++ side: our user code (whole-archive, so VProc finds VUserMain<n>),
# then the VProc and pcieVHost libraries
LDLIBS         = -Wl,-whole-archive $(USERLIB) -Wl,-no-whole-archive \
                 $(RV32LIB) -L$(VIP_DIR)/lib -lcosimlnx -lpcielnx \
                 -lpthread -lrt -ldl -rdynamic

# DUMP=1: tb.fst, written natively (Verilator --trace-fst, vvp -fst); depth 3
# reaches the decoder pages, tb.g_rc.u_rc (RC) and tb.g_ep_model.dut.bfm_pcie (EP); tb.vlt keeps the
# upstream models out of it (IFACE=serial: tb_serial.fst, the line; the serial
# host is upstream's, so its ports are not in it; IFACE=phy: tb_phy.fst, the
# line, the PIPE of our PHY and the EP model's page). With EP=rtl: tb_rtl.fst (IFACE=serial: tb_rtl_serial.fst),
# with the EP's decoder pages (wavecrux.f), 6 levels down with IFACE=serial; eduBOS5
# drives its RVFI outputs (RISCV_FORMAL) for the CPU's page
DUMP          ?= 0
ifeq ($(DUMP),1)
  VLTDUMP      = --trace-fst --trace-depth 4 -GDUMP=1 tb.vlt   # depth: + the generate block
  ICADUMP      = -Ptb.DUMP=1
  VVPDUMP      = -fst
  ifeq ($(EP),rtl)
    VLTDUMP    = --trace-fst --trace-depth 7 -GDUMP=1 +define+RISCV_FORMAL tb.vlt
    VIEW_LISTS = wavecrux.f   # after the EP's lists: the views import its packages (Verilator 5.055: USEBEFOREDECL)
  endif
endif

# tb.sv's glue for the modes whose DUT block other modes cannot compile
# (models/tb_glue_*.sv, bound into tb)
TB_GLUE        = $(if $(filter rtl,$(EP)),models/tb_glue_ep_rtl$(if $(filter serial,$(IFACE)),_serial).sv, \
                 $(if $(filter phy,$(IFACE)),models/tb_glue_ep_phy.sv))
EP_VLT        += $(TB_GLUE) $(SSC_SV)
EP_JHDL_SV    += $(TB_GLUE) $(SSC_SV)

# tb.sv's parameters (no macros), name=value; each simulator's way: Verilator
# -G, Icarus -Ptb., JanusHDL -g. DUMP is VLTDUMP's and ICADUMP's (JanusHDL
# dumps with its own --fst)
TB_PARAMS      = PPM=$(PPM) RX_RETIME=$(RETIME) POL_DN=$(POL) SSC=$(SSC) \
                 EP_RTL=$(if $(filter rtl,$(EP)),1,0) \
                 IFACE_SERIAL=$(if $(filter serial phy,$(IFACE)),1,0) \
                 IFACE_PHY=$(if $(filter phy,$(IFACE)),1,0)

# --timing: the test bench and the models use delays and event controls
# CFG_LDFLAGS_VERILATED cleared: a Verilator built with mold links through it
# (-fuse-ld=mold), and mold fails on network shares (fchmod); the default
# linker works everywhere. -j 0: verilate and compile on every core (the
# default is one job); VLT_J=N: N jobs (run-regression.sh, runs side by side)
VLT_J         ?= 0
# main(): vmain.cpp, Verilator's own with the assertions off at the start
# (tb.sv turns them on after the reset)
VMAIN          = $(CURDIR)/../2.rtl/7.soc/sim/vmain.cpp
VLTFLAGS       = --cc --exe --build -j $(VLT_J) -sv --timing --timescale 1ns/10ps --top-module tb -Mdir $(OBJDIR) $(VLTDUMP) \
                 -Wno-fatal -Wno-WIDTH -Wno-lint -Wno-style                     \
                 +define+VPROC_SV +define+VPROC_BYTE_ENABLE                      \
                 $(addprefix -G,$(TB_PARAMS))                                    \
                 -f $(HDL_F) $(EP_VLT) $(EP_CELLS) $(USRSIMFLAGS) $(VMAIN)      \
                 -MAKEFLAGS "--quiet CFG_LDFLAGS_VERILATED="                    \
                 -CFLAGS "$(CPPSTD) -Wno-attributes"                            \
                 -LDFLAGS "$(LDLIBS)"

# ---- Icarus and JanusHDL ------------------------------------------------------
# The same file list, with the timescale first, for files without one (no
# `timescale in RTL). Icarus 14 has no unique/priority if (IEEE
# 1800-2023 12.4.2, iverilog#1820): the files with it are read from copies in
# $(OBJDIR)/ica-src with plain if (the same logic; Icarus does not check the
# uniqueness)
ICA_FILES      = $(OBJDIR)/tb.icarus.f
ICA_SED        = -e 's/\<\(unique0\?\|priority\) if\>/if/g' -e '/^bind /d'
# Nor ?: between values of one enum (iverilog#1703, #18): our RTL uses if/else.
# eduBOS5, a copy of its own repo, keeps its ?: and its inside (iverilog#1092).
# So Icarus reads the core through sv2v, as in the eduBOS5 repo: one .v in
# ica-src. soc_top imports the package for its types: it gets a copy without
# the functions (only the core calls them)
ICA_CPU        = /CPU\.eduBOS5/edubos5\(_pkg\|_alu\|_rf\)\?\.sv$$
ICA_PKG_SED    = -e '/^  function /,/^  endfunction/d'
# Nor bind: tb.sv's glue (models/tb_glue_*.sv, which names all by tb.) is a top of its own
ICA_GLUE       = $(basename $(notdir $(strip $(TB_GLUE))))
ICA_DEFS       = $(if $(filter serial phy,$(IFACE)),+define+CDR_MODEL=$(CDR))
EP_ICA_SV      = $(TB_GLUE) $(SSC_SV)
ICAFLAGS       = -g2012 -DVPROC_BYTE_ENABLE $(addprefix -Ptb.,$(TB_PARAMS)) $(ICADUMP) -s tb \
                 $(foreach g,$(ICA_GLUE),-s $(g) $(if $(filter 1,$(DUMP)),-P$(g).DUMP=1) $(if $(filter 1,$(SSC)),-P$(g).SSC=1)) -c $(ICA_FILES) $(USRSIMFLAGS)

# =============================================================================
# TARGETS
# =============================================================================

.PHONY: all run regress mutants wavecrux wavecrux_run vip objdir clean help FORCE
.DEFAULT_GOAL := all

# CPU=iss: the ISS loads firmware.elf (vusermain.cfg), which git does not
# track: built from 3.sw each time (4.build/sw_build; the tracked firmware.hex
# stays as it is), or a clear stop without the RISC-V GCC. Before the
# simulation, so a missing compiler stops the build at once
ifeq ($(CPU),iss)
ISS_ELF        = $(CURDIR)/../4.build/sw_build/firmware.elf
RISCV_PREFIX  ?= riscv-none-elf-
all: $(ISS_ELF)
$(ISS_ELF): FORCE
	@command -v $(RISCV_PREFIX)gcc > /dev/null || { echo "CPU=iss runs 4.build/sw_build/firmware.elf, built from 3.sw with the RISC-V GCC, but $(RISCV_PREFIX)gcc is not on PATH: add the xPack riscv-none-elf-gcc (3.sw/README.md) or set RISCV_PREFIX"; exit 1; }
	@$(MAKE) -s --no-print-directory -C $(CURDIR)/../4.build/sw_build RISCV_PREFIX=$(RISCV_PREFIX) firmware.elf > /dev/null
endif

all: $(SIMEXE)

$(OBJDIR):
	@mkdir -p $@

# CPU=iss: the ISS integration (models/rv32/usercode) and the rv32 library.
# This rule comes first, so its VUserMain0.o wins over usercode/'s.
ifneq ($(ISS_C),)
$(OBJDIR)/%.o: $(ISSCODEDIR)/%.cpp | $(OBJDIR)
	@$(HOST_CXX) -c -fPIC -MMD -MP $(OPTFLAG) $(CPPSTD) -Wno-write-strings $(DEFS) -I$(ISSCODEDIR) $(INCLPATHS) -I$(RV32SRC) $< -o $@

$(RV32OBJDIR):
	@mkdir -p $@

$(RV32OBJDIR)/%.o: $(RV32SRC)/%.cpp $(wildcard $(RV32SRC)/*.h) | $(RV32OBJDIR)
	@$(HOST_CXX) -c -fPIC -MMD -MP $(OPTFLAG) -I$(RV32SRC) -D_REENTRANT $< -o $@

$(RV32LIB): $(RV32OBJS)
	@rm -f $@
	@$(HOST_AR) cr $@ $(RV32OBJS)
endif

# CPU=vproc: the 3.sw firmware itself, compiled for the host as C++ with
# main() renamed fw_main() for usercode/VUserMain0.cpp to call. Under VPROC,
# CSR_REG32 (csr_regs.h) is a VProc bus cycle.
FW_HOST_FLAGS  = -x c++ -Dmain=fw_main -Wno-volatile -I$(FW_DIR)/common \
                 -I$(CURDIR)/../4.build/csr_build -I$(CURDIR)/../4.build/csr_build/generated-files
FW_HOST_DEPS   = $(FW_DIR)/common/pcie.h $(CURDIR)/../4.build/csr_build/csr_regs.h

$(OBJDIR)/fw_pcie.o: $(FW_DIR)/common/pcie.c $(FW_HOST_DEPS) | $(OBJDIR)
	@$(HOST_CXX) -c -fPIC -MMD -MP $(OPTFLAG) $(CPPSTD) $(FW_HOST_FLAGS) $(DEFS) $(INCLPATHS) $< -o $@

$(OBJDIR)/fw_main.o: $(FW_DIR)/EP/main.c $(FW_HOST_DEPS) | $(OBJDIR)
	@$(HOST_CXX) -c -fPIC -MMD -MP $(OPTFLAG) $(CPPSTD) $(FW_HOST_FLAGS) $(DEFS) $(INCLPATHS) $< -o $@

$(OBJDIR)/%.o: $(USRCODEDIR)/%.c | $(OBJDIR)
	@$(HOST_CC) -c -fPIC -MMD -MP $(OPTFLAG) $(DEFS) $(INCLPATHS) $< -o $@

$(OBJDIR)/%.o: $(USRCODEDIR)/%.cpp | $(OBJDIR)
	@$(HOST_CXX) -c -fPIC -MMD -MP $(OPTFLAG) $(CPPSTD) -Wno-write-strings $(DEFS) $(INCLPATHS) $< -o $@

# The host: the model, its checker and its ltssm.c (openPCIE_BFM 3.sw), without
# LTSSM_ABBREVIATED, as openPCIE compiles them (the model sets its own
# Polling count)
$(OBJDIR)/VUserMain2.o: $(A7RC_DIR)/VUserMain2.cpp $(A7RC_DIR)/a7rc_check.h | $(OBJDIR)
	@$(HOST_CXX) -c -fPIC -MMD -MP $(OPTFLAG) $(CPPSTD) -Wno-write-strings $(DEFS) $(INCLPATHS) $< -o $@

$(OBJDIR)/a7rc_check.o: $(A7RC_DIR)/a7rc_check.cpp $(A7RC_DIR)/a7rc_check.h | $(OBJDIR)
	@$(HOST_CXX) -c -fPIC -MMD -MP $(OPTFLAG) $(CPPSTD) -Wno-write-strings $(DEFS) $(INCLPATHS) $< -o $@

$(OBJDIR)/ltssm.o: $(LTSSM_DIR)/ltssm.c | $(OBJDIR)
	@$(HOST_CC) -c -fPIC -MMD -MP $(OPTFLAG) $(DEFS) $(INCLPATHS) $< -o $@

$(USERLIB): $(VOBJS)
	@rm -f $@
	@$(HOST_AR) cr $@ $(VOBJS)

# Another VIP (another VIP_DIR, also back to an older one): the user objects
# again. vip.ref holds the VIP_DIR they were built with, rewritten on a change
$(OBJDIR)/vip.ref: FORCE | $(OBJDIR)
	@[ "$$(cat $@ 2>/dev/null)" = "$(VIP_DIR)" ] || echo "$(VIP_DIR)" > $@
$(VOBJS): $(OBJDIR)/vip.ref
# ... and top_pkg's options (TOP_DEFS): top.defs holds those they were built with
$(OBJDIR)/top.defs: FORCE | $(OBJDIR)
	@[ "$$(cat $@ 2>/dev/null)" = "$(strip $(TOP_DEFS))" ] || echo "$(strip $(TOP_DEFS))" > $@
$(VOBJS): $(OBJDIR)/top.defs

# The sources of this build (HDL_LISTS, rendered), rewritten only when they
# change
$(HDL_F): FORCE | $(OBJDIR)
	@$(FILELIST) $(HDL_LISTS) > $@.new && { cmp -s $@.new $@ && rm -f $@.new || mv -f $@.new $@; }

ifeq ($(SIM),verilator)
# Verilator decides itself what to rebuild; always ask it
$(SIMEXE): $(USERLIB) $(RV32LIB) $(HDL_F) FORCE
	@for l in $(USERLIB) $(RV32LIB); do [ $$l -nt $@ ] && rm -f $@; done; true   # Verilator's make does not track them
	@$(VERILATOR) $(VLTFLAGS)
else
ifeq ($(SIM),janushdl)
# DPI-C: the Linux build of the models, as for Verilator (LDLIBS)
$(VPROC_SO): $(USERLIB) $(RV32LIB)
	@$(HOST_CXX) -shared -fPIC -pthread -o $@ $(LDLIBS)
else
$(VPROC_SO): $(USERLIB) $(RV32LIB)
	@$(HOST_CXX) -shared -fPIC -pthread -rdynamic -o $@ \
	    -Wl,-whole-archive $(USERLIB) -Wl,-no-whole-archive $(RV32LIB) -Wl,-whole-archive -L$(VIP_DIR)/lib -lpcieica -lcosimica -Wl,-no-whole-archive \
	    -L$(ICA_LIB) -lvpi -lrt -ldl
endif

# JanusHDL reads the list at each run, also from obj/regress/<seed>/: full paths
$(ICA_FILES): $(HDL_F) FORCE | $(OBJDIR)
	@{ echo '+timescale+1ns/10ps'; $(if $(filter icarus,$(SIM)),$(foreach d,$(ICA_DEFS),echo $(d);)) \
	  cat $(HDL_F); \
	  $(if $(filter janushdl,$(SIM)),$(foreach f,$(EP_JHDL_SV),echo $(CURDIR)/$(f);)) \
	  $(if $(filter icarus,$(SIM)),$(foreach f,$(EP_ICA_SV),echo $(CURDIR)/$(f);)) \
	  $(if $(EP_CELLS),echo $(EP_CELLS);) } > $@
ifeq ($(SIM),icarus)
	@mkdir -p $(OBJDIR)/ica-src; \
	cpu=$$(grep '$(ICA_CPU)' $@); \
	if [ -n "$$cpu" ]; then \
	  v=$(OBJDIR)/ica-src/edubos5.v; p=$$(grep '/edubos5_pkg\.sv$$' $@); c=$(OBJDIR)/ica-src/edubos5_pkg.sv; \
	  $(SV2V) $(filter -D%,$(USRSIMFLAGS)) $$cpu > $$v || exit 1; sed $(ICA_PKG_SED) $$p > $$c; \
	  sed -i -e "s#^$$p\$$#$$c#" -e "s#^.*/edubos5\.sv\$$#$$v#" -e '\#/edubos5_\(alu\|rf\)\.sv$$#d' $@; \
	fi; \
	for f in $$(grep -E '\.s?v$$' $@); do \
	  if grep -q -E '\<(unique0?|priority) if\>|^bind ' $$f; then \
	    c=$(OBJDIR)/ica-src/$$(basename $$f); sed $(ICA_SED) $$f > $$c; sed -i "s#^$$f\$$#$$c#" $@; \
	  fi; \
	done
endif

ifeq ($(SIM),icarus)
$(SIMEXE): $(VPROC_SO) $(ICA_FILES) FORCE
	@$(IVERILOG) -o $@ $(ICAFLAGS)
endif
endif

FORCE:

ifeq ($(SIM),verilator)
SIM_CMD        = $(SIMEXE) $(SIM_ARGS) $(INIT_ARGS) $(SSC_ARGS)
else ifeq ($(SIM),icarus)
SIM_CMD        = $(VVP) -n -M $(OBJDIR) -m VProc $(SIMEXE) $(VVPDUMP) $(SSC_ARGS)
else
# DUMP=1: JanusHDL's own --fst, every signal
# --xprop merge: an if or a case on X runs every branch and merges the
# results, and the run lists where that happened. --strict: code IEEE 1800
# forbids is an error, also where its meaning is clear (without it: a
# warning, simulated as written)
SIM_CMD        = $(JHDL) --top tb --xprop merge --strict +define+VPROC_BYTE_ENABLE $(addprefix -g,$(TB_PARAMS)) -f $(ICA_FILES) \
                 --sv-lib $(VPROC_SO) $(if $(filter 1,$(DUMP)),--fst $(WCX_FST)) $(USRSIMFLAGS) $(SSC_ARGS)
endif

# vusermain.cfg into another directory (>): its ISS ELF path (-t) made absolute
CFG_TO         = sed -E 's|( -t +)([^/ ][^ ]*)|\1$(CURDIR)/\2|' $(CURDIR)/vusermain.cfg >

# RUN_DIR other than here: made, with its inputs, and entered
RUN_D          = $(abspath $(RUN_DIR))
RUN_IN         = $(if $(filter-out $(CURDIR),$(RUN_D)),mkdir -p $(RUN_D)/hex && \
                 cp hex/ContDisps.hex $(RUN_D)/hex/ && $(CFG_TO) $(RUN_D)/vusermain.cfg && cd $(RUN_D) &&)

run: all
	@$(if $(filter verilator,$(SIM)),echo "INIT_SEED=$(INIT_SEED)")
	@cd $(CURDIR) && $(RUN_IN) $(FW_IN) A7RC_SEED=$(SEED) $(SIM_CMD); s=$$?; $(FW_OUT) exit $$s

# The tester over seeds 1 to SEEDS, each in REGRESS_DIR/<seed>/, so seeds can
# run side by side (openPCIE_BFM 4.build/regress.sh). PL.SPEED and PL.EIOS are listed apart:
# our EP and the EP model are Gen1, so no seed changes the speed. regress.sh
# copies its inputs from the directory it starts in: REGRESS_DIR.in, made here
regress: all
	@$(if $(filter verilator,$(SIM)),echo "INIT_SEED=$(INIT_SEED)")
	@i=$(abspath $(REGRESS_DIR)).in; rm -rf $$i && mkdir -p $$i/hex && cp hex/ContDisps.hex $$i/hex/ && $(CFG_TO) $$i/vusermain.cfg && \
	cd $$i && $(FW_IN) REGRESS_NA="PL.SPEED PL.EIOS" bash $(BFM)/4.build/regress.sh $(SEEDS) $(REGRESS_JOBS) $(REGRESS_S) $(REGRESS_TRIES) \
	    $(REGRESS_QUIET) $(abspath $(REGRESS_DIR)) "vusermain.cfg firmware.hex" -- $(SIM_CMD); s=$$?; $(FW_OUT) \
	$(if $(filter fail,$(REGRESS_DUMP)),for d in $(abspath $(REGRESS_DIR))/*/; do [ ! -e $$d/failed ] || \
	    $(MAKE) -C $(CURDIR) --no-print-directory wavecrux SEED=$$(basename $$d) WCX_OPEN=0 WCX_DIR=$(abspath $(REGRESS_DIR))-wavecrux; done;) exit $$s

# One seed with its waveform, opened in WaveCrux at the first violation
wavecrux:
	@$(MAKE) --no-print-directory DUMP=1 wavecrux_run

wavecrux_run: all
	@d=$(abspath $(WCX_DIR))/$(SEED); rm -rf $$d; mkdir -p $$d/hex; cp hex/ContDisps.hex $$d/hex/; \
	$(CFG_TO) $$d/vusermain.cfg; \
	cd $$d && $(FW_IN) A7RC_SEED=$(SEED) $(SIM_CMD) > run.log 2>&1; \
	echo "seed $(SEED): $$(grep -a -m1 'RC MODEL RESULT' $$d/run.log), $$d/$(WCX_FST)"; \
	$(if $(filter 1,$(WCX_OPEN)),python3 $(BFM)/4.build/wavecrux.py $$d/$(WCX_FST) $$d/run.log $(WCX_SIGNALS),echo "  open it: make wavecrux SEED=$(SEED)")

# The checker against broken endpoint models (EP=model, at the PIPE), each in
# obj/mutants/<name>/: each must fail the rule it breaks (openPCIE_BFM
# 4.build/mutants.py). Our EP model is Gen1: the PL.EIOS mutants are n/a. The
# Hot Reset stage runs (HOT_RESET=1): DL.DOWN and CFG.RESET need a link down.
# bme-dma needs DMA=1: without it the RC build has no bme-dma case
MUTANT_JOBS   ?= 3
mutants:
	@python3 $(BFM)/4.build/mutants.py --jobs $(MUTANT_JOBS) --out obj/mutants --need idle-to=IDLE_TO=1 --need perst=PERST=1 --need noise=NOISE=20 --need bme-dma="DMA=1 A7RC_CASE=bme-dma" -- run EP=model IFACE=pipe SIM=$(SIM) HOT_RESET=1

# For run-regression.sh: the VIP built, and its directory; the build directory
vip:
	@echo $(VIP_DIR)

objdir:
	@echo $(OBJDIR)

help:
	@echo "make [SIM=verilator|icarus|janushdl] [EP=model|rtl] [IFACE=pipe|serial|phy]   build the models and the simulation (JanusHDL 0.34.0 or later for EP=rtl)"
	@echo "make IFACE=phy run                 the EP model behind our PHY (phy_top, PIPE logic, SerDes BFM), the host on the serial line"
	@echo "make A7RC=1 run                    literal host: only what the lab RC sends (default: the tester, also back to back)"
	@echo "make EP=rtl SCRAMBLE=0 run         the RC sets Disable Scrambling at the PIPE; our EP must stop scrambling (#10)"
	@echo "make EP=rtl BAR_HI=1 run           a 64-bit BAR2 (top_pkg BAR2_PF) placed above 4 GB: 4-DW requests to it"
	@echo "make DMA=1 run                     the tester also runs its EP DMA stage, on the EP model (our EP's DMA: LITEPCIE=1)"
	@echo "make EP=rtl LITEPCIE=1 run         the tester's LitePCIe stage: a model of the driver and dma_test on our DMA (top_pkg PLUS_DMA = 1)"
	@echo "make SEED=N run                    the tester's random stimulus with seed N (default 1), no rebuild"
	@echo "make SOAK=N run                    the tester's read soak: N 1-DW reads at the highest rate (default 0, off), no rebuild"
	@echo "make EP=rtl LOCK_TO=1 USRSIMFLAGS=-GRUN_SIM_US=40000 run   the RC's TS1s broken for 24 ms: our EP must go to Configuration, LinkUp held (#46)"
	@echo "make EP=rtl NO_SKP=1 run           the RC stops its SKP Ordered Sets: our EP must go to Recovery by itself (#48)"
	@echo "make EP=rtl IDLE_TO=1 run          the RC withholds Idle data in Recovery.Idle: our EP must time out to RcvrLock (#34)"
	@echo "make EP=rtl IFACE=serial SSC=1 run a spread-spectrum REFCLK, common clock (SSC_PPM, SSC_KHZ): the SerDes PLL must not slip (#82)"
	@echo "make regress SEEDS=N               the tester over seeds 1 to N (default 10), in REGRESS_DIR/<seed>/ (default obj/regress)"
	@echo "make mutants                       the checker against broken EP models: each must fail its rule"
	@echo "    REGRESS_JOBS=J                 J seeds side by side (default 1); REGRESS_QUIET=0 keeps the packet display"
	@echo "    REGRESS_DUMP=fail              dump every failing seed (REGRESS_DIR-wavecrux/<seed>/)"
	@echo "make wavecrux SEED=N               seed N with its waveform (WCX_DIR/N/, default obj/wavecrux), in WaveCrux at the first violation (--wcp-port 54321)"
	@echo "make EP=rtl CPU=vproc|iss run      the SOC CPU: native firmware or the rv32 ISS (default CPU=rtl, eduBOS5)"
	@echo "make [SIM=verilator|icarus|janushdl] run   build and run"
	@echo "make DUMP=1 run                    also write tb.fst (WaveCrux: tb.DLL-PIPE.wavecrux)"
	@echo "make EP=rtl DUMP=1 run             also write tb_rtl.fst, the EP's layers (WaveCrux: tb_rtl.*.wavecrux)"
	@echo "make clean                         remove obj/"
	@echo "make OBJ_TAG=T RUN_DIR=D run       a build of its own (OBJDIR_T), run in D: runs side by side (run-regression.sh)"
	@echo "USER_C, USRCODEDIR, OPTFLAG, USRSIMFLAGS (extra simulator flags) can be overridden"

clean:
	@rm -rf $(CURDIR)/obj

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        April 2025
# -----------------------------------------------------------------------------

# Header dependencies of the user objects (-MMD -MP)
-include $(wildcard $(OBJDIR)/*.d)
