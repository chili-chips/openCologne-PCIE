# LiteX Integration

The plan: our core as a LitePCIe PHY, so LiteX gets PCIE on GateMate ([#39](https://github.com/chili-chips/openCologne-PCIE/issues/39)).

- **Done:** LitePCIe's DMA lives in the core (`PLUS_DMA`, [8.dma](../2.rtl/8.dma/README.md)), with its register map. Its Linux driver and tools work unchanged. It has run on a Raspberry Pi CM5 ([#58](https://github.com/chili-chips/openCologne-PCIE/issues/58)).
- **Next:** the LiteX integration. Part 1, our core with a thin gasket, is in review ([PR #73](https://github.com/chili-chips/openCologne-PCIE/pull/73)), and we offered it upstream ([litepcie#271](https://github.com/enjoy-digital/litepcie/issues/271)).

#### References:
- [Gowin AroraV integration (tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/gw5apciephy.py)
- [Lattice CertusNX-Pro integration (NOT tested)](https://github.com/enjoy-digital/litepcie/blob/master/litepcie/phy/lfcpnxpciephy.py)

--------------------
#### End of Document
