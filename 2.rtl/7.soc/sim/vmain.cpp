// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   main() of tb_soc (run-soc.sh) and of 5.sim's tb: Verilator's own
//   (--binary), with the assertions off at the start. Registers may start at
//   random values (INIT_SEED), and a `unique if' on a flop with no reset
//   would fire before the reset acts; $assertoff does not stop it (Verilator
//   5.055). The bench turns them on ($asserton) after its reset.
//==========================================================================
#include "verilated.h"
#include "Vtb.h"

int main(int argc, char** argv, char**) {
  const std::unique_ptr<VerilatedContext> contextp{new VerilatedContext};
  contextp->threads(1);
  contextp->commandArgs(argc, argv);
  contextp->assertOn(false);
#if VM_TRACE
  contextp->traceEverOn(true);  // for $dumpvars
#endif
  const std::unique_ptr<Vtb> topp{new Vtb{contextp.get(), ""}};

  // until $finish
  while (!contextp->gotFinish()) {
    topp->eval();
    if (!topp->eventsPending()) break;
    contextp->time(topp->nextTimeSlot());
  }
  if (!contextp->gotFinish()) {
    VL_DEBUG_IF(VL_PRINTF("+ Exiting without $finish; no events left\n"););
  }
  topp->final();
  contextp->statsPrintSummary();
  return 0;
}

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
