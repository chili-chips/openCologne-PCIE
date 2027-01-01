#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   Lint of the RTL of top (sources.sh): syntax and limited semantic checks with
#   a set of opensource tools, run in this order:
#
#     tags       every /*LINT:OK*/ sits on an output port, and every unique and
#                priority case of our RTL has a default (no tool needed)
#     verilator  Verilator --lint-only -Wall (top, then trn_compat on its own):
#                unused/undriven signals, widths,
#                implicit nets, multiple drivers, blocking vs non-blocking, case
#     yosys      Yosys check on the read_slang netlist: combinational loops,
#                conflicting drivers, used-but-undriven wires, latches
#     reset      Yosys netlist and run-lint-reset.py: a control flop or flag with
#                no reset (data and address flops need none: waived by name);
#                top, then eduBOS5 alone with RV32M and the counters
#     init       Yosys netlist after proc and run-lint-init.py: an initial value
#                on an output port or a signal (initializer or initial block);
#                start values come from the reset. Memory contents are allowed
#     ram        Yosys memory_libmap and run-lint-ram.py: a memory mapped to block
#                RAM with read-first or transparency logic built in fabric
#                (GateMate block RAM has neither: write, else read); a deep
#                memory in LUT RAM (GateMate has none: block RAM is fine)
#     iob        the reset phase's netlist and run-lint-iob.py: every data pin of
#                top reaches its flop directly (input: pin to D; output: Q to pin
#                and nothing else), so the flop can sit in the I/O cell; the
#                SerDes and clock pins are skipped, the slow pins (the link LED,
#                PERST#) waived by name
#     strobe     the reset phase's netlists and run-lint-strobe.py: every tick,
#                strobe and clock enable (by name: tick, *_stb, strobe*,
#                *_pulse, *_ce, clk_en, ...) is a flop's Q, not logic
#     checkrtl   Yosys plugin checkrtl (chipsalliance/uhdm2rtlil) on the netlist
#                of top: clock and reset domain crossings, reset synchronizers,
#                logic on asynchronous resets, clocks used as data, gated
#                clocks, registers with no reset that steer themselves or
#                control (xctrl), and the clocks of top.M2.sdc (rule sdc)
#                (run-lint-checkrtl.py). The GateMate hard macros CC_SERDES and
#                CC_FIFO_40K are plain RTL here (checkrtl_models), so the
#                SerDes clocks and the pins they sample are checked
#     slang      read_slang -Wextra: strict IEEE parse, second opinion
#     verible    Verible style rules (run-lint.verible) on all RTL (not the BFM, csr.sv, eduBOS5): our case
#                rule -- signals and ports lower case, constants UPPER case --
#                and Verible's defaults
#     bench      Verilator --lint-only -Wall on each block bench (2.rtl/*/sim, 2.rtl/8.dma/test/sim),
#                with the defines it runs with: signals of the
#                bench declared or written but never read (UNUSED*, not single
#                bits), and errors. The benches build with -Wno-lint, so only
#                this phase sees them. Always the sim view of the RTL
#
#   The phase names and helpers are those of openPCIE and wireguard-fpga. Their
#   Vivado phases (cdc, check-timing, methodology) do not apply: GateMate has no
#   Vivado; checkrtl checks the crossings instead. Their ghdl phases lint VHDL:
#   there is none here.
#
#   usage:  bash run-lint.sh [phase ...]    default: all phases
#           VIEW=sim bash run-lint.sh        lint the simulation view of phy_top
#                                            (no yosys or slang: the BFM is behavioural)
#                                            (default chip: SYNTHESIS defined)
#           VIEW=litex bash run-lint.sh      lint litepcie_gatemate, the EP for LiteX
#                                            (7.litex), with SYNTHESIS defined
#
#   A phase whose tool is not found is skipped. The tool commands can be
#   overridden: VERILATOR, YOSYS (+ YOSYS_ARGS), YOSYS_CONFIG, PYTHON, VERIBLE,
#   and CHECKRTL, the checkrtl plugin: a .so built for this Yosys (a Yosys
#   plugin runs only in the Yosys it was built for), default checkrtl, the one
#   in Yosys' plugins directory. Not there: the phase is skipped; there but
#   does not load, or CHECKRTL set and not there: it fails.
#   read_slang is built into the openXC7 Yosys, a plugin in the OSS CAD Suite.
#   When YOSYS_ARGS is not set, it is "" if the Yosys has read_slang, else
#   "-m slang".
#   The GateMate primitives (CC_SERDES, CC_BUFG, ...) come from the Yosys
#   library (yosys-config --datdir), as blackboxes.
#
#   All RTL is linted, the PIPE, MAC and DLL code too. The SerDes BFM
#   (ccfpga_serdes.BFM.sv, ccfpga_serdes_pkg.sv) is a behavioural model, not
#   RTL, and is left out; the synthesis wrapper ccfpga_serdes.SYNTH.sv is RTL
#   and is linted like ours.
#
#   Sources are copied into a work directory (LINT_WORK, default mktemp -d) and
#   every tool gets relative paths. Logs stay there: <phase>.log is the tool
#   output, <phase>.findings the findings left after the waivers. A mktemp
#   directory is removed when the run passes, and kept, its path printed, when
#   the run fails or is stopped; a LINT_WORK one is always kept.
#
#   Accepted findings are waived in two ways, each one reviewed:
#     - inline, on an unused output of an instance:  .PIN (/*LINT:OK*/)
#       waives the findings about that pin, from any phase; the tags phase flags
#       a /*LINT:OK*/ on an input, so it cannot hide a floating input
#     - run-lint-waivers.txt (or LINT_WAIVERS=<file>), for findings without a
#       source line of ours (generated code, ...)
#   Exit status is non-zero when any phase has findings that are not waived, or
#   when its tool fails or stops before the step it reports on (FAILED in the
#   summary): "0 finding(s)" always means the phase really ran.
#==========================================================================

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$HERE/../..
. "$HERE/sources.sh"
TOP=top
VERILATOR=${VERILATOR:-verilator}
YOSYS=${YOSYS:-yosys}
YOSYS_CONFIG=${YOSYS_CONFIG:-yosys-config}
PYTHON=${PYTHON:-python3}
if [ -z "${YOSYS_ARGS+set}" ]; then
  if "$YOSYS" -p 'help read_slang' 2>/dev/null | grep -q 'read_slang \['; then
    YOSYS_ARGS=""
  else
    YOSYS_ARGS="-m slang"
  fi
