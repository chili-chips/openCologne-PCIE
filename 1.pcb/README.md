# PCB Description

This is work area for the PCB-related thoughts and explanations, including the steps and results for conducting high-speed [openEMS](https://docs.openems.de) simulations.

---
## M2 card
<div align="center">
   <a href="https://canva.link/vyykwt6k7odhs3t" target="_blank" rel="noopener">
     <img width="70%" alt="ULX5M-M2 promo video (click to watch with sound)" src="../0.doc/1.pcb/Intergalaktik-ULX5M.png">
  </a>
</div>

---
#### Ver1
✅ Error-free data transfer at 1.25Gbps

✅ Within the PCIe spec (BER 1e-12) at 2.5Gbps: on the slot card in a CM5, per load under DMA, BER < 9.8e-14 on one 4.2 h load and < 9.8e-13 on each 25-minute load; the M.2 card has not run openCologne-PCIE yet, its SerDes link to the v005 GS board < 1e-12 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)). The extra power filtering still goes into the Ver2 board

❌ We did not manage to get higher than 2.5Gbps connections between v005 GS and M2 Ver1
 
<div align="center">
  <img alt="ULX5M M.2 V1.0 card, top side" width="36%" src="../0.doc/1.pcb/ulx5m-m2.1--Top.jpg">
  <img alt="ULX5M M.2 V1.0 card, bottom side" width="45%" src="../0.doc/1.pcb/ulx5m-m2.2--Bottom.jpg">
</div>
  
<div align="center">
  <img alt="ULX5M M.2 V1.0 Messy Test Setup" width="45%" src="../0.doc/1.pcb/M2-Ver1--Messy-Test-Setup.jpg">
  <img alt="PCIE-interop-with-RPI5.FlatCable.png" width="22%" src="../0.doc/1.pcb/PCIE-interop-with-RPI5.FlatCable.png">
  <img alt="ULX5M M.2 V1.0 SerDes Settings" width="41%" src="../0.doc/1.pcb/test-results/serdes-test-results---2026-10-18.settings2.png">
  <img alt="ULX5M M.2 V1.0 Test Results with extra filters" width="45%" src="../0.doc/1.pcb/test-results/serdes-test-results---2026-10-26--with-extra-filters.png">
</div>

