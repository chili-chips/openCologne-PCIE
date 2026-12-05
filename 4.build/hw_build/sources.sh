# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   The RTL file lists, one place for run-lint.sh, run-format.sh and
#   run-synth.sh. Source it, then call a function with the 2.rtl directory:
#
#     own_rtl <2.rtl>         our own RTL: what run-format.sh formats
#     design_rtl <2.rtl> <csr generated-files dir> [sim]
#                             every file of top, in compile order: packages,
#                             interfaces, then modules. The SerDes
#                             (ccfpga_serdes): ccfpga_serdes.SYNTH.sv, CC_SERDES
#                             for the chip; with "sim", the opensource SerDes BFM
#                             instead.
#==========================================================================

own_rtl() {
  local r=$1
  echo "$r"/5.tlp/*.sv "$r"/6.trn_bridge/*.sv "$r"/7.soc/*.sv "$r"/8.dma/*.sv \
       "$r"/1.phy/phy_top.sv "$r"/*.sv \
       "$r"/2.pipe/*.sv "$r"/3.mac/*.sv \
       "$r"/4.dll/*.sv
}

design_rtl() {
  local r=$1 g=$2 e=$1/7.soc/CPU.eduBOS5 p=$1/2.pipe m=$1/3.mac d=$1/4.dll
  # packages
  echo "$r"/top_pkg.sv "$r"/2.pipe/pipe_pkg.sv "$r"/3.mac/mac_pkg.sv "$r"/4.dll/dll_pkg.sv "$r"/5.tlp/trn_pkg.sv "$r"/5.tlp/tl_pkg.sv "$r"/6.trn_bridge/axis_pkg.sv "$g"/csr_pkg.sv "$e"/edubos5_pkg.sv
  # interfaces
  echo "$r"/6.trn_bridge/axis_if.sv "$r"/5.tlp/trn_tx_if.sv "$r"/5.tlp/trn_rx_if.sv "$r"/5.tlp/cfg_if.sv "$r"/7.soc/mem_if.sv "$r"/7.soc/rvfi_if.sv \
       "$p"/pipe_if.sv "$m"/mac_if.sv "$d"/dll_if.sv
  # modules: ours, the generated CSRs, eduBOS5, the PIPE,
  # MAC and DLL
  echo "$r"/top.sv "$r"/pcie_top.sv "$r"/clk_rst_gen.sv "$r"/pcie_core.sv "$r"/link_counters.sv "$r"/5.tlp/pio_bar2.sv "$r"/5.tlp/tl_top.sv \
       "$r"/1.phy/phy_top.sv
  echo "$r"/5.tlp/tlp_rx.sv "$r"/5.tlp/tlp_queue.sv \
       "$r"/5.tlp/tlp_rx_dispatch.sv "$r"/5.tlp/config_space.sv "$r"/5.tlp/cpl_gen.sv \
       "$r"/5.tlp/tlp_tx.sv
  echo "$r"/8.dma/dma_top.sv "$r"/8.dma/dma_rx_split.sv "$r"/8.dma/dma_csr.sv "$r"/8.dma/dma_table.sv "$r"/8.dma/dma_splitter.sv "$r"/8.dma/dma_reader.sv "$r"/8.dma/dma_tags.sv "$r"/8.dma/dma_writer.sv "$r"/8.dma/dma_fifo.sv "$r"/8.dma/dma_tx.sv
  echo "$r"/6.trn_bridge/trn_top.sv "$r"/6.trn_bridge/trn_rx.sv "$r"/6.trn_bridge/trn_tx.sv "$r"/6.trn_bridge/trn_tx_throttle.sv
  echo "$r"/7.soc/soc_top.sv "$r"/7.soc/soc_csr.sv "$g"/csr.sv
  echo "$e"/edubos5.sv "$e"/edubos5_alu.sv "$e"/edubos5_rf.sv
  ls "$p"/*.sv | grep -v -E '_(if|pkg)\.sv'
  ls "$m"/*.sv | grep -v -E '_(if|pkg)\.sv'
  ls "$d"/*.sv | grep -v -E '_(if|pkg)\.sv'
  if [ "${3:-}" = sim ]; then
    echo "$r"/1.phy/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes_pkg.sv "$r"/1.phy/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes.BFM.sv
  else
    echo "$r"/1.phy/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes.SYNTH.sv
  fi
}

# GateMate primitives for read_slang, as blackboxes: Yosys's (Cologne Chip's)
# cells_bb.v, plus those Yosys has only as simulation models in cells_sim.v,
# CC_BUFG and CC_FIFO_40K (its ports and parameters); synth_gatemate maps them
# to the real cells.   usage: gatemate_bb <yosys datdir>
gatemate_bb() {
  cat "$1/gatemate/cells_bb.v"
  printf '(* blackbox *)\nmodule CC_BUFG (input I, output O);\nendmodule\n'
  printf '(* blackbox *)\n'
  sed -n '/^module CC_FIFO_40K/,/^\tinteger i, k;/p' "$1/gatemate/cells_sim.v" | sed '$d'
  printf 'endmodule\n'
}

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 18, 2026
# -----------------------------------------------------------------------------