fi
VERIBLE=${VERIBLE:-verible-verilog-lint}
# a phase fails on a plugin that was asked for (CHECKRTL set) and is not there
CHECKRTL_SET=${CHECKRTL:+1}
CHECKRTL=${CHECKRTL:-checkrtl}
case $CHECKRTL in */*) CHECKRTL=$(realpath -m "$CHECKRTL") ;; esac
VIEW=${VIEW:-chip}
case $VIEW in
  chip) VL_DEFS="-DSYNTHESIS"; SL_DEFS="-D SYNTHESIS"; SIM="" ;;
  sim)  VL_DEFS=""; SL_DEFS=""; SIM=sim ;;
  litex) VL_DEFS="-DSYNTHESIS"; SL_DEFS="-D SYNTHESIS"; SIM=""; TOP=litepcie_gatemate ;;
  *) echo "VIEW must be chip, sim or litex, got \"$VIEW\""; exit 1 ;;
esac

WAIVERS=${LINT_WAIVERS:-$HERE/run-lint-waivers.txt}
PHASES=${*:-tags verilator yosys reset init ram iob strobe checkrtl slang verible bench}
PHASE_NAMES="tags verilator yosys reset init ram iob strobe checkrtl slang verible bench"
for ph in $PHASES; do  # every name first, before any phase runs
  case " $PHASE_NAMES " in *" $ph "*) ;; *) echo "unknown phase: $ph ($PHASE_NAMES)"; exit 2 ;; esac
done
W=${LINT_WORK:-$(mktemp -d)}
# a mktemp work directory goes when the run passes; when it fails or is
# stopped, the work directory stays and its path is printed
LINT_PASSED=0
lint_leave() {
  if [ $LINT_PASSED = 0 ]; then echo "run-lint: work directory kept: $W"
  elif [ -z "${LINT_WORK:-}" ]; then rm -rf "$W"; fi
}
trap lint_leave EXIT
trap 'echo; echo "run-lint: stopped"; exit 130' INT TERM
mkdir -p "$W"

# ---- work copy ----------------------------------------------------------------
# a reused LINT_WORK keeps no stale sources, stubs or netlists (iob and
# strobe read reset's netlists when both run)
# (the lists with them: 2.rtl/top.filelist and its sub-lists, the generated
# CSRs where top.filelist names them, 4.build/csr_build/generated-files)
rm -rf "$W/2.rtl" "$W/4.build" "$W/bb.v" "$W"/reset*.json "$W"/init*.json "$W"/ram*.json "$W"/checkrtl.* "$W"/strobe.*
(cd "$REPO" && cp -r --parents 2.rtl/*.sv 2.rtl/*.filelist 2.rtl/*/*.filelist 2.rtl/sim 2.rtl/1.phy/phy_top.sv \
   2.rtl/1.phy/2.openSERDES_BFM/1.gatemate/1.model \
   2.rtl/2.pipe/*.sv 2.rtl/2.pipe/sim/*.sv 2.rtl/3.mac/*.sv 2.rtl/3.mac/sim/*.sv 2.rtl/4.dll/*.sv 2.rtl/4.dll/sim/*.sv 2.rtl/5.tlp \
   2.rtl/6.trn_bridge 2.rtl/7.soc 2.rtl/8.dma 4.build/csr_build/generated-files/csr_pkg.sv \
   4.build/csr_build/generated-files/csr.sv "$W/")
cp "$REPO/4.build/sw_build/firmware.hex" "$W/"
cd "$W"
if [ "$VIEW" = litex ]; then
  SV=$(litex_rtl 2.rtl | tr '\n' ' ')
else
  SV=$(design_rtl 2.rtl $SIM | tr '\n' ' ')
fi
OWN=$(own_rtl 2.rtl | tr '\n' ' ')
COMPAT=$(compat_rtl 2.rtl)
[ -n "$SV" ] && [ -n "$OWN" ] && [ -n "$COMPAT" ] || { echo "run-lint: the file lists do not render (see above)"; exit 2; }
EDUBOS5_SV=$(echo $SV | tr ' ' '\n' | grep '/CPU\.eduBOS5/')

have() { command -v "$1" >/dev/null 2>&1; }
declare -A RESULT
skip() { RESULT[$1]="skipped ($2)"; echo "-- $1: skipped, $2"; }

# waiver regexes of one phase: the lines "<phase> <regex>" of the waivers file;
# a regex that never matches keeps grep -v -f from dropping every line when
# the phase has no waiver
waivers() {
  echo '^$'
  [ -f "$WAIVERS" ] || return 0
  awk -v ph="$1" '{ sub(/\r$/, "") } $1 == ph { sub(/^[ \t]*[^ \t]+[ \t]+/, ""); print }' "$WAIVERS"
}

# inline waivers .PIN (/*LINT:OK*/), as file:line:PIN (the first line keeps
# awk's NR==FNR test working when there is none)
{ echo "#"
  grep -n -o -E '\.[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\([[:space:]]*/\*LINT:OK\*/[[:space:]]*\)' $SV |
    sed -E 's/^([^:]*:[0-9]+):\.([A-Za-z0-9_]*).*/\1:\2/'
} > lint_ok.txt

found() {  # $1 phase; one finding per line on stdin (not a pipe: RESULT must stay in this shell)
  awk '!seen[$0]++' > $1.all  # a finding that several tops or runs share, once
  # drop findings about a pin waived inline: file:line plus the 'PIN' the tools
  # quote (Windows tools print \ in paths)
  awk 'NR == FNR { ok[$0] = 1; next }
       { l = $0; gsub(/\\/, "/", l)
         if (match(l, /[A-Za-z0-9_.\/-]+\.s?v:[0-9]+/)) {
           k = substr(l, RSTART, RLENGTH)
           if (match(l, /\047[A-Za-z_][A-Za-z0-9_]*\047/) && (k ":" substr(l, RSTART + 1, RLENGTH - 2)) in ok) next
         }
         print }' lint_ok.txt $1.all > $1.inline
  grep -E -v -f <(waivers $1) $1.inline > $1.findings
  local n=$(wc -l < $1.findings) t=$(wc -l < $1.all) i=$(wc -l < $1.inline)
  RESULT[$1]="$n finding(s), $((t - n)) waived ($((t - i)) inline)"
  [ "$n" -eq 0 ] || RESULT[$1]+=", see $W/$1.findings"
  echo "-- $1: $n finding(s), $((t - n)) waived ($((t - i)) inline)"
}

# A tool that fails, or stops before the step its findings come from, fails its
# phase: "0 finding(s)" must not stand for "not checked"
failed() {  # $1 phase, $2 reason, $3 its log (default $W/<phase>.log)
  RESULT[$1]="FAILED ($2), see ${3:-$W/$1.log}"
  echo "-- $1: FAILED, $2"
}

# after found: a tool that exits non-zero must show why. By default the
# findings left after the waivers must hold an error (Verilator's %Error, a
# "file:line[:col]: error:"): a waived warning never stands for a failed run.
# "any" (Verible, which exits 1 on any rule violation, waived or not):
# something must have been reported
exit_check() {  # $1 phase, $2 exit status, $3 "any" (optional)
  [ "$2" -eq 0 ] && return 0
  if [ "${3:-}" = any ]; then
    [ -s "$1.all" ] || failed "$1" "exit $2, nothing reported"
  elif ! grep -q -E '^%Error|^error:|: ?error:' "$1.findings"; then
    failed "$1" "exit $2, no unwaived error reported"
  fi
}

# /*LINT:OK*/ on anything but an output port; the port directions come from the
# module headers of the design and the primitive stubs, plus the SerDes model:
# its ports are those of the synthesis wrapper
run_tags() {
  bb || { skip tags "no GateMate stubs (yosys-config)"; return; }
  "$PYTHON" - 2.rtl/1.phy/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes.BFM.sv -- bb.v $SV > tags.log <<'EOF'
import re, sys
ports_only = sys.argv[1:sys.argv.index('--')]
files = sys.argv[sys.argv.index('--') + 1:]
text = {f: open(f).read() for f in ports_only + files}
types = {'logic', 'wire', 'reg', 'signed', 'unsigned', 'var', 'bit', 'integer', 'tri'}
dirs = {}
for t in text.values():
    t = re.sub(r'//[^\n]*|/\*.*?\*/', '', t, flags=re.S)
    for m in re.finditer(r'\bmodule\s+(\w+)(.*?)\bendmodule', t, flags=re.S):
        d = dirs.setdefault(m.group(1), {})
        for p in re.finditer(r'\b(input|output|inout)\b(.*?)(?=\b(?:input|output|inout)\b|[;()]|$)',
                             re.sub(r'\[[^\]]*\]', ' ', m.group(2)), flags=re.S):
            for part in re.sub(r'\[[^\]]*\]', ' ', p.group(2)).split(','):
                w = [x for x in re.findall(r'[A-Za-z_]\w*', part) if x not in types]
                if w:
                    d.setdefault(w[-1], p.group(1))
tag  = re.compile(r'\.(\w+)\s*\(\s*/\*LINT:OK\*/\s*\)')
inst = re.compile(r'\s*([A-Za-z_]\w*)\s*(#|\s\w+\s*\()')
kw   = {'if', 'else', 'for', 'begin', 'end', 'case', 'assign', 'module', 'always', 'always_ff',
        'always_comb', 'initial', 'function', 'task', 'return', 'generate'}
for f in files:
    lines = text[f].split('\n')
    for n, line in enumerate(lines, 1):
        for m in tag.finditer(line):
            typ = next((t.group(1) for i in range(n - 1, -1, -1)
                        for t in [inst.match(lines[i])] if t and t.group(1) not in kw), None)
            d = dirs.get(typ, {}).get(m.group(1))
            if d != 'output':
                print(f'{f}:{n}: LINT:OK on {d or "unknown"} port {typ}.{m.group(1)}')
# our RTL rule: every unique and priority case has a default, also a full one
# (no tool checks it: Verible's case-missing-default skips unique, Verilator
# and slang only flag values no item covers); unique0 has none
tok = re.compile(r'\b(?:(unique0|unique|priority)\s+)?(case[zx]?|endcase|default)\b|([{}])')
blank = re.compile(r'"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/', re.S)
for f in files:
    if re.search(r'/csr_build/generated-files/|\.v$', f):  # the PeakRDL CSR, the stubs
        continue
    # strings and comments blanked, newlines kept, so line numbers stay
    t = blank.sub(lambda m: re.sub(r'[^\n]', ' ', m.group(0)), text[f])
    stack, braces = [], 0  # one [qualifier, line, brace depth, has default] per open case
    for m in tok.finditer(t):
        if m.group(3):
            braces += 1 if m.group(3) == '{' else -1
        elif m.group(2).startswith('case'):
            stack.append([m.group(1), t.count('\n', 0, m.start()) + 1, braces, False])
        elif m.group(2) == 'default':
            # a case label, not '{default: ...} in an assignment pattern
            if stack and stack[-1][2] == braces:
                stack[-1][3] = True
        elif stack:
            q, n, _, has = stack.pop()
            if q in ('unique', 'priority') and not has:
                print(f'{f}:{n}: {q} case without default')
    for q, n, _, _ in stack:
        print(f'{f}:{n}: case without endcase (an `ifdef around case or endcase?)')
EOF
  local rc=$?
  [ $rc -eq 0 ] || { failed tags "exit $rc"; return; }
  found tags < tags.log
}

# GateMate primitive stubs, for the tags, Verilator, Yosys and slang phases:
# the Yosys blackboxes, plus CC_BUFG, which Yosys has only as a simulation
# model
bb() {
  [ -s bb.v ] && return 0
  have "$YOSYS_CONFIG" || return 1
  gatemate_bb "$("$YOSYS_CONFIG" --datdir)" > bb.v
}

run_verilator() {
  have "$VERILATOR" || { skip verilator "$VERILATOR not found"; return; }
  bb || { skip verilator "no GateMate stubs (yosys-config)"; return; }
  cat > waive.vlt <<'VLT'
`verilator_config
lint_off -file "*bb.v"
lint_off -file "*/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes.BFM.sv"
lint_off -file "*/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes_pkg.sv"
// the synthesis wrapper's serial and termination outputs: CC_SERDES has no such
// pin (the chip drives its own pads), so they stay unconnected
lint_off -rule UNDRIVEN -file "*/2.openSERDES_BFM/1.gatemate/1.model/ccfpga_serdes.SYNTH.sv" -match "*SERIO*"
// top's SerDes nets: no chip pin; the test bench drives and reads them by hierarchy
lint_off -rule UNDRIVEN -file "*2.rtl/top.sv" -match "*'refclk'*"
lint_off -rule UNDRIVEN -file "*2.rtl/top.sv" -match "*'ser_rx?'*"
lint_off -rule UNUSEDSIGNAL -file "*2.rtl/top.sv" -match "*'ser_tx?'*"
// the same nets in litepcie_gatemate (VIEW=litex), which has them as top does
lint_off -rule UNDRIVEN -file "*2.rtl/litepcie_gatemate.sv" -match "*'refclk'*"
lint_off -rule UNDRIVEN -file "*2.rtl/litepcie_gatemate.sv" -match "*'ser_rx?'*"
lint_off -rule UNUSEDSIGNAL -file "*2.rtl/litepcie_gatemate.sv" -match "*'ser_tx?'*"
VLT
  # --timescale: the Cologne Chip code sets one, our RTL does not (no delays)
  "$VERILATOR" --lint-only -Wall -Wno-fatal --timing --timescale 1ns/10ps --top-module $TOP $VL_DEFS \
    waive.vlt bb.v $SV > verilator.log 2>&1
  local rc=$?
  # trn_compat is not under top (it is for user logic written for TRN; the TL
  # bench uses it): lint it as its own top and keep its own findings, the
  # packages and interfaces are linted in the design above
  "$VERILATOR" --lint-only -Wall -Wno-fatal --timing --timescale 1ns/10ps --top-module trn_compat \
    $VL_DEFS waive.vlt bb.v $SV $COMPAT > verilator-compat.log 2>&1
  local rc2=$?
  found verilator < <(grep -E '^%(Warning|Error)' verilator.log
                      grep -E '^%Error|^%Warning-[A-Z0-9_]+: 2\.rtl/5\.tlp/trn_compat\.sv:' verilator-compat.log)
  exit_check verilator $((rc | rc2))
}

run_yosys() {
  [ -z "$SIM" ] || { skip yosys "sim view: the SerDes BFM is behavioural, not for synthesis tools"; return; }
  have "$YOSYS" || { skip yosys "$YOSYS not found"; return; }
  bb || { skip yosys "no GateMate stubs"; return; }
  "$YOSYS" $YOSYS_ARGS -q -l yosys.log -p "read_slang $SL_DEFS --top $TOP bb.v $SV; \
      hierarchy -check -top $TOP; proc; check -nolatches -initdrv" >/dev/null 2>&1
  local rc=$?
  if [ $rc -ne 0 ] || ! grep -q 'Executing CHECK pass' yosys.log; then
    failed yosys "exit $rc, CHECK pass not reached"; return
  fi
  # read_slang's own warnings are the slang phase's business; take check's
  found yosys < <(awk '/Executing CHECK pass/ { c = 1 } c && /^Warning:/' yosys.log)
}

# Our rule: every control flop and flag has a reset; data and address flops
# need none. A flop with no reset that reaches an enable, a select or a reset
# starts at X in a 4-state simulator and can lock the design up (eduBOS5
# dmem_vld). One finding per flop, at its source line; the rules are in
# run-lint-reset.py.
run_reset() {
  [ -z "$SIM" ] || { skip reset "sim view: the SerDes BFM is behavioural, not for synthesis tools"; return; }
  have "$YOSYS" || { skip reset "$YOSYS not found"; return; }
  bb || { skip reset "no GateMate stubs"; return; }
  "$YOSYS" $YOSYS_ARGS -q -l reset.log -p "read_slang $SL_DEFS --top $TOP bb.v $SV; \
      hierarchy -check -top $TOP; proc; write_json init.json; flatten; opt_expr; opt_clean; opt_dff; opt_clean; \
      write_json reset.json" >/dev/null 2>&1
  local rc=$?
  [ $rc -eq 0 ] && [ -s reset.json ] || { failed reset "exit $rc, no netlist"; return; }
  "$PYTHON" "$HERE/run-lint-reset.py" reset.json > reset.out 2>> reset.log ||
    { failed reset "netlist check failed"; return; }
  # eduBOS5 alone with the options no SoC build sets: RV32M (in RTL) and the
  # counters
  "$YOSYS" $YOSYS_ARGS -q -l reset.cpu.log -p "read_slang --top edubos5 -G PLUS_HW_MUL=1 -G PLUS_COUNTERS=1 \
      $(echo $EDUBOS5_SV); hierarchy -check -top edubos5; proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean; \
      write_json reset.cpu.json" >/dev/null 2>&1
  rc=$?
  [ $rc -eq 0 ] && [ -s reset.cpu.json ] || { failed reset "eduBOS5 RV32M: exit $rc, no netlist"; return; }
  "$PYTHON" "$HERE/run-lint-reset.py" reset.cpu.json >> reset.out 2>> reset.log ||
    { failed reset "eduBOS5 RV32M: netlist check failed"; return; }
  found reset < <(sort -u reset.out)
}

# Our rule: no initial value on an output port or a signal; a flop starts from
# its reset. Gowin drops an output port's initial value (EX2478), and a
# GateMate build must not lean on one either. Uses the netlist after proc that
# the reset phase writes when this run made one; the rules are in
# run-lint-init.py.
run_init() {
  [ -z "$SIM" ] || { skip init "sim view: the SerDes BFM is behavioural, not for synthesis tools"; return; }
  have "$YOSYS" || { skip init "$YOSYS not found"; return; }
  bb || { skip init "no GateMate stubs"; return; }
  if [[ " $PHASES " != *" reset "* ]] || [ ! -s init.json ]; then
    "$YOSYS" $YOSYS_ARGS -q -l init.log -p "read_slang $SL_DEFS --top $TOP bb.v $SV; \
        hierarchy -check -top $TOP; proc; write_json init.json" >/dev/null 2>&1
    local rc=$?
    [ $rc -eq 0 ] && [ -s init.json ] || { failed init "exit $rc, no netlist"; return; }
  fi
  "$PYTHON" "$HERE/run-lint-init.py" init.json > init.out 2>> init.log ||
    { failed init "netlist check failed"; return; }
  found init < <(sed -E 's#^(\.\./)+[^ ]*/(2\.rtl|4\.build)/#\2/#' init.out | sort -u)
}

# A memory mapped to block RAM must need no read-first or transparency logic:
# GateMate block RAM has neither, and Yosys builds them in fabric, saying so
# only in its debug log. synth_gatemate up to its memory mapping, then that
# step under debug. One finding per memory, at its source line; the rules are
# in run-lint-ram.py.
# Also the size of each memory, from a dump just before the mapping: a deep
# one never in LUT RAM. GateMate has no LUT RAM, so this only guards the rule
run_ram() {
  [ -z "$SIM" ] || { skip ram "sim view: the SerDes BFM is behavioural, not for synthesis tools"; return; }
  have "$YOSYS" || { skip ram "$YOSYS not found"; return; }
  bb || { skip ram "no GateMate stubs"; return; }
  "$YOSYS" $YOSYS_ARGS -q -l ram.log -p "read_slang $SL_DEFS --top $TOP bb.v $SV; \
      synth_gatemate -top $TOP -noiopad -run begin:map_bram; write_json ram.json; \
      tee -q -o ram.mem dump t:\$mem_v2; \
      debug synth_gatemate -top $TOP -noiopad -run map_bram:map_ffram" >/dev/null 2>&1
  local rc=$?
  [ $rc -eq 0 ] && [ -s ram.json ] && [ -e ram.mem ] && grep -q 'Executing MEMORY_LIBMAP' ram.log ||
    { failed ram "exit $rc, memory_libmap not reached"; return; }
  "$PYTHON" "$HERE/run-lint-ram.py" ram.log ram.json ram.mem > ram.out 2>> ram.log ||
    { failed ram "log check failed"; return; }
  found ram < <(sed -E 's#^(\.\./)+[^ ]*/(2\.rtl|4\.build)/#\2/#' ram.out)
}

# IOB flops: every data pin of top reaches its flop directly, so nextpnr can
# put the flop in the I/O cell (run-lint-iob.py). Uses the reset phase's
# netlist when this run made one
run_iob() {
  [ -z "$SIM" ] || { skip iob "sim view: the SerDes BFM is behavioural, not for synthesis tools"; return; }
  have "$YOSYS" || { skip iob "$YOSYS not found"; return; }
  bb || { skip iob "no GateMate stubs"; return; }
  local rc
  if [[ " $PHASES " != *" reset "* ]] || [ ! -s reset.json ]; then
    "$YOSYS" $YOSYS_ARGS -q -l iob.log -p "read_slang $SL_DEFS --top $TOP bb.v $SV; \
        hierarchy -check -top $TOP; proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean; \
        write_json reset.json" >/dev/null 2>&1
    rc=$?
    [ $rc -eq 0 ] && [ -s reset.json ] || { failed iob "exit $rc, no netlist"; return; }
  fi
  "$PYTHON" "$HERE/run-lint-iob.py" reset.json > iob.out 2>> iob.log ||
    { failed iob "netlist check failed"; return; }
  found iob < <(sed -E 's#^(\.\./)+[^ ]*/(2\.rtl|4\.build)/#\2/#' iob.out | sort -u)
}

# Ticks, strobes and clock enables must be flopped: a compare in their place
# adds itself and its fan-out to every path they gate (run-lint-strobe.py).
# The reset phase's two netlists, top and eduBOS5 alone, when this run made
# them
run_strobe() {
  [ -z "$SIM" ] || { skip strobe "sim view: the SerDes BFM is behavioural, not for synthesis tools"; return; }
  have "$YOSYS" || { skip strobe "$YOSYS not found"; return; }
  bb || { skip strobe "no GateMate stubs"; return; }
  local rc
  if [[ " $PHASES " != *" reset "* ]] || [ ! -s reset.json ] || [ ! -s reset.cpu.json ]; then
    "$YOSYS" $YOSYS_ARGS -q -l strobe.log -p "read_slang $SL_DEFS --top $TOP bb.v $SV; \
        hierarchy -check -top $TOP; proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean; \
        write_json reset.json" >/dev/null 2>&1
    rc=$?
    [ $rc -eq 0 ] && [ -s reset.json ] || { failed strobe "exit $rc, no netlist"; return; }
    "$YOSYS" $YOSYS_ARGS -q -l strobe.cpu.log -p "read_slang --top edubos5 -G PLUS_HW_MUL=1 -G PLUS_COUNTERS=1 \
        $(echo $EDUBOS5_SV); hierarchy -check -top edubos5; proc; flatten; opt_expr; opt_clean; opt_dff; \
        opt_clean; write_json reset.cpu.json" >/dev/null 2>&1
    rc=$?
    [ $rc -eq 0 ] && [ -s reset.cpu.json ] ||
      { failed strobe "eduBOS5 RV32M: exit $rc, no netlist" "$W/strobe.cpu.log"; return; }
  fi
  { "$PYTHON" "$HERE/run-lint-strobe.py" reset.json && "$PYTHON" "$HERE/run-lint-strobe.py" reset.cpu.json; } \
    > strobe.out 2>> strobe.log || { failed strobe "netlist check failed"; return; }
  found strobe < <(sed -E 's#^(\.\./)+[^ ]*/(2\.rtl)/#\2/#' strobe.out | sort -u)
}

# CDC, reset and clock checks with the checkrtl plugin, on the netlist of top
# after opt_dff, as the reset phase makes it: read_slang gives a synchronous
# reset as a mux before a $dff, which the plugin would take for logic before a
# synchronizer; opt_dff makes it the flop's reset pin.
#   checkrtl_models the plugin's pass (8ce297e2 or newer): plain RTL in place of
#                   the black boxes that have a model in our checkrtl_models
#                   (<name>.sv, -dir, ahead of the plugin's own: CC_SERDES,
#                   CC_FIFO_40K) or are listed in one-clock.txt (a clocked
#                   shell made from the ports). The checker follows clocks
#                   through them and sees what samples their pins. README.md
#                   there: the method, how to add one. NO_CHECKRTL_MODELS=1
#                   runs without the pass, to compare. CC_USR_RSTN stays a
#                   black box: a reset from the configuration, no clock
#   (defaults)      the plugin's -clock-buffers (CC_BUFG, ...) pass a clock on
#   -cdc-attr none  ASYNC_REG does not excuse a crossing: the plugin would
#                   accept a single marked flop with no second stage
#   -sdc            top.M2.sdc, the clocks of run-pnr.sh's default board (EVB:
#                   the same clocks on the same objects), the reference for
#                   rule sdc: every clock of the design declared, every declared
#                   clock on a real object, every crossing between two clocks
#                   declared asynchronous
#   -data           CHECKRTL_DATA, as design names: data registers of eduBOS5
#                   (a copy) the plugin takes for control, kept out of its RTL;
#                   ours carry (* checkrtl_data *)
# The rules are those on clocks and resets, sdc, and xctrl (17fbba4a or newer,
# uhdm2rtlil#1920): kind unreset_self (a register with no reset whose own
# value decides what it captures: X for ever) and kind unreset_control (a
# register with no reset whose X is taken by control) are findings.
# Then rstglitch once more with -all, in a run of its own (-all also widens
# cdc, rdc and cdcbus): kind gated, any logic on an asynchronous reset. No
# -testmode: the design has no scan test pin.
# Not rstmix: opt_dff makes a synchronous reset pin of any select that picks a
# constant, of either level. Widths, unused signals, latches and loops are the
# business of the verilator and yosys phases
CHECKRTL_RULES="cdc cdcbus cdcdup reconv rdc rstsync rstglitch rstclk clkdata clkgate clkedge looppath sdc xctrl"
CHECKRTL_DATA=(
  '*.cpu.dmem_wdat'  # eduBOS5's store data: taken by the SOC only on its write strobe
)
run_checkrtl() {
  [ -z "$SIM" ] || { skip checkrtl "sim view: the SerDes BFM is behavioural, not for synthesis tools"; return; }
  have "$YOSYS" || { skip checkrtl "$YOSYS not found"; return; }
  bb || { skip checkrtl "no GateMate stubs"; return; }
  if ! "$YOSYS" -m "$CHECKRTL" -p 'help checkrtl' > checkrtl.log 2>&1 ||
     ! grep -q '^ *checkrtl \[' checkrtl.log; then
    if [ -z "$CHECKRTL_SET" ] && grep -q 'checkrtl\.so: cannot open shared object file' checkrtl.log; then
      skip checkrtl "no checkrtl plugin in $YOSYS (set CHECKRTL=<checkrtl.so>)"
    else
      failed checkrtl "plugin $CHECKRTL does not load"
    fi
    return
  fi
  # older ones report every data register as unreset_control
  grep -q '^ *-data <pattern>' checkrtl.log ||
    { failed checkrtl "checkrtl plugin too old, need 17fbba4a or newer (no -data)"; return; }
  # a black box that has a model is that RTL here
  local rc models="checkrtl_models -dir $HERE/checkrtl_models -one-clock-file $HERE/checkrtl_models/one-clock.txt;"
  if [ -n "${NO_CHECKRTL_MODELS:-}" ]; then
    models=""
  elif ! "$YOSYS" -m "$CHECKRTL" -p 'help checkrtl_models' > checkrtl.log 2>&1 ||
       ! grep -q '^ *checkrtl_models \[' checkrtl.log; then
    failed checkrtl "checkrtl plugin too old, need 8ce297e2 or newer (no checkrtl_models pass)"
    return
  fi
  cp "$HERE/top.M2.sdc" .
  # CHECKRTL_MODELS_PATH unset: only our models and the plugin's
  env -u CHECKRTL_MODELS_PATH \
  "$YOSYS" $YOSYS_ARGS -m "$CHECKRTL" -q -l checkrtl.log -p "read_slang $SL_DEFS --top $TOP bb.v $SV; \
      $models hierarchy -check -top $TOP; \
      proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean; write_json checkrtl.net.json; \
      checkrtl $(printf -- '-rule %s ' $CHECKRTL_RULES) \
      $(printf -- '-data %s ' "${CHECKRTL_DATA[@]}") \
      -sdc top.M2.sdc -cdc-attr none -max-violations 0 -json checkrtl.json; \
      checkrtl -rule rstglitch -all -cdc-attr none \
      -max-violations 0 -json checkrtl.rstglitch.json" >/dev/null 2>&1
  rc=$?
  [ $rc -eq 0 ] && [ "$(grep -c '^==== end of checkrtl report' checkrtl.log)" -eq 2 ] &&
    [ -s checkrtl.json ] && [ -s checkrtl.rstglitch.json ] ||
    { failed checkrtl "exit $rc, no report"; return; }
  "$PYTHON" "$HERE/run-lint-checkrtl.py" checkrtl.json checkrtl.net.json checkrtl.rstglitch.json \
    > checkrtl.out 2>> checkrtl.log ||
    { failed checkrtl "report check failed"; return; }
  # paths relative to the work directory, as in the other phases; the models
  # by their folder
  found checkrtl < <(sed -E -e 's#^(\.\./)+[^ ]*/(2\.rtl|4\.build)/#\2/#' \
    -e 's#^[^ :]*/hw_build/(checkrtl_models/)#\1#' checkrtl.out | sort -u)
}

run_slang() {
  [ -z "$SIM" ] || { skip slang "sim view: the SerDes BFM is behavioural, not for synthesis tools"; return; }
  have "$YOSYS" || { skip slang "$YOSYS not found"; return; }
  bb || { skip slang "no GateMate stubs"; return; }
  "$YOSYS" $YOSYS_ARGS -q -l slang.log -p "read_slang $SL_DEFS --top $TOP -Wextra bb.v $SV" \
      >/dev/null 2>&1
  local rc=$?
  # the built-in read_slang prints "file:line:col: warning:" and "error:", the
  # yosys-slang plugin "file:line: Warning:", read_slang's elaboration errors
  # "file:line: ERROR:" (or "Error:"): bring all to the first form, so the
  # waivers match either and every error is a finding. A Yosys ERROR with no
  # source line is one too ("Design elaboration failed" only sums up the
  # errors above it). Paths come relative to the work directory, after any
  # ../. The stubs' and the SerDes model's warnings are not shown, their
  # errors are
  found slang < <(sed -E 's#^(\.\./)+[^ ]*/(2\.rtl|4\.build)/#\2/#;
                          s/^([^ :]+:[0-9]+): Warning:/\1:0: warning:/;
                          s/^([^ :]+:[0-9]+): (Error|ERROR):/\1:0: error:/;
                          /^ERROR: Design elaboration failed/d;
                          s/^ERROR: /yosys: error: /' slang.log |
                  grep -E '^([^ ]+: )?(warning|error):' |
                  grep -v -E '^(bb\.v|2\.rtl/1\.phy/2\.openSERDES_BFM/1\.gatemate/1\.model/ccfpga_serdes(\.BFM|_pkg)\.sv):[0-9:]+ warning:')
  exit_check slang $rc
}

run_verible() {
  have "$VERIBLE" || { skip verible "$VERIBLE not found"; return; }
  cp "$HERE/run-lint.verible" .
  "$VERIBLE" --rules_config=run-lint.verible $OWN > verible.log 2>&1
  local rc=$?
  [ $rc -le 1 ] || { failed verible "exit $rc"; return; }
  found verible < <(grep -E ':[0-9]+:[0-9]+' verible.log)
  exit_check verible $rc any
}

# The block benches, each with the defines its run script gives it. Sources: the sim view of the
# RTL (with the DMA blocks, 8.dma: top leaves them out while PLUS_DMA is 0,
# so their RTL findings count here), trn_compat, the WaveCrux views, and the
# bench directory's helpers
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
tb_hw_pio:
tb_link_counters:
tb_soc:
tb_dma_tags:
tb_dma_split:
tb_dma_tx:
tb_dma_table:
tb_dma_loop:
tb_dma_csr:
tb_dma_frame:"
run_bench() {
  have "$VERILATOR" || { skip bench "$VERILATOR not found"; return; }
  bb || { skip bench "no GateMate stubs (yosys-config)"; return; }
  local sv_sim shared model=2.rtl/1.phy/2.openSERDES_BFM/1.gatemate/1.model rc=0 n=0 top defs tb dir
  sv_sim=$(design_rtl 2.rtl sim | tr '\n' ' ')
  shared=$(render_rtl 2.rtl 2.rtl/sim/sim.filelist | tr '\n' ' ')
  [ -n "$sv_sim" ] && [ -n "$shared" ] || { failed bench "the file lists do not render"; return; }
  : > bench.log
  while IFS=: read -r top defs; do
    tb=$(ls 2.rtl/*/sim/$top.sv 2.rtl/*/*/sim/$top.sv 2>/dev/null | head -1)
    [ -n "$tb" ] || { failed bench "$top.sv not found"; return; }
    dir=$(dirname "$tb")
    n=$((n + 1))
    echo "-- $top $defs" >> bench.log
    "$VERILATOR" --lint-only -Wall -Wno-fatal --timing --timescale 1ns/10ps --top-module "$top" $defs -I"$model" \
      bb.v $sv_sim $shared $COMPAT 2.rtl/7.soc/CPU.eduBOS5/wavecrux/*.sv \
      $(ls "$dir"/*.sv | grep -v '/tb_') "$tb" >> bench.log 2>&1 || rc=1
  done <<< "$BENCHES"
  # the benches' own files only: the RTL's findings are the verilator phase's
  found bench < <(grep -E '^%Error|^%Warning-UNUSED[A-Z]*: 2\.rtl/([^/]+/){0,2}(sim|3\.sim)/|^%Warning-[A-Z]+: 2\.rtl/8\.dma/(test/)?[^/]+\.sv' bench.log |
                  grep -v -E ': Bits of [a-z ]*are not used:')
  exit_check bench $rc
  [[ ${RESULT[bench]} == FAILED* ]] || RESULT[bench]="${RESULT[bench]} ($n bench builds)"
}

for ph in $PHASES; do
  echo "== $ph"; run_${ph//-/_}  # names checked at start-up
done

echo; echo "== summary  ($VIEW view${LINT_WORK:+, $W})"
FAIL=0
for ph in $PHASES; do
  printf '  %-14s %s\n' "$ph" "${RESULT[$ph]}"
  case ${RESULT[$ph]} in skipped*|"0 finding"*) ;; *) FAIL=1 ;; esac
done
[ $FAIL = 1 ] || LINT_PASSED=1
exit $FAIL

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Oct 18, 2026
# -----------------------------------------------------------------------------
