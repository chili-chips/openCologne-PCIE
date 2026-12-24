#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

#==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
#--------------------------------------------------------------------------
# Description:
#   top_pkg's settings as LiteX options. Each localparam of 2.rtl/top_pkg.sv
#   whose value is a literal becomes a --pcie-<name> option; the derived ones
#   (PLUS_BAR0_PIO, BAR2_PF, DMA_ADDR_W) follow from those, as in the RTL.
#==========================================================================

import argparse
import os
import re

_LP = re.compile(
    r"^(?P<head>\s*localparam\s+(?P<type>bit|int|logic\s*\[\s*(?P<msb>\d+)\s*:\s*0\s*\])\s+"
    r"(?P<name>[A-Z][A-Z0-9_]*)\s*=\s*)(?P<value>[^;]+?)(?P<tail>\s*;.*)$")
    # head: "localparam type [msb:0] name = "
    # value: "literal" or "expression"
    # tail: "; comment"
_INT  = re.compile(r"^\d+$") # decimal integer
_SIZED = re.compile(r"^(?P<w>\d+)'(?P<b>[bdh])(?P<v>[0-9a-fA-F_]+)$") # sized literal


class Setting:
    def __init__(self, name, sv_type, width, value, line):
        self.name    = name
        self.sv_type = sv_type  # "bit", "int" or "logic"
        self.width   = width    # bits; None for int
        self.default = value    # int
        self.line    = line     # index in the file

    @property
    def option(self): # add --pcie- and replace _ with -
        return "--pcie-" + self.key.replace("_", "-")

    @property
    def key(self): # remove pcie_ prefix and change to lower case
        n = self.name.lower()
        return n[len("pcie_"):] if n.startswith("pcie_") else n

    @property
    def dest(self): # add pcie_ prefix
        return "pcie_" + self.key

    def literal(self, value):
        if self.sv_type == "int":
            return str(value)
        if value < 0 or value >= (1 << self.width):
            raise ValueError(f"{self.name}: {value} does not fit {self.width} bits")
        if self.width == 1:
            return f"1'b{value}"
        if self.width % 4:
            return f"{self.width}'h{value:X}"
        return f"{self.width}'h{value:0{self.width // 4}X}"


def _parse_value(text):
    text = text.strip()
    if _INT.match(text):
        return int(text)
    m = _SIZED.match(text)
    if m:
        base = {"b": 2, "d": 10, "h": 16}[m["b"]]
        return int(m["v"].replace("_", ""), base)
    return None  # an expression: a derived setting


def read_settings(path):
    """The settable localparams of top_pkg.sv, in file order."""
    lines = open(path).read().split("\n")
    settings = []
    for i, line in enumerate(lines):
        m = _LP.match(line)
        if not m:
            continue
        value = _parse_value(m["value"])
        if value is None:
            continue
        t = m["type"].split()[0].split("[")[0]
        width = 1 if t == "bit" else (int(m["msb"]) + 1 if t == "logic" else None)
        settings.append(Setting(m["name"], t, width, value, i))
    names = [s.name for s in settings]
    dup = {n for n in names if names.count(n) > 1}
    if dup:
        raise ValueError(f"{path}: set more than once: {', '.join(sorted(dup))}")
    return settings


def add_arguments(parser, path):
    """One option per setting, default from top_pkg.sv."""
    group = parser.add_argument_group("openCologne-PCIE core (2.rtl/top_pkg.sv)")
    for s in read_settings(path):
        if s.sv_type == "bit":
            kind, show = (lambda x: int(x, 0)), str(s.default)
        elif s.sv_type == "int":
            kind, show = int, str(s.default)
        else:
            kind, show = (lambda x: int(x, 0)), hex(s.default)
        group.add_argument(s.option, dest=s.dest, type=kind, default=s.default,
                           help=f"top_pkg {s.name} (default {show}).")


def values(args, path):
    """{NAME: value} from the parsed options."""
    return {s.name: getattr(args, s.dest) for s in read_settings(path)}


def write(path, out_dir, overrides):
    """top_pkg.sv into out_dir with overrides ({NAME: int}); returns its path."""
    settings = {s.name: s for s in read_settings(path)}
    unknown = set(overrides) - set(settings)
    if unknown:
        raise KeyError(f"not in {path}: {', '.join(sorted(unknown))}")
    lines = open(path).read().split("\n")
    for name, value in overrides.items():
        s = settings[name]
        if value == s.default:
            continue
        m = _LP.match(lines[s.line])
        lines[s.line] = (m["head"] + s.literal(value) + ";  // set by LiteX, "
                         + f"top_pkg.sv: {m['value'].strip()}")
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, "top_pkg.sv")
    with open(out, "w") as f:
        f.write("\n".join(lines))
    return out


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    pkg  = os.path.join(here, "..", "2.rtl", "top_pkg.sv")
    parser = argparse.ArgumentParser(description="top_pkg.sv with the settings given.")
    parser.add_argument("--out-dir", default="build/top_pkg")
    parser.add_argument("--list", action="store_true", help="List the settings and exit.")
    add_arguments(parser, pkg)
    args = parser.parse_args()
    if args.list:
        for s in read_settings(pkg):
            print(f"{s.option:36} {s.sv_type:5} {s.default}")
        return
    print(write(pkg, args.out_dir, values(args, pkg)))


if __name__ == "__main__":
    main()

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# -----------------------------------------------------------------------------