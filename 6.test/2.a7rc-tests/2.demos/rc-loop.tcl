# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   rc_loop.py: the JTAG cable, in xsdb
#==========================================================================

# Protocol, one line a command over the socket from rc_loop.py:
#   program {file}  load the Artix-7
#   clock HZ        set the cable's clock
#   scan N CAP      then 7*N bytes: N shifts of 49 bits, captured if CAP is 1
# Answer: "ok LEN", a newline and LEN bytes; or "error WHY"

# The result format of one shift in an xsdb sequence, an xsdb internal
set SHIFT_FMT "a{ssbio{value i state s bitswap b detect b compare b}}"

# Loads the bitstream into the first xc7a target
proc cmd_program {bit} {
  targets -set -filter {name =~ "xc7a*"}
  fpga -file $bit
  return ""
}

# Sets the cable's clock; returns the clock it took
proc cmd_clock {hz} {
  jtag targets -set -filter {level == 0}
  return [jtag frequency $hz]
}

# n data shifts of 49 bits behind the 6-bit instruction 2, USER1, all in one sequence.
# The shifts go straight into the sequence's dict, not by n shift calls
proc cmd_scan {n cap data} {
  global SHIFT_FMT
  jtag targets -set -filter {name =~ "xc7a*"}
  set s [jtag sequence]
  $s irshift -state IDLE -integer 6 2
  dict with ::xsdb::jtag::sequences [string trimleft $s :] {
    append fmt [string repeat $SHIFT_FMT $n]
    lappend cmds {*}[lrepeat $n [list shift d $cap 49 {state IDLE}]]
    append inbuf $data
  }
  set r [$s run -binary -single]
  $s delete
  return $r
}

# The socket rc_loop.py listens on; its port is the first argument
set c [socket 127.0.0.1 [lindex $argv 0]]
fconfigure $c -translation binary -buffersize 1000000
proc answer {what data} {
  global c
  puts -nonewline $c "$what\n$data"
  flush $c
}
if { [catch { connect } msg] } {
  answer "error [string map {\n { }} $msg]" ""
  exit 1
}
# Connected to the hw_server: say so, then serve commands until the socket closes
answer "ok 0" ""
while { [gets $c line] >= 0 } {
  if { [catch {
    switch -- [lindex $line 0] {
      program { set r [cmd_program [lindex $line 1]] }
      clock   { set r [cmd_clock [lindex $line 1]] }
      scan {
        lassign $line - n cap
        set data [read $c [expr {7 * $n}]]
        set r [cmd_scan $n $cap $data]
      }
      default { error "unknown command" }
    }
  } msg] } {
    answer "error [string map {\n { }} $msg]" ""
  } else {
    answer "ok [string length $r]" $r
  }
}
disconnect
exit

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 25, 2026
# -----------------------------------------------------------------------------
