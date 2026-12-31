# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   rc-interop.py: the RC over JTAG, in Vivado
#
#   Line protocol on a TCP socket from rc-interop.py, one command a line:
#     program BIT      load the Artix-7; answers its device name
#     run ROUNDS MS    reset the RC, wait up to MS for its result; answers
#                      result, status, milliseconds, then the 80-word report
#     dump OFF N       N DWs of the RC's memory from byte OFF
#   Each answer is "ok ..." or "error <message>".
#==========================================================================

# fpgacapZero's EIO in the RC build (openPCIE RC_opensource.sv). Ins: +0x10
# dbg_data, +0x14 fw_result, +0x18 {fw_pass, link up, LTSSM}. Outs: +0x100
# [23:0] dbg_addr, [31] dbg_rst; +0x104 dbg_arg
set EIO     0x8000
# the report in the RC's memory: 256 KB less 4 KB (openPCIE interop.h REPORT_OFF)
set REPORT  0x3F000

# One 49-bit DR scan: [48] write, [47:32] address, [31:0] data. It returns
# the data of the scan before: a read needs two
proc dr {w a d} {
  set v [expr {(wide($w) << 48) | (wide($a) << 32) | (wide($d) & 0xFFFFFFFF)}]
  return [expr {"0x[scan_dr_hw_jtag 49 -tdi [format %013llx $v]]" & 0xFFFFFFFF}]
}
proc rd {a}   { dr 0 $a 0; return [dr 0 $a 0] }
proc wr {a d} { dr 1 $a $d }

# the JTAG core: BSCANE2 USER1, IR 0x02
proc jtag_open {} {
  open_hw_target -jtag_mode on
  run_state_hw_jtag RESET
  run_state_hw_jtag IDLE
  scan_ir_hw_jtag 6 -tdi 02
}

# the EIO's ID, "IO" in its low half: the right RC build is loaded
proc eio_check {} {
  global EIO
  set v [rd $EIO]
  if { ($v & 0xFFFF) != 0x494F } {
    error [format "no openPCIE interop build in the Artix-7 (JTAG core answers %08x)" $v]
  }
}

# n DWs of the RC's memory from byte off: dbg_addr picks the DW, dbg_data
# shows it. Each scan reads one and sets the next address
proc mem {off n} {
  global EIO
  set l {}
  wr [expr {$EIO + 0x100}] $off
  for {set i 1} {$i <= $n} {incr i} {
    dr 0 [expr {$EIO + 0x10}] 0
    lappend l [format %08x [dr 1 [expr {$EIO + 0x100}] [expr {$off + 4 * $i}]]]
  }
  return $l
}

# load the bitstream, then open the JTAG core again
proc cmd_program {bit} {
  catch { close_hw_target }
  open_hw_target
  set dev [lindex [get_hw_devices -quiet xc7a*] 0]
  if { $dev eq "" } { error "no Artix-7 on the JTAG cable" }
  current_hw_device $dev
  set_property PROGRAM.FILE $bit $dev
  program_hw_devices $dev
  close_hw_target
  jtag_open
  return $dev
}

# The test: the rounds into dbg_arg, then 100 ms of dbg_rst. That resets the
# RC: link training, enumeration, its firmware's test. Then poll fw_result,
# 0 while it runs
proc cmd_run {rounds ms} {
  global EIO REPORT
  eio_check
  wr [expr {$EIO + 0x104}] $rounds
  wr [expr {$EIO + 0x100}] 0x80000000
  after 100
  wr [expr {$EIO + 0x100}] 0
  set t0  [clock milliseconds]
  set res 0
  while { [clock milliseconds] - $t0 < $ms } {
    set res [rd [expr {$EIO + 0x14}]]
    if { $res != 0 } break
    after 20
  }
  set st [rd [expr {$EIO + 0x18}]]
  return [concat [format "%08x %08x" $res $st] [expr {[clock milliseconds] - $t0}] [mem $REPORT 80]]
}

# ---- The server: rc-interop.py listens, we connect to its port -------------------
set s [socket 127.0.0.1 [lindex $argv 0]]
fconfigure $s -buffering line -translation lf
if { [catch {
  open_hw_manager
  connect_hw_server -allow_non_jtag
  jtag_open
} msg] } {
  puts $s "error [string map {\n { }} $msg]"
  exit 1
}
puts $s "ok ready"
while { [gets $s line] >= 0 } {
  if { [catch {
    switch -- [lindex $line 0] {
      program { set r [cmd_program [lindex $line 1]] }
      run     { set r [cmd_run [lindex $line 1] [lindex $line 2]] }
      dump    { set r [mem [lindex $line 1] [lindex $line 2]] }
      default { error "unknown command" }
    }
  } msg] } {
    puts $s "error [string map {\n { }} $msg]"
  } else {
    puts $s "ok $r"
  }
}
close_hw_target
close_hw_manager

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 23, 2026
# -----------------------------------------------------------------------------
