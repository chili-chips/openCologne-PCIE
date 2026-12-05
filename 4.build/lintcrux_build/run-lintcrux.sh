#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   LintCrux (https://lintcrux.app) over our RTL: four engines in one run, their
#   findings in one table, gated by a committed baseline.
#
#     verilator  Verilator --lint-only -Wall, with the waivers of run-lint.sh
#                (lintcrux.vlt)
#     verible    Verible with our rules (run-lint.verible, copied to
#                2.rtl/.rules.verible_lint, which Verible finds)
#     slang      slang elaboration: strict IEEE 1800
#     svlint     the functional rules in .svlint.toml, no style rules
#
#   What is linted: the project opencologne-pcie.lintcrux at the repository
#   root, the chip view of top (design_rtl in hw_build/sources.sh, SYNTHESIS
#   defined) plus trn_compat, which is not under top, and the GateMate
#   primitives as black boxes, as in run-lint.sh. The baseline,
#   .lintcrux-baseline.json (the root too), is empty: the design has no
#   findings, so with --fail-on-new-violations any finding fails the run
#   (exit 2). Fix it, or waive it with its reason in lintcrux.vlt or
#   .svlint.toml; do not baseline it. (Writing a baseline takes LintCrux Pro,
#   which CI cannot run; the free lintcrux only reads one.)
#
#   usage:  bash run-lintcrux.sh [lintcrux options]
#             (no options)                      the table, exit 0
#             --fail-on-new-violations          the CI gate
#             --sarif lint.sarif                SARIF 2.1.0 for code scanning
#             --engine slang                    one engine only (repeatable)
#
#   Exit status is lintcrux's: 0 clean or no gate failed, 1 findings with
#   --exit-code, 2 new findings with --fail-on-new-violations, 3 the run failed
#   (an engine missing or broken, or the sourceFiles of opencologne-pcie.lintcrux
#   not those of design_rtl: never a clean result), 64 a usage error.
#
#   Tools: LINTCRUX (default lintcrux, the free open-core CLI), VERILATOR,
#   VERIBLE (verible-verilog-lint), SLANG, SVLINT, YOSYS_CONFIG (for the
#   GateMate primitive stubs), PYTHON. CI pins the versions
#   (.github/workflows/lintcrux.yml): the baseline matches messages, so a
#   different engine release can word a finding differently and make it new.
#   Run with the same versions.
#
#   Generated inputs go to 4.build/lintcrux_build/generated (not tracked).
#==========================================================================

set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
GEN=$HERE/generated
PROJECT=$REPO/opencologne-pcie.lintcrux

LINTCRUX=${LINTCRUX:-lintcrux}
VERILATOR=${VERILATOR:-verilator}
VERIBLE=${VERIBLE:-verible-verilog-lint}
SLANG=${SLANG:-slang}
SVLINT=${SVLINT:-svlint}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
PYTHON=${PYTHON:-python3}
CSR=4.build/csr_build/generated-files

# LintCrux starts an engine by path: resolve each tool to an absolute one
abs() {
  local p
  p=$(command -v "$1" 2>/dev/null) || { echo "run-lintcrux.sh: $1 not found (set $2)" >&2; exit 3; }
  (cd "$(dirname "$p")" && echo "$(pwd -P)/$(basename "$p")")
}
LINTCRUX=$(abs "$LINTCRUX" LINTCRUX)
VERILATOR=$(abs "$VERILATOR" VERILATOR)
VERIBLE=$(abs "$VERIBLE" VERIBLE)
SLANG=$(abs "$SLANG" SLANG)
SVLINT=$(abs "$SVLINT" SVLINT)

