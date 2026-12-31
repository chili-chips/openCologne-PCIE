#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   The DMA test (Verilator): generator and checker against the host's own
#   model (6.test/1.sw/host/dma_frame.h), each fault kind planted.
#
#   usage: bash run-frame.sh [--dump] [--nologos] [--seed N] [--phases N] [--mutant N]
#     --nologos   top_pkg with DMA_TEST_LOGOS = 0: no logos' ROM
#     --mutant N  plant mutant N (1-16) in a copy of the RTL: it must fail
#==========================================================================

set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "${HERE}/../../.." && pwd)"
HOST="$(cd "${RTL}/../6.test/1.sw/host" && pwd)"

BUILD="${SERDES_BUILD_DIR:-$HOME/.cache/opencologne-pcie}/dma_frame"

VERILATOR=${VERILATOR:-verilator}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
# Cologne Chip's models of the GateMate cells, in Yosys: CC_FIFO_40K (dma_fifo)
CELLS_SIM="$("${YOSYS_CONFIG}" --datdir)/gatemate/cells_sim.v"

DUMP=""
LOGOS=1
SEED=1
PHASES=40
MUTANT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dump)    DUMP="-DDUMP --trace-fst" ;;
    --nologos) LOGOS=0 ;;
    --seed)    shift; SEED="$1" ;;
    --phases)  shift; PHASES="$1" ;;
    --mutant)  shift; MUTANT="$1" ;;
    -h|--help) echo "usage: $0 [--dump] [--nologos] [--seed N] [--phases N] [--mutant N]"; exit 0 ;;
    *) echo "unknown option: $1"; exit 1 ;;
  esac
  shift
done

[ $LOGOS = 0 ] && BUILD="${BUILD}_nologos"
[ "$MUTANT" != 0 ] && BUILD="${BUILD}_m${MUTANT}"
mkdir -p "${BUILD}"
cd "${BUILD}"

# a copy of a source with one sed edit, in sources.f instead of the original
swap() {  # file (in 2.rtl), sed script
  sed "$2" "${RTL}/$1" > "$(basename "$1")"
  cmp -s "${RTL}/$1" "$(basename "$1")" && { echo "run-frame.sh: \"$2\" changed nothing in $1"; exit 1; }
  sed -i "s|^${RTL}/$1\$|${BUILD}/$(basename "$1")|" sources.f
}

bash "${RTL}/../4.build/hw_build/filelist.sh" "${HERE}/tb_dma_frame.filelist" > sources.f
[ $LOGOS = 0 ] && swap top_pkg.sv "s/\(localparam bit DMA_TEST_LOGOS = \)[^;]*;/\11'b0;/"
case "$MUTANT" in
  0) ;;
  1) swap 8.dma/test/dma_frame_src.sv "s/(sx4 + 10'd1 == cfg.w\[11:2\])/(sx4 + 10'd1 > cfg.w[11:2])/" ;;  # the source word's wrap
  2) swap 8.dma/test/dma_frame_gen.sv "s/s2 <= s2 + s1;/s2 <= s2;/" ;;  # the generator's sum
  3) swap 8.dma/test/dma_frame_chk.sv "s/s1st.seq_err = ~hunt \& (w.h0.seq != e);/s1st.seq_err = 1'b0;/" ;;  # no seq errors
  4) swap 8.dma/test/dma_frame_chk.sv "s/(d3.kind == K_PIX) \& (d3.dat != d3.exp)/(d3.kind == K_PIX) \& (d3.dat[47:0] != d3.exp[47:0])/" ;;  # a pixel unchecked
  5) swap 8.dma/test/dma_frame_pkg.sv "s/else if (turn\[0\]) begin/else if (turn[1]) begin/" ;;  # the demo's turns
  6) swap 8.dma/test/dma_frame_pkg.sv "s/return u\[6\] ? ~u\[5:0\] : u\[5:0\];/return u[5:0];/" ;;  # the logos' bounce
  7) swap 8.dma/test/dma_frame_gen.sv "s/load  = ~o_vld & ~a_vld & ~hold;/load  = ~o_vld \& ~hold;/" ;;  # the trailer before the sums are in
  8) swap 8.dma/test/dma_frame_chk.sv "s/            ld_k = 1'b1;/            ld_k = 1'b0;/" ;;  # a resync keeps the old k
  9) swap 8.dma/test/dma_frame_chk.sv "s/bseq: b3num, magic/bseq: b3num + 32'd1, magic/" ;;  # the buffer number off by one
  10) swap 8.dma/test/dma_frame_gen.sv "s/b_left <= bwords - 21'd1;/b_left <= bwords;/" ;;  # the Writer's buffer a word long
  11) swap 8.dma/test/dma_frame_chk.sv "s/bstart <= i_last;/bstart <= 1'b0;/" ;;  # the Reader's buffer ends missed
  12) swap 8.dma/test/dma_frame_chk.sv "s/r_exp  = {s2, s1};/r_exp  = {s1, s2};/" ;;  # the record: a sum's halves swapped
  13) swap 8.dma/test/dma_frame_test.sv "s/assign s_axis_chk.tready = ~halted;/assign s_axis_chk.tready = 1'b1;/" ;;  # stop: never halts
  14) swap 8.dma/test/dma_frame_test.sv "s/us_ph <= (us_ph == 7'(FT_US_CLKS - 1))/us_ph <= (us_ph == 7'(FT_US_CLKS - 2))/" ;;  # the time: a slow microsecond
  15) swap 8.dma/test/dma_frame_gen.sv "s/us: f_us}/us: us}/" ;;  # the time word: now, not the header's
  16) swap 8.dma/test/dma_frame_chk.sv "s/lnk: lnk/lnk: '0/" ;;  # the record: no link counters
  *) echo "no mutant $MUTANT"; exit 1 ;;
esac

${VERILATOR} --binary --timing -Wno-fatal -Wno-lint -Wno-style --timescale 1ns/10ps ${DUMP} \
    --top-module tb_dma_frame -Mdir obj -o tb_dma_frame -CFLAGS "-I${HOST}" \
    -f sources.f "${CELLS_SIM}" "${HERE}/tb_dma_frame_dpi.c" > verilator.log 2>&1 || { cat verilator.log; exit 1; }

. "${RTL}/init-seed.sh"
./obj/tb_dma_frame +seed="${SEED}" +phases="${PHASES}" "${INIT_ARGS[@]}" | tee run.log
grep -q "TEST PASSED" run.log || exit 1

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 17, 2026
# -----------------------------------------------------------------------------
