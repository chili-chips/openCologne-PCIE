#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Firmware QA of our C, qa-kit's engine (qa-kit/fw/fw-qa-lib.sh). Lite:
#   clang-format, cppcheck and clang-tidy (.clang-tidy) on the SOC firmware
#   (3.sw: the EP, the SOC tests; RV32I), cppcheck also on the host tests
#   (6.test/1.sw/host, Linux: clang-tidy needs liblitepcie.h, which is
#   LiteX's, not here), the EP firmware built at -Os, -O1 and -O2
#   (4.build/sw_build, OPT with -flto as its default), size, reuse.
#   clang-format: no .clang-format here, so the format step only reports the
#   lines changed since BASE (FW_FORMAT=report); it gates nothing. No host
#   suite: heavy has nothing to run (firmware.yml runs the SOC tests at
#   each -O level).
#
#   usage:  bash run-fw-qa.sh [lite | heavy | step ...]    default: lite
#   Tools: qa-kit/ci/pins.env. Output: OUT (default build/qa). Exit status:
#   the number of failed steps.
#==========================================================================

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
. "${QA_KIT:-$REPO/qa-kit}/fw/fw-qa-lib.sh"
OUT=${OUT:-$REPO/build/qa}

FW_FW_SRCS="3.sw/EP/main.c 3.sw/common/pcie.c 3.sw/tests/soc_rx/main.c 3.sw/tests/soc_tx/main.c"
FW_FW_CFLAGS="-I3.sw/common -I4.build/csr_build/generated-files -I4.build/csr_build"
FW_HOST_SRCS=$(cd "$REPO" && git ls-files '6.test/1.sw/host/*.c' | tr '\n' ' ')
FW_HOST_CFLAGS="-I6.test/1.sw/host -I6.test/1.sw/litepcie"
FW_SYSROOT_GCC_ARGS="-march=rv32i -mabi=ilp32"
# gcc's own include dirs only (clang has its own); newlib's stay
FW_SYSINC_DROP='/lib/gcc/[^/]+/[^/]+/include(-fixed)?$'
FW_FORMAT=report
FW_FORMAT_FILES="$FW_FW_SRCS 3.sw/common/pcie.h $FW_HOST_SRCS"
# the EP firmware at each -O level, as 4.build/sw_build builds it (-flto);
# -O0 does not fit the 8 KB RAM (firmware.yml builds it with a 1 MB copy)
FW_BUILD='make -s -C 4.build/sw_build OPT="$FW_OPT -flto" OUT="$FW_BLD"'
FW_OLEVEL_ELF=firmware.elf
FW_SIZE_CHECKS="$OUT/build-Os/firmware.elf - -"

do_cppcheck() {
  fw_pin cppcheck "Cppcheck ${CPPCHECK_VERSION:-2.19.0}" || return
  # each main.c is its own program (with pcie.c): one run per build
  local m
  for m in 3.sw/EP/main.c 3.sw/tests/soc_rx/main.c 3.sw/tests/soc_tx/main.c; do
    FW_SRCS="$m 3.sw/common/pcie.c" FW_CFLAGS=$FW_FW_CFLAGS FW_CPPCHECK_ARGS="--platform=unix32" \
      fw_cppcheck "cppcheck firmware $(basename "$(dirname "$m")")"
  done
  FW_SRCS=$FW_HOST_SRCS FW_CFLAGS=$FW_HOST_CFLAGS FW_CPPCHECK_ARGS="--platform=unix64" fw_cppcheck "cppcheck host"
}

do_tidy() {
  fw_pin clang-tidy "version ${CLANG_TIDY_VERSION:-21.1.6}" >/dev/null || return
  FW_SRCS=$FW_FW_SRCS FW_CFLAGS=$FW_FW_CFLAGS FW_TIDY_ARGS="-march=rv32i -mabi=ilp32 -ffreestanding" \
    fw_tidy "tidy firmware"
}

fw_main "$@"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# -----------------------------------------------------------------------------