For comparison, see our [2.5Gbps SerDes settings](https://github.com/chili-chips/openCologne-PCIE/blob/main/2.rtl/1.phy/1.serdes-test.STANDALONE/README.md#serdes-loopback-tests) for a standalone PRBS loopback test on CologneChip EVK.
<div align="center">
  <img alt="Chili.CHIPS Serdes Loopback Jig" width="45%" src="../0.doc/1.pcb/Chili-SerDes-Loopback.jpg">
</div>

Here is CologneChip own test jig for SerDes characterization, which achieved 3Gbps error-free operation.
<div align="center">
  <img alt="CologneChip Serdes Characterization Jig" width="45%" src="../0.doc/1.pcb/CologneChip-Serdes-Characterization-Jig.png">
</div>

---
#### Ver2 ✅
For better Signal Integrity (SI) FPGA is moved next to edge connector. Power filtering that came out of our experimentation with Ver1 was also added. With all that, we are hoping for 5Gbps on Take2🤞.

<div align="center">
  <img alt="ULX5M M.2 V2 card, top side (render)" width="60%" src="../0.doc/1.pcb/ulx5m-m2-v2--1.top.jpg">
  <img alt="ULX5M M.2 V2 card, bottom side (render)" width="60%" src="../0.doc/1.pcb/ulx5m-m2-v2--2.bottom.jpg">
</div>

The ULX5M-M2 v0.2 boards are made (2026-11-01). Bare boards, top and bottom, and the first one assembled: GateMate, SDRAM, eight LEDs, three buttons and USB-C.

<div align="center">
  <img alt="ULX5M-M2 v0.2, bare board in its panel" width="45%" src="../0.doc/1.pcb/PCIE-M2.Rev2.png">
  <img alt="ULX5M-M2 v0.2, bare board, top side" width="45%" src="../0.doc/1.pcb/PCIE-M2.Rev2.3.jpg">
</div>
<div align="center">
  <img alt="ULX5M-M2 v0.2, bare board, bottom side: power and JTAG" width="45%" src="../0.doc/1.pcb/PCIE-M2.Rev2.4.jpg">
  <img alt="ULX5M-M2 v0.2, assembled: GateMate, SDRAM, LEDs, buttons, USB-C" width="45%" src="../0.doc/1.pcb/PCIE-M2.Rev2.2.jpg">
</div>

On a Raspberry Pi CM5 IO board (2026-11-24): the v0.2 card in its M.2 slot, a Raspberry Pi Pico as its JTAG probe. Loading a bitstream: [4.build](../4.build/README.md#load-the-bitstream).

<div align="center">
  <img alt="ULX5M-M2 v0.2 in the M.2 slot of a Raspberry Pi CM5 IO board, a Pico as JTAG" width="60%" src="../0.doc/1.pcb/test-results/serdes-test-jig---2026-11-24.jpg">
</div>


**Before using the SDRAM:** the IS42S16320D is a 3.3 V part; on Ver1 (v001) `SDRAM_VCC` is on 1.8 V. Check `SDRAM_VCC` on the board in hand.

**Pins:** [`4.build/hw_build/top.M2.ccf`](../4.build/hw_build/top.M2.ccf), the published schematic's pinout (`run-pnr.sh`'s default board). Ver1 is not supported.

For additional detail, check the source repo:
- https://github.com/intergalaktik/ulx5m-m2

While not the direct outcome of our project, the CologneChip PCIE card is also a good reference
- https://github.com/colognechip/gatemate-pcie-evb

---  
## PCIE Edge/Slot card

Just for illustration, and to get the ball rolling, here is an earlier attempt at PCIE Edge/Slot EndPoint card. 

<div align="center">
  <img alt="Earlier ULX4M PCIe slot edge card prototype" width="45%" src="../0.doc/1.pcb/ULX4M-PCIe-IO.beta_v2.png">
</div>

---
#### Ver1 ✅

<div align="center">
  <img alt="Earlier ULX4M PCIe slot edge card prototype" width="45%" src="../0.doc/1.pcb/PCIe_1X.png">
</div>

The ULX5-PCIe v0.1 boards: bare, then assembled with the GateMate, SDRAM, a Raspberry Pi Pico as programmer and USB-C, and in a slot of the openPCIE backplane. As built, v0.1 does not route PCIE REFCLK to the SerDes ([#36](https://github.com/chili-chips/openCologne-PCIE/issues/36)). On the lab's Raspberry Pi CM5, the card's REFCLK comes from the CM5 host: a common clock (confirmed 2026-12-09). Our core needs that: it does no SKP clock correction ([#26](https://github.com/chili-chips/openCologne-PCIE/issues/26)).

This card ran the board tests of [#58](https://github.com/chili-chips/openCologne-PCIE/issues/58) on the CM5: PIO and DMA traffic, 15 loads, no data corruption. How a load is done: [Load the bitstream](../4.build/README.md#load-the-bitstream).

<div align="center">
  <img alt="ULX5-PCIe v0.1, bare board" width="45%" src="../0.doc/1.pcb/PCIE-Slot.Rev1.1.png">
  <img alt="ULX5-PCIe v0.1, assembled: GateMate, SDRAM, Raspberry Pi Pico, USB-C" width="45%" src="../0.doc/1.pcb/PCIE-Slot.Rev1.2.png">
</div>
<div align="center">
  <img alt="ULX5-PCIe v0.1 in a slot of the openPCIE backplane" width="30%" src="../0.doc/1.pcb/PCIE-Slot.Rev2.In-Backplane.jpg">
</div>

On a Raspberry Pi CM4 IO board (2026-12-01): an ECP5 card on the base board, the GateMate slot card in the PCIe slot.

<div align="center">
  <img alt="Raspberry Pi CM4 IO board with an ECP5 card, and the GateMate slot card in its PCIe slot" width="60%" src="../0.doc/1.pcb/test-results/serdes-test-jig--2026-12-01--ECP5-on-Baseboard--GateMate-on-PCIE.jpg">
</div>

For additional detail, check the source repo:
- https://github.com/intergalaktik/ulx5-PCIe-1x

Ver2 of the slot card is in the works.

---
#### Interoperability test, part 1: Raspberry Pi, 2026-11-20

> **One part of a multi-way interoperability test.** Our GateMate endpoint is to be validated against several hosts and link partners, not one:
> - **Raspberry Pi** CM5 (BCM2712) as Root Complex: this part; our endpoint has since run PIO and DMA on it ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58))
> - a **Linux PC**: planned
> - the **Artix-7 Root Complex** of [openPCIE](https://github.com/chili-chips/openPCIE): planned
> - our **[openPCIE backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb)**, through its **ASM1184e PCIe switch**: planned
>
> In this first part, an ECP5 card running another open-source endpoint, [pci_eerie](https://github.com/regymm/pci_eerie), serves as a second, independent endpoint on the same Raspberry Pi host: a reference point, one small facet of the whole validation.

A Raspberry Pi CM5 (BCM2712) as Gen1 Root Complex; the ECP5 on the ULX4M-PCIe-IO board as reference endpoint, through an M.2-to-slot adapter; a Raspberry Pi Pico as JTAG probe. The reference endpoint's Gen1 link was stable. That day the GateMate endpoint's Gen1 link to the BCM2712 was still unstable; the cause, untimed SerDes TX inputs, and its fix came later ([#35](https://github.com/chili-chips/openCologne-PCIE/issues/35)).

<div align="center">
  <img alt="Interop jig: ECP5 endpoint card, CM5 IO board as Gen1 Root Complex, M.2-to-slot adapter, Pico as JTAG" width="45%" src="../0.doc/1.pcb/test-results/Intergalaktik---2026-11-20/Intergalaktik-PCIE-TestJig.1.jpg">
  <img alt="Interop jig: CM5 IO board with the M.2-to-slot adapter, and the ULX4M-PCIe-IO card" width="45%" src="../0.doc/1.pcb/test-results/Intergalaktik---2026-11-20/Intergalaktik-PCIE-TestJig.2.jpg">
</div>
<div align="center">
  <img alt="The reference endpoint on the CM5: lspci lists it, its Gen1 link stable" width="30%" src="../0.doc/1.pcb/test-results/Intergalaktik---2026-11-20/Intergalaktik-PCIE-TestJig.3.jpg">
  <img alt="The whole lab setup, annotated: CM5 with display, endpoint cards, JTAG probes, HDMI grabber, stereo cameras" width="60%" src="../0.doc/1.pcb/test-results/Intergalaktik---2026-11-20/Intergalaktik-PCIE-TestJig.4.jpg">
</div>

The reference endpoint under load, 10 s (click to play): link status, error counters and throughput as the CM5 reads them, and a framebuffer sent over the link.

<div align="center">
  <a href="../0.doc/1.pcb/test-results/Intergalaktik---2026-11-20/ld_LDKS_s1_en_10s_flash.mp4">
    <img alt="Video: the ECP5 reference endpoint under load on the Raspberry Pi CM5 (click to play)" width="60%" src="../0.doc/1.pcb/test-results/Intergalaktik---2026-11-20/ld_LDKS_s1_en_10s_flash.jpg">
  </a>
</div>


---
### Form factors and hosts

The PCB part of the project shall deliver two cards: GateMate in **(i) PCIE "Slot"** and **(ii) M.2** form-factors
<div align="center">
  <img alt="PCIe slot connector" width="20%" src="../0.doc/1.pcb/PCIE-Slot-Connector.JPG">
  <img alt="NiteFury M.2 PCIe FPGA card" width="35%" src="../0.doc/1.pcb/NiteFury-PCIE-M2.JPG">
</div>

While the "Slot" variant is not critical, and could have been supplanted by one of the ready-made M.2-to-Slot adapters, 

<div align="center">
  <img alt="PCIe slot to M.2 adapter" width="40%" src="../0.doc/1.pcb/PCIE-Slot-to-M2-adapter.JPG">
</div>

it is more practical not to have an interposer. "Slot" is still the dominant PCIE form-factor for desktops and servers. The M.2 is typically found in the laptops. The first plan was the [CM4 ULX4M](https://github.com/intergalaktik/ULX4M) with off-the-shelf I/O boards:

<div align="center">
  <img alt="Raspberry Pi CM4 IO board with PCIe slot" width="40%" src="../0.doc/1.pcb/CM4-IO-with-PCIE-Slot.jpg">
  <img alt="Raspberry Pi CM4 IO board with PCIe M.2" width="40%" src="../0.doc/1.pcb/CM4-IO-with-PCIE-M2.jpg">
</div>

With the M.2 RevA card done, the dev platform is now the ULX5M-M2 on our openPCIE backplane, which features:
- Slots on one side
- M.2s on the other
- RootComplex also as a plug-in card (as opposed to the more typical soldered-down), for interoperability testing with [RaspberryPi](https://www.raspberrypi.com) and Xilinx Artix-7 .
- on-board (soldered-down) PCIE Switch for interoperability testing of the most typical EP deployment scenario, which is when RootPort is not directly connected to EndPoints, but goes through a Switch.

<div align="center">
  <img alt="PCIe interoperability with Raspberry Pi 5" width="40%" src="../0.doc/1.pcb/PCIE-interop-with-RPI5.png">
</div>

Its first use case: an FPGA Root Complex card wired straight to an FPGA endpoint card, x4.

<div align="center">
  <img alt="Backplane use case 1: an FPGA Root Complex card wired straight to an FPGA endpoint card, x4" width="60%" src="../0.doc/1.pcb/PCIE-Slot-to-M.2--DirectBackplane.png">
</div>

---
#### References:
- [Intergalaktik 2-chip SerDes test](https://github.com/chili-chips/openCologne-PCIE/tree/main/1.pcb#ver1)
- [GateMate Evaluation Board, DS1003](../0.doc/0.Cologne-Chip/ds1003-GateMate-EVB-datasheet.Jan2024.pdf) and its [schematics, rev 3v2](../0.doc/0.Cologne-Chip/ds1003-GateMate-EVB-3v2-schematics.Jan2024.pdf) by Cologne Chip, January 2024: the board of the SerDes PRBS test
- [GateMate Programmer, DS1002](../0.doc/0.Cologne-Chip/ds1002-GateMate-programmer.Aug2023.pdf) and its [schematics, rev 1v4](../0.doc/0.Cologne-Chip/ds1002-GateMate-programmer-1v4-schematics.Aug2023.pdf) by Cologne Chip, August 2023
- [GateMate Level Shifting, UG1003](../0.doc/0.Cologne-Chip/ug1003-GateMate-level-shifting.Aug2025.pdf) by Cologne Chip, August 2025
- [CC SerDes LB](https://github.com/pu-cc/gm_serdes_lb) -- Includes **serdestool.py** tool for register map helpers
- [Our 2.5Gbps SerDes PRBS test](https://github.com/chili-chips/openCologne-PCIE/blob/main/2.rtl/1.phy/1.serdes-test.STANDALONE/README.md#serdes-loopback-tests) 
- [openCologne ICLINK SerDes](https://github.com/chili-chips/openCologne/tree/main/7.SerDes)
- [GateMate A2 GPIO Bank Allocation, UG1004](../0.doc/0.Cologne-Chip/ug1004-GateMate-A2-GPIO-allocation.Jun2025.pdf) by Cologne Chip, June 2025
- [USB3 PHY for GateMate](https://nlnet.nl/project/GateMate-USB3-PHY)
- [KiCad and openEMS](https://www.youtube.com/watch?v=VcJqhsbzR3c)
- [Automated PCB trace selection for SI simulation](https://antmicro.com/blog/2024/07/automated-pcb-trace-selection-for-si-simulation)
- [ULX4M-PCIe-IO](https://github.com/intergalaktik/ULX4M-PCIe-IO)
- [openPCIE Backplane](https://github.com/chili-chips/openPCIE/tree/main/1.pcb)
- [NiteFury-and-LiteFury](https://github.com/RHSResearchLLC/NiteFury-and-LiteFury)
- [4-port M.2 PCIE Switch](https://github.com/will127534/CM4-Nvme-NAS)
- [AntMicro EMS Sim](https://antmicro.com/blog/2025/07/recent-improvements-to-antmicros-signal-integrity-simulation-flow)
- [openEMS](https://docs.openems.de)

--------------------
#### End of Document
