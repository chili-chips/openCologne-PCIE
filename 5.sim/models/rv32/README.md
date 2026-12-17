# RV32 ISS Model Integration for _openCologne-PCIE_

This directory holds the code that runs the [rv32](https://github.com/wyvernSemi/rv32/tree/main/iss) RISC-V instruction set simulator (ISS) as a program on the [VProc virtual processor](https://github.com/wyvernSemi/vproc), in the _openCologne-PCIE_ bench (`CPU=iss`). The ISS sources are in [`../../vip/rv32`](../../vip/rv32) (upstream `774d84fa`). The make file builds the library from them, with openPCIE's two fixes from [`rv32-openpcie.patch`](rv32-openpcie.patch) applied ([what they fix](../../README.md#vip-versions-and-local-changes)). VProc code needs only one ISS header, `rv32.h`, to reach all of the model's features.

## File Organisation

The integration code is in `usercode`:

| Files | Holds |
|---|---|
| `VUserMain0.cpp`, `VUserMain0.h` | the main program and the ISS callbacks |
| `vuserutils.cpp`, `vuserutils.h` | option parsing and state dumps |
| `rv32_timing_config.h` | the core timing models |
| `rv32_cache.cpp`, `rv32_cache.h` | the instruction cache model |
| `mem_vproc_api.cpp`, `mem_vproc_api.h` | memory access, over the bus or direct |
| `uart.cpp`, `uart.h` | the UART model |

## Main Program

`VUserMain0` is the entry point of VProc node 0, the CPU node of the bench. It also defines the ISS callbacks for memory accesses (`ext_mem_access`) and interrupts (`iss_int_callback`), and a callback for the VProc interrupts (`vproc_irq_callback`). Its flow:

```
    Register the VProc interrupt callback (it also tracks the SOC reset)
    Parse the vusermain.cfg file for integration and ISS configurations
    Create an rv32 ISS object
    Run pre-setup function to configure the model and the integration code (register callbacks, timings, cache, etc.)
    if GDB mode
        if specified, load an ELF executable program
        call the ISS GDB processing function to accept commands from an attached gdb until quit
    else
        load specified ELF executable program
        wait for the SOC reset release
        run the ISS until exit
    Run post run action function to display state and clean up
    clean up
    Sleep program to allow simulation to continue
```

A class in `rv32_timing_config.h` configures the ISS's timing model. It hides the call to the ISS's timing update method behind ready-made models for the seven instruction categories the ISS knows. It has timing models for these cores:

* PicoRV32
* eduBOS5, 2-stage pipeline
* eduBOS5, 3-stage pipeline
* Ibex with a single-cycle multiplier
* Ibex with a fast multi-cycle multiplier
* Ibex with a slow multi-cycle multiplier

A new core goes into this file, and into `parseArgs` in `vuserutils.cpp`, so that `vusermain.cfg` can select it.

## User Callback Functions

### External Memory Access Callback

The ISS calls this function on every memory access: loads, stores, atomics. It gets an access type, an address and a reference to a data word. It also gets a time in cycles, as the ISS reckons it from the instructions it ran and its timing model, including the wait states the callback returned before. Its flow:

```
    // Synchronisation
    Calculate the difference in ISS time reckoning since last call.
    if not doing a mem access over simulation bus
        if (difference greater than a maximum)
            Call 'tick' VProc API call for the difference number of cycles
    else
        Call 'tick' VProc API call for the difference number of cycles

    // Software interrupt
    if addr in s/w interrupt range and writing
        set the software irq state to data[0]

    // Memory access
    Switch on type
       For data reads:
            Do read access for appropriate size
            Set read wait state value
       For Instruction reads:
            read word
            if enabled, update cache and get hit/miss and update
            Set wait state based on hit/miss
        For data writes:
            Do write access for appropriate size
            Set read wait state value
        For invalid type:
            Flag access not processed by callback

    Return processed wait states or not processed
```

The accesses go through the functions in `mem_vproc_api.cpp`. They hide whether an access uses the VProc API or the mem_model API. An address in the configured external range becomes a VProc call, a transaction on the CPU's bus in the simulation. Any other address goes straight to the memory model's direct API, with no bus transaction. Any mem_model component in the bench still sees these updates, and the processor sees, through the same API, what HDL writes through a mem_model component.

The cache model in `rv32_cache.cpp` holds no data. It only tracks which addresses are cached, to work out a hit or a miss, and updates its state for each address that missed.

### Interrupt Callbacks

`vproc_irq_callback` fetches the interrupt state from the HDL, and `iss_int_callback` passes it to the ISS, together with the software interrupt set above. The ISS gets the OR of the bits below and takes any non-zero value as an active interrupt:

* bit 0: the UART interrupt model;
* bit 2: the software interrupt;
* bits 2:0 from VProc: external interrupts, tied to 0 in this bench;
* VProc bit 3: the SOC reset, not an interrupt. The ISS starts at its release ([`soc_cpu.VPROC.sv`](../soc_cpu.VPROC.sv)).

## Utility Functions

`vuserutils.cpp` provides three functions. `parseArgs` configures the ISS and the integration code. It takes `argc` and `argv` like a C `main`, but code on the virtual processor cannot see the simulator's command line, so `VUserMain0` passes 0 and `NULL`. It then reads `vusermain.cfg` instead, with lines of the form `vusermain<X> [options]`: X is the node number (0 here), followed by the options that would have been on the command line. [The CPU node](../../README.md#the-cpu-node-three-ways-to-run-the-socs-software) lists them. `parseArgs` fills two configuration structures, one for the ISS and one for the integration code.

When the ISS exits, which it can be configured to do for several reasons, the post-run actions (`post_run_actions` in `VUserMain0.cpp`) can dump the registers (`reg_dump`) and the CSRs (`csr_dump`).

If the ISS ran a given number of instructions and halted, the pre-run setup and post-run actions sample the time and print the execution rate in MIPS.

## Test Example

A small RISC-V assembly test is in `riscvtest`: `main.s`, its build script `rv_asm.sh`, and a pre-built binary, `main.bin`. It writes over the HDL bus to memory, reads it back and checks it. Select it in `vusermain.cfg` with the `-t` option.

--------------------
#### End of Document