# ---- the project's sources are the design's -----------------------------------
# opencologne-pcie.lintcrux lists the RTL files by hand: they must be those of
# design_rtl (chip view) and trn_compat, as for run-lint.sh, or a new file
# would go unlinted
. "$REPO/4.build/hw_build/sources.sh"
want=$(cd "$REPO" && { design_rtl 2.rtl $CSR | tr ' ' '\n'; echo 2.rtl/5.tlp/trn_compat.sv; } | grep . | sort -u)
have=$("$PYTHON" -c 'import json, sys
for f in json.load(open(sys.argv[1]))["sourceFiles"]:
    if not f.startswith("4.build/lintcrux_build/generated/"):
        print(f)' "$PROJECT" | sort -u)
if [ "$want" != "$have" ]; then
  echo "run-lintcrux.sh: the sourceFiles of opencologne-pcie.lintcrux differ from design_rtl" \
    "and trn_compat (< missing, > extra):" >&2
  diff <(echo "$want") <(echo "$have") | grep '^[<>]' >&2
  exit 3
fi

rm -rf "$GEN"
mkdir -p "$GEN/bin"
# Verible finds the .rules.verible_lint nearest to each file: our rules for
# 2.rtl, copied rather than linked (a Windows checkout turns a link into a
# text file); not tracked
cp "$REPO/4.build/hw_build/run-lint.verible" "$REPO/2.rtl/.rules.verible_lint"

# ---- black boxes: the GateMate primitives -------------------------------------
# the Yosys blackboxes, plus CC_BUFG, which Yosys has only as a simulation
# model (as run-lint.sh's bb)
{ cat "$("$YOSYS_CONFIG" --datdir)/gatemate/cells_bb.v"
  printf '(* blackbox *)\nmodule CC_BUFG (input I, output O);\nendmodule\n'
} > "$GEN/bb.v"
# generated stubs: Verible's style rules do not apply (it reads the
# .rules.verible_lint nearest to each file)
printf '%s\n' -explicit-parameter-storage-type -line-length -module-filename \
  -no-trailing-spaces -no-tabs -undersized-binary-literal > "$GEN/.rules.verible_lint"

# ---- what LintCrux 1.2 cannot take from the project file yet ------------------
# (https://github.com/Ferrite-Engineering/lintcrux/issues/55 and
# https://github.com/Ferrite-Engineering/lintcrux/issues/56)
# slang: block tops with interface ports (trn_compat), as read_slang in
# run-lint.sh, and absolute paths in its findings: slang runs in the folder
# of the first source, and a finding it reports as ../<file> would be dropped
cat > "$GEN/bin/slang" <<EOF
#!/bin/sh
[ "\$1" = --version ] && exec "$SLANG" "\$@"
exec "$SLANG" --allow-toplevel-iface-ports --diag-abs-paths "\$@"
EOF
# verible: run-lint.sh's verible phase lints our own RTL only; here every
# source goes through it, so the style findings in files that are not ours are
# dropped: the PeakRDL CSRs (generated) and the SerDes synthesis wrapper,
# whose ports are named as Cologne Chip's CC_SERDES pins. (Verible's own
# --waiver_files rejects a rule that another file's rules config turns off.)
# Exit 1 with nothing left is a clean run
cat > "$GEN/bin/verible-verilog-lint" <<EOF
#!/bin/bash
[ "\$1" = --version ] && exec "$VERIBLE" "\$@"
out=\$("$VERIBLE" "\$@" 2>&1); rc=\$?
out=\$(printf '%s\n' "\$out" | grep -v -E \\
  -e '/csr_build/generated-files/csr(_pkg)?\.sv:.*\[(line-length|typedef-structs-unions|explicit-parameter-storage-type)\]\$' \\
  -e '/ccfpga_serdes\.SYNTH\.sv:.*\[(line-length|signal-name-style)\]\$')
[ -n "\$out" ] && printf '%s\n' "\$out"
[ \$rc -eq 1 ] && ! printf '%s\n' "\$out" | grep -q -E '\[[a-z-]+\]\$' && rc=0
exit \$rc
EOF
chmod +x "$GEN/bin/slang" "$GEN/bin/verible-verilog-lint"
# Verilator's waiver file by its absolute path: a relative one is looked up
# from the folder of the first source, not from the project's
"$PYTHON" - "$PROJECT" "$GEN/paths.lintcrux" <<'EOF'
import json, os, sys
project, dest = sys.argv[1:3]
opts = json.load(open(project))['perEngineOptions']
root = os.path.dirname(os.path.abspath(project))
vl = opts['verilator']
vl['waiverFiles'] = [os.path.join(root, f) for f in vl.get('waiverFiles', [])]
json.dump({'perEngineOptions': opts}, open(dest, 'w'), indent=2)
EOF

ENGINES="--verilator-path=$VERILATOR --verible-path=$GEN/bin/verible-verilog-lint --slang-path=$GEN/bin/slang
  --svlint-path=$SVLINT --config=$GEN/paths.lintcrux"

cd "$REPO"
exec "$LINTCRUX" $ENGINES "$@" "$PROJECT"

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# -----------------------------------------------------------------------------
