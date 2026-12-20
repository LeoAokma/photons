"""Estimate guide windows from the pre-scan HD tables used to bake the stocks.

Pass one or more folders containing <stock>/hd.csv. Only the guide limits
go into the app. No scan tone curve, HDR extension or sRGB transform here.
"""

import argparse
from pathlib import Path

import numpy as np


def load(path):
    table = np.loadtxt(path, delimiter=",", skiprows=1)
    if (table.shape[1] != 4 or not np.isfinite(table).all()
            or not np.all(np.diff(table[:, 0]) > 0)):
        raise ValueError(f"Invalid EV, R, G, B table: {path}")
    density = table[:, 1:]
    return table[:, 0], density - density.min(axis=0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folders", nargs="+", type=Path)
    args = parser.parse_args()
    tables = {p.parent.name: load(p) for folder in args.folders for p in folder.glob("*/hd.csv")}
    ev, net = tables["RDPIII"]
    # Field reference from the Provia test. Match *net* density on other slides.
    edges = np.interp([-3, 2.5], ev, net.mean(axis=1))
    for stock, (ev, net) in sorted(tables.items()):
        if stock in ("RDPIII", "E100", "RVP50"):
            lo, hi = np.interp(edges, net.mean(axis=1)[::-1], ev[::-1])
            source = "field" if stock == "RDPIII" else "slide estimate"
        else:
            # Require all three records to clear the toe. The last active
            # sample is a data limit, never evidence of a clipping point.
            lo = max(np.interp(0.1, np.maximum.accumulate(d), ev) for d in net.T)
            hi = min(ev[1:][np.diff(d) > 1e-5][-1] for d in net.T)
            source = "negative estimate, open upper end"
        print(f"{stock:14} {lo:+.1f} {hi:+.1f}  {source}")


if __name__ == "__main__":
    main()
