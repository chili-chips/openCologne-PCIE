# LiteX Integration

Plan: our core as a LitePCIe PHY, so LiteX gets PCIE on GateMate ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)). First we port LitePCIe's DMA into the core (`PLUS_DMA`), keeping its register map, so its Linux driver and tools work unchanged. The LiteX integration follows. Not started.

#### References:
- [Gowin AroraV integration (tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/gw5apciephy.py)
- [Lattice CertusNX-Pro integration (NOT tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/lfcpnxpciephy.py)

--------------------
#### End of Document
