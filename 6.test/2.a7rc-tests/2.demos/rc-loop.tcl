# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   rc_loop.py: the JTAG cable, in xsdb
#==========================================================================

set SHIFT_FMT "a{ssbio{value i state s bitswap b detect b compare b}}"

proc cmd_program {bit} {
  targets -set -filter {name =~ "xc7a*"}
  fpga -file $bit
  return ""
}

proc cmd_clock {hz} {
  jtag targets -set -filter {level == 0}
  return [jtag frequency $hz]
}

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
