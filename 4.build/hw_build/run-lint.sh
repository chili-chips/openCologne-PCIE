#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Lint of the RTL of top (sources.sh). The phases, their rules, the waivers
#   and the exit status are qa-kit's (qa-kit/lint/lint-lib.sh, the same engine
#   in openPCIE, eduBOS5 and wireguard-fpga); this file is our configuration of
#   it, plus two phases of our own:
#
#     tags verilator yosys reset init ram iob strobe checkrtl slang verible
#                the kit's phases. reset and strobe also check eduBOS5 alone
#                with the options no SoC build sets (RV32M, the counters).
#                checkrtl: the GateMate hard macros CC_SERDES and CC_FIFO_40K
#                are plain RTL (checkrtl_models), the clocks of top.M2.sdc are
#                the reference of rule sdc, top must have 2 clock domains
#     compat     Verilator --lint-only -Wall on trn_compat, which is not under
#                top (user logic written for TRN; the TL bench uses it): its
#                own findings and errors
#     bench      Verilator --lint-only -Wall on each block bench (2.rtl/*/sim,
#                2.rtl/8.dma/test/sim), with the defines it runs with: signals
#                of the bench declared or written but never read (UNUSED*, not
#                single bits), and errors. The benches build with -Wno-lint, so
#                only this phase sees them. Always the sim view of the RTL
#
#   No Vivado phases: GateMate has no Vivado; checkrtl checks the crossings.
#
#   usage:  bash run-lint.sh [phase ...]    default: all phases
#           VIEW=sim bash run-lint.sh        the simulation view of phy_top (the
#                                            SerDes BFM); the netlist phases do
#                                            not apply (default chip: SYNTHESIS)
#           VIEW=litex bash run-lint.sh      litepcie_gatemate, the EP for LiteX
#                                            (7.litex), with SYNTHESIS defined
#
#   The SerDes BFM (ccfpga_serdes.BFM.sv, ccfpga_serdes_pkg.sv) is a
#   behavioural model, not RTL; the synthesis wrapper ccfpga_serdes.SYNTH.sv is
#   RTL and is linted like ours. Tools, work directory and waivers:
#   qa-kit/lint/lint-lib.sh; a phase whose tool is missing fails the run
#   (LINT_ALLOW_SKIP=1 accepts it for a partial local check, never in CI).
#==========================================================================

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
. "$HERE/sources.sh"
. "${QA_KIT:-$REPO/qa-kit}/lint/lint-lib.sh"

MODEL=2.rtl/1.phy/2.openSERDES_BFM/1.gatemate/1.model
LINT_VIEWS="chip sim litex"
LINT_CHIP_VIEWS="chip litex"
LINT_DEFINES_litex=SYNTHESIS
case ${VIEW:-chip} in
  litex) LINT_TOPS=${LINT_TOPS-litepcie_gatemate} ;;
  *)     LINT_TOPS=${LINT_TOPS-top} ;;
esac
CHIP_TOPS="top litepcie_gatemate"
RAM_FAMILIES=gatemate
LINT_CHECKRTL_MIN_CLOCKS=2
# eduBOS5's store data: taken by the SOC only on its write strobe (a copy of
# eduBOS5, kept out of its RTL; ours carry (* checkrtl_data *))
LINT_CHECKRTL_DATA='*.cpu.dmem_wdat'
LINT_PATH_RE='2\.rtl|4\.build'
LINT_EXTRA_PHASES="compat bench"
# the generated CSRs; the stubs (.v)
LINT_THIRD_PARTY='csr_build/|\.v$'
# the SerDes model's ports are those of the synthesis wrapper
LINT_PORTS_ONLY=$MODEL/ccfpga_serdes.BFM.sv
# --timescale: the Cologne Chip code sets one, our RTL does not (no delays)
LINT_VL_ARGS="--timescale 1ns/10ps"
LINT_VLT='lint_off -file "*/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes.BFM.sv"
lint_off -file "*/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes_pkg.sv"
// the synthesis wrapper'"'"'s serial and termination outputs: CC_SERDES has no such
// pin (the chip drives its own pads), so they stay unconnected
lint_off -rule UNDRIVEN -file "*/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes.SYNTH.sv" -match "*SERIO*"
// top'"'"'s SerDes nets: no chip pin; the test bench drives and reads them by hierarchy
lint_off -rule UNDRIVEN -file "*2.rtl/top.sv" -match "*'"'"'refclk'"'"'*"
lint_off -rule UNDRIVEN -file "*2.rtl/top.sv" -match "*'"'"'ser_rx?'"'"'*"
lint_off -rule UNUSEDSIGNAL -file "*2.rtl/top.sv" -match "*'"'"'ser_tx?'"'"'*"
// the same nets in litepcie_gatemate (VIEW=litex), which has them as top does
lint_off -rule UNDRIVEN -file "*2.rtl/litepcie_gatemate.sv" -match "*'"'"'refclk'"'"'*"
lint_off -rule UNDRIVEN -file "*2.rtl/litepcie_gatemate.sv" -match "*'"'"'ser_rx?'"'"'*"
lint_off -rule UNUSEDSIGNAL -file "*2.rtl/litepcie_gatemate.sv" -match "*'"'"'ser_tx?'"'"'*"'

