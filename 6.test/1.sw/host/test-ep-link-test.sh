#!/bin/bash
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   test-ep-link-test.sh: ep-link-test against a mock sysfs tree, no board,
#   no root. The EP (1397:CC00) sits below a root port; their config files
#   hold the capabilities the tool looks for, BAR0 is a 4 KB file. Each case
#   sets up one fault and checks the exit code (0 PASS, 1 FAIL): a dead EP
#   (reads all ones), no read checked, an uncorrectable error, a retrain, a
#   kernel AER counter that grows, an EP link counter that grows (each of
#   the five, also across its wrap from FFFFh), an error in the EP's AER, and
#   an older EP (link counters revision 3), whose counters are not read. It
#   also checks the BER line, -c's 16-bit values and what the tool must not
#   do: write the root port's AER status while Linux's AER driver owns it
#   (its aer_dev_* files), clear the EP's link counters, print nan with -m 0.
#   Built with gcc -Wall -Wextra and ASan/UBSan.
#
#   Usage: bash test-ep-link-test.sh [ep-link-test.c]   (Linux or WSL: gcc,
#          python3; default: the one next to it)
#==========================================================================

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${1:-$HERE/ep-link-test.c}
T=$(mktemp -d)
trap 'kill $(jobs -p) 2> /dev/null; rm -rf "$T"' EXIT
BIN=$T/ep-link-test
gcc -O1 -g -Wall -Wextra -fsanitize=address,undefined -fno-omit-frame-pointer \
    -o "$BIN" "$SRC" -lm || exit 2
export ASAN_OPTIONS=detect_leaks=0 UBSAN_OPTIONS=halt_on_error=1

RP=0000:00:01.0
EP=0000:01:00.0
D=$T/devices/pci0000:00/$RP

# the mock: a fresh tree for each case. Root port: PCIe capability at 40h
# (Link Status 0011h: 2.5 GT/s, x1), AER at 100h; EP: the link counters'
# Vendor-Specific Capability at 40h, revision 4 (five 16-bit counters, two a
# DW at 44h to 4Ch), its counters all 5, and AER at 100h; "mock 5": revision
# 5 (and error injection, 50h and 54h); "mock 3": an older bitstream
mock() {
    rm -rf "$T/devices" "$T/bus"
    mkdir -p "$D/$EP" "$T/bus"
    ln -s "$D" "$T/bus/$RP"
    ln -s "$D/$EP" "$T/bus/$EP"
    python3 - "$D" "$EP" "${1:-4}" << 'PY'
import struct, sys
d, ep, rev = sys.argv[1], sys.argv[2], int(sys.argv[3])
rp = bytearray(4096)
rp[0x34] = 0x40
rp[0x40:0x42] = bytes([0x10, 0x00])
rp[0x52:0x54] = struct.pack('<H', 0x0011)
rp[0x100:0x104] = struct.pack('<I', 0x00010001)
open(d + '/config', 'wb').write(rp)
e = bytearray(4096)
e[0x34] = 0x40
if rev >= 4:
    e[0x40:0x44] = struct.pack('<I', 0x05180009 if rev == 5 else 0x04100009)
    e[0x44:0x4E] = struct.pack('<5H', *[5] * 5)
else:
    e[0x40:0x44] = struct.pack('<I', 0x033C0009)
    e[0x44:0x7C] = struct.pack('<14I', *[5] * 14)
e[0x100:0x104] = struct.pack('<I', 0x00010001)
open(d + '/' + ep + '/config', 'wb').write(e)
open(d + '/' + ep + '/resource0', 'wb').write(bytes(4096))
PY
    echo 0x1397 > "$D/$EP/vendor"
    echo 0xcc00 > "$D/$EP/device"
    : > "$D/$EP/enable"
}

# the kernel's AER counters (aer_dev_*): the driver is bound
aer_files() {
    printf 'RxErr 0\nBadTLP 0\nBadDLLP 0\nRollover 0\nTimeout 0\nTOTAL_ERR_COR 0\n' > "$D/aer_dev_correctable"
    printf 'DLP 0\nTOTAL_ERR_FATAL 0\n' > "$D/aer_dev_fatal"
    printf 'DLP 0\nTOTAL_ERR_NONFATAL %d\n' "${1:-0}" > "$D/aer_dev_nonfatal"
}

