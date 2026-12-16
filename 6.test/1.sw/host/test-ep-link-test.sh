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
#   kernel AER counter that grows, an EP link counter that grows (also across
#   its wrap from FFFF_FFFFh), and an older EP (link counters revision 1),
#   which is not judged on them. It also checks the BER line, -c's 32-bit
#   values and what the tool must not do: write the root port's AER status
#   while Linux's AER driver owns it (its aer_dev_* files), clear the EP's
#   link counters, print nan with -m 0. Built with gcc -Wall -Wextra and
#   ASan/UBSan.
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
# Vendor-Specific Capability at 40h, revision 2 (twelve 32-bit counters at
# 44h to 70h), its counters all 5; "mock 1": revision 1 (twelve bytes at 44h)
mock() {
    rm -rf "$T/devices" "$T/bus"
    mkdir -p "$D/$EP" "$T/bus"
    ln -s "$D" "$T/bus/$RP"
    ln -s "$D/$EP" "$T/bus/$EP"
    python3 - "$D" "$EP" "${1:-2}" << 'PY'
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
if rev >= 2:
    e[0x40:0x44] = struct.pack('<I', 0x033C0009 if rev == 3 else 0x02340009)
    e[0x44:0x74] = struct.pack('<12I', *[5] * 12)
else:
    e[0x40:0x44] = struct.pack('<I', 0x01100009)
    e[0x44:0x50] = bytes([5] * 12)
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
must "  ...BER < 3/bits, no error" grep -q 'EP RX: .*(2.5 GT/s x1, 10 bits a symbol), 0 code + disparity errors: BER < [56][.0-9]*e-10' "$T/out"

mock
( sleep 1.5; poke "$D/$EP/config" 0x4C 7 ) &        # code errors 5 -> 7
run "EP link counter grows" 1 -i 3 -t 0
must "  ...reported" grep -q 'FAIL: the EP counted code errors' "$T/out"
must "  ...in the BER" grep -q ' 2 code + disparity errors' "$T/out"

mock
poke "$D/$EP/config" 0x50 0xFFFFFFFE                 # disparity errors near the top
( sleep 1.5; poke "$D/$EP/config" 0x50 0x00000003 ) &  # ... and past it: 5 more
run "EP link counter wraps" 1 -i 3 -t 0
must "  ...5 counted, mod 2^32" grep -q 'disparity errors 5,' "$T/out"

mock 1
( sleep 1.5; poke "$D/$EP/config" 0x44 0x05050506 ) &  # revision 1: L0 exits 5 -> 6
run "older EP (revision 1): counters not judged" 0 -i 3 -t 0
must "  ...a note" grep -q 'revision 1' "$T/out"
must "  ...no BER" bash -c "! grep -q 'EP RX:' '$T/out'"

mock 3
aer_cor() {  # the AER driver's files, bad TLPs and receiver errors as given
    printf 'RxErr %d\nBadTLP %d\nBadDLLP 0\nRollover 0\nTimeout 0\nTOTAL_ERR_COR 0\n' "$1" "$2" > "$D/aer_dev_correctable"
}
aer_files 0
( sleep 1; poke "$D/$EP/config" 0x78 3; poke "$D/$EP/config" 0x64 8; aer_cor 0 3 ) &  # 3 corrupted, Naked, counted
run "-e 1: each corrupted TLP counted by EP and root port" 0 -e 1:100 -i 0 -t 2 -n 100 -m 0
must "  ...a host RX bound" grep -q 'host RX .*the root port shown to count each one' "$T/out"

mock 3
aer_files 0
( sleep 1; poke "$D/$EP/config" 0x78 3; poke "$D/$EP/config" 0x64 8; aer_cor 0 2 ) &  # the root port misses one
run "-e 1: the root port misses one" 1 -e 1:100 -i 0 -t 2 -n 100 -m 0
must "  ...reported" grep -q 'FAIL: the root port did not count each corrupted TLP' "$T/out"

mock
run "-e on an EP without error injection" 2 -e 1 -i 0 -t 1

mock
poke "$D/$EP/config" 0x48 0xDEADBEEF
run "-c: 32-bit values" 0 -c
must "  ...printed whole" grep -q 'link downs *3735928559' "$T/out"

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