# the files of a top: top (the SerDes wrapper, or the BFM in the sim view),
# litepcie_gatemate (VIEW=litex)
top_rtl() {
  case $2 in
    top) if [ "${VIEW:-chip}" = sim ]; then design_rtl "$1" sim; else design_rtl "$1"; fi ;;
    litepcie_gatemate) litex_rtl "$1" ;;
    *) return 1 ;;
  esac
}

# the GateMate primitives (sources.sh), from the Yosys library
lint_bb_extra() { gatemate_bb "$1"; }

# rule sdc: the clocks of run-pnr.sh's default board (EVB has the same)
top_sdc() { echo "$HERE/top.M2.sdc"; }
top_sdc_cat() { cat "$HERE/top.M2.sdc"; }

# the work copy: the RTL and its file lists, the SerDes model, the generated
# CSRs, the firmware image
lint_copy() {
  rm -rf "$W/2.rtl" "$W/4.build" || return 1
  (cd "$REPO" && cp -r --parents 2.rtl/*.sv 2.rtl/*.filelist 2.rtl/*/*.filelist 2.rtl/sim 2.rtl/1.phy/phy_top.sv \
     "$MODEL" \
     2.rtl/2.pipe/*.sv 2.rtl/2.pipe/sim/*.sv 2.rtl/3.mac/*.sv 2.rtl/3.mac/sim/*.sv 2.rtl/4.dll/*.sv 2.rtl/4.dll/sim/*.sv \
     2.rtl/5.tlp 2.rtl/6.trn_bridge 2.rtl/7.soc 2.rtl/8.dma 4.build/csr_build/generated-files/csr_pkg.sv \
     4.build/csr_build/generated-files/csr.sv "$W/") &&
    cp "$REPO/4.build/sw_build/firmware.hex" "$W/"
}

# eduBOS5 alone with RV32M (in RTL) and the counters, for reset and strobe
edubos5_netlist() {  # $1 log; none when the tops have no eduBOS5
  [ -s reset.cpu.json ] && return 0
  local sv
  sv=$(echo $ALL | tr ' ' '\n' | grep '/CPU\.eduBOS5/' | tr '\n' ' ')
  [ -n "${sv// /}" ] || return 0
  "$YOSYS" $YOSYS_ARGS -q -l "$1" -p "read_slang --top edubos5 -G PLUS_HW_MUL=1 -G PLUS_COUNTERS=1 $sv; \
      hierarchy -check -top edubos5; proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean; \
      write_json reset.cpu.json" >/dev/null 2>&1 && [ -s reset.cpu.json ]
}
lint_hook_reset() {
  edubos5_netlist reset.cpu.log || return 1
  [ -s reset.cpu.json ] || return 0
  "$PYTHON" "$KIT_LINT/run-lint-reset.py" reset.cpu.json >> reset.out 2>> reset.log
}
lint_hook_strobe() {
  edubos5_netlist strobe.cpu.log || return 1
  [ -s reset.cpu.json ] || return 0
  STROBE_TOKENS="${LINT_STROBE_TOKENS:-}" "$PYTHON" "$KIT_LINT/run-lint-strobe.py" reset.cpu.json \
    >> strobe.out 2>> strobe.log
}

vlt_file() {  # the Verilator waivers of the verilator phase
  { echo '`verilator_config'
    echo 'lint_off -file "*bb.sv"'
    printf '%s\n' "$LINT_VLT"
  } > "$1"
}

# compat shares the verilator phase's waivers (run-lint-waivers.txt): the
# same tool on the same RTL, trn_compat as the top
eval "$(declare -f waivers | sed '1s/^waivers/kit_waivers/')"
waivers() {
  local rc=0
  kit_waivers "$1" || rc=1
  if [ "$1" = compat ]; then
    kit_waivers verilator | sed 1d
    [ "${PIPESTATUS[0]}" -eq 0 ] || rc=1
  fi
  return $rc
}

# trn_compat on its own, with the design of the view: its own findings
run_compat() {
  have "$VERILATOR" || { skip compat "$VERILATOR not found"; return; }
  bb || { failed compat "no vendor stubs"; return; }
  local compat
  compat=$(compat_rtl 2.rtl | tr '\n' ' ')
  [ -n "${compat// /}" ] || { failed compat "the file list does not render"; return; }
  vlt_file compat.vlt
  "$VERILATOR" --lint-only -Wall -Wno-fatal --timing $LINT_VL_ARGS --top-module trn_compat \
    $VL_DEFS $VL_INC compat.vlt bb.sv $ALL $compat > compat.log 2>&1
  local rc=$?
  found compat < <(grep -E '^%Error|^%Warning-[A-Z0-9_]+: 2\.rtl/5\.tlp/trn_compat\.sv:' compat.log)
  exit_check compat $rc
}

# The block benches, each with the defines its run script gives it. Sources:
# the sim view of the RTL (with the DMA blocks, 8.dma: top leaves them out
# while PLUS_DMA is 0, so their RTL findings count here), trn_compat, the
# WaveCrux views, and the bench directory's helpers
BENCHES="tb_pipe:
tb_ltssm:
tb_mac:
tb_dll_phy:
tb_dll_wavecrux:
tb_dll_rx:
tb_retry:
tb_clk_rst_gen:
tb_tlp_rx:
tb_tlp_tx:
tb_tl_top:
tb_cpl_gen:
tb_msi_doorbell:
tb_hw_pio:
tb_link_counters:
tb_soc:
tb_dma_tags:
tb_dma_split:
tb_dma_tx:
tb_dma_table:
tb_dma_loop:
tb_dma_csr:
tb_dma_spi_tap:
tb_dma_frame:"
run_bench() {
  have "$VERILATOR" || { skip bench "$VERILATOR not found"; return; }
  bb || { failed bench "no vendor stubs"; return; }
  local sv_sim shared compat rc=0 n=0 top defs tb dir
  sv_sim=$(design_rtl 2.rtl sim | tr '\n' ' ')
  shared=$(render_rtl 2.rtl 2.rtl/sim/sim.filelist | tr '\n' ' ')
  compat=$(compat_rtl 2.rtl | tr '\n' ' ')
  [ -n "$sv_sim" ] && [ -n "$shared" ] && [ -n "$compat" ] || { failed bench "the file lists do not render"; return; }
  : > bench.log
  while IFS=: read -r top defs; do
    tb=$(ls 2.rtl/*/sim/$top.sv 2.rtl/*/*/sim/$top.sv 2>/dev/null | head -1)
    [ -n "$tb" ] || { failed bench "$top.sv not found"; return; }
    dir=$(dirname "$tb")
    n=$((n + 1))
    echo "-- $top $defs" >> bench.log
    "$VERILATOR" --lint-only -Wall -Wno-fatal --timing --timescale 1ns/10ps --top-module "$top" $defs -I"$MODEL" \
      bb.sv $sv_sim $shared $compat 2.rtl/7.soc/CPU.eduBOS5/wavecrux/*.sv \
      $(ls "$dir"/*.sv | grep -v '/tb_') "$tb" >> bench.log 2>&1 || rc=1
  done <<< "$BENCHES"
  # the benches' own files only: the RTL's findings are the verilator phase's
  found bench < <(grep -E '^%Error|^%Warning-UNUSED[A-Z]*: 2\.rtl/([^/]+/){0,2}(sim|3\.sim)/|^%Warning-[A-Z]+: 2\.rtl/8\.dma/(test/)?[^/]+\.sv' bench.log |
                  grep -v -E ': Bits of [a-z ]*are not used:')
  exit_check bench $rc
  [[ ${RESULT[bench]} == FAILED* ]] || RESULT[bench]="${RESULT[bench]} ($n bench builds)"
}

lint_main "$@"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 18, 2026
# -----------------------------------------------------------------------------