# 32-bit little-endian value into a file at an offset
poke() {
    python3 -c "import struct,sys; f=open(sys.argv[1],'r+b'); f.seek(int(sys.argv[2],0)); f.write(struct.pack('<I',int(sys.argv[3],0)))" "$@"
}

# 16 bits: one link counter
poke16() {
    python3 -c "import struct,sys; f=open(sys.argv[1],'r+b'); f.seek(int(sys.argv[2],0)); f.write(struct.pack('<H',int(sys.argv[3],0)))" "$@"
}

# a file's modification time, ns: a write of the same bytes changes it too
mtime() {
    python3 -c "import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)" "$1"
}

fails=0
run() {  # name, expected exit code, ep-link-test options
    local name=$1 want=$2
    shift 2
    EP_LINK_TEST_SYSFS=$T/bus "$BIN" "$@" > "$T/out" 2>&1
    local got=$?
    if [ $got = "$want" ]; then
        echo "ok    $name (exit $got)"
    else
        echo "FAIL  $name: exit $got, $want expected"
        sed 's/^/      /' "$T/out"
        fails=$((fails + 1))
    fi
}
must() {  # name, a command that must succeed
    local name=$1
    shift
    if "$@"; then echo "ok    $name"; else echo "FAIL  $name"; fails=$((fails + 1)); fi
}

mock
run "healthy EP, idle reads checked" 0 -i 2 -t 0

mock
run "no read checked (-i 0 -t 0)" 1 -i 0 -t 0

mock
( while :; do head -c 4096 /dev/zero | tr '\0' '\377' | dd of="$D/$EP/resource0" conv=notrunc status=none; sleep 0.05; done ) &
W=$!
run "dead EP: reads all ones" 1 -i 2 -t 0
kill $W
must "  ...reported as all ones" grep -q '[1-9][0-9]* of them all ones' "$T/out"

mock
poke "$D/config" 0x104 0x00000020
run "uncorrectable error, no AER driver" 1 -i 2 -t 0

mock
( sleep 1.5; poke "$D/config" 0x50 0x00010000 ) &   # Link Status 0011h -> 0001h: width 0, a drop
run "link drop" 1 -i 3 -t 0

mock
( sleep 1.5; poke "$D/config" 0x50 0x08110000 ) &   # Link Training set
run "retrain" 1 -i 3 -t 0

mock
poke "$D/config" 0x34 0x00000000   # the root port: no capability list, so no Link Status
run "root port without a PCIe capability: no drop counted" 0 -i 3 -t 0
must "  ...a note" grep -q "no Link Status: assumed" "$T/out"

mock
aer_files 0
poke "$D/config" 0x104 0x00000020   # the driver's to read and clear, not ours
t0=$(mtime "$D/config")
run "AER driver bound, its counters still" 0 -i 2 -t 0
must "  ...root port config not written" [ "$(mtime "$D/config")" = "$t0" ]

mock
aer_files 0
( sleep 1.5; aer_files 1 ) &
run "AER driver bound, a non-fatal error counted" 1 -i 3 -t 0

mock
run "healthy EP: a BER bound" 0 -i 2 -t 0
must "  ...BER < 3/bits, no error" grep -q 'EP RX: .*(2.5 GT/s x1, 10 bits a symbol), 0 code errors: BER < [56][.0-9]*e-10' "$T/out"

# each counter where the layout puts it: A4h [15:0] code errors to ACh [15:0]
# link downs (here 44h to 4Ch)
off=(0x44 0x46 0x48 0x4A 0x4C)
name=("code errors" "Naks received" "Recoveries" "replay timeouts" "link downs")
for i in 0 1 2 3 4; do
    mock
    ( sleep 1.5; poke16 "$D/$EP/config" "${off[$i]}" 7 ) &   # 5 -> 7
    run "EP link counter grows: ${name[$i]}" 1 -i 3 -t 0
    must "  ...reported" grep -q "FAIL: the EP counted ${name[$i]}" "$T/out"
    must "  ...by 2" grep -q "${name[$i]} 2" "$T/out"
done
must "  ...code errors in the BER" grep -q ' 0 code errors: BER' "$T/out"

mock
( sleep 1.5; poke16 "$D/$EP/config" 0x44 7 ) &
run "EP code errors in the BER" 1 -i 3 -t 0
must "  ...2 counted" grep -q ' 2 code errors: BER' "$T/out"

mock
poke16 "$D/$EP/config" 0x48 0xFFFE                   # Recoveries near the top
( sleep 1.5; poke16 "$D/$EP/config" 0x48 0x0003 ) &  # ... and past it: 5 more
run "EP link counter wraps" 1 -i 3 -t 0
must "  ...5 counted, mod 2^16" grep -q 'Recoveries 5,' "$T/out"
must "  ...its neighbours untouched" grep -q 'Naks received 0, Recoveries 5, replay timeouts 0' "$T/out"

mock
( sleep 1.5; poke "$D/$EP/config" 0x110 0x00000040 ) &  # the EP's AER: a Bad TLP
run "EP AER: a correctable error" 1 -i 3 -t 0
must "  ...reported" grep -q "FAIL: correctable errors in the EP's AER" "$T/out"

mock
poke "$D/$EP/config" 0x104 0x00001000                 # the EP's AER: a Poisoned TLP
run "EP AER: an uncorrectable error" 1 -i 2 -t 0
must "  ...reported" grep -q "FAIL: uncorrectable errors in the EP's AER" "$T/out"

mock 3
( sleep 1.5; poke "$D/$EP/config" 0x44 6 ) &
run "older EP (revision 3): counters not read" 0 -i 3 -t 0
must "  ...a note" grep -q 'revision 3, an older bitstream: not read' "$T/out"
must "  ...no BER" bash -c "! grep -q 'EP RX:' '$T/out'"

mock 5
aer_cor() {  # the AER driver's files, bad TLPs and receiver errors as given
    printf 'RxErr %d\nBadTLP %d\nBadDLLP 0\nRollover 0\nTimeout 0\nTOTAL_ERR_COR 0\n' "$1" "$2" > "$D/aer_dev_correctable"
}
aer_files 0
( sleep 1; poke "$D/$EP/config" 0x54 3; poke16 "$D/$EP/config" 0x46 8; aer_cor 0 3 ) &  # 3 corrupted, Naked, counted
run "-e 1: each corrupted TLP counted by EP and root port" 0 -e 1:100 -i 0 -t 2 -n 100 -m 0
must "  ...a host RX bound" grep -q 'host RX .*the root port shown to count each one' "$T/out"

mock 5
aer_files 0
( sleep 1; poke "$D/$EP/config" 0x54 3; poke16 "$D/$EP/config" 0x46 8; aer_cor 0 2 ) &  # the root port misses one
run "-e 1: the root port misses one" 1 -e 1:100 -i 0 -t 2 -n 100 -m 0
must "  ...reported" grep -q 'FAIL: the root port did not count each corrupted TLP' "$T/out"

mock
run "-e on an EP without error injection" 2 -e 1 -i 0 -t 1

mock
poke "$D/$EP/config" 0x48 0xDEADBEEF
run "-c: 16-bit values, two a DW" 0 -c
must "  ...Recoveries" grep -q 'Recoveries *48879' "$T/out"
must "  ...replay timeouts" grep -q 'replay timeouts *57005' "$T/out"
must "  ...the EP's AER" grep -q 'AER correctable *0x00000000' "$T/out"

mock
t0=$(mtime "$D/$EP/config")
run "traffic, -m 0" 0 -i 0 -t 1 -n 100 -m 0
must "  ...no nan" bash -c "! grep -q nan '$T/out'"
must "  ...EP link counters not cleared" [ "$(mtime "$D/$EP/config")" = "$t0" ]

echo "test-ep-link-test: $fails failed"
[ $fails = 0 ]

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        April 2025
# -----------------------------------------------------------------------------
