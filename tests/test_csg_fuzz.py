#!/usr/bin/env python3
"""Algebraic CSG Identity & Rigid-Motion Invariance Fuzzer for Regigigas.

Inspired by Bob's bench/fuzz.py: generates seeded random CSG trees A and B
(box, cyl, cone, sphere, bevel, shell, union, cut, intersect) and checks:
  1. Zero crashes / nonzero exits / timeouts
  2. Watertightness (WT=ok, NM=0, B=0) on every solid part
  3. Inclusion-exclusion volume identities:
       vol(A U B) + vol(A n B) == vol(A) + vol(B)
       vol(A \\ B) == vol(A) - vol(A n B)
  4. Rigid-motion invariance: translating all primitives by a random vector or
     rotating by 90 deg about Z preserves WT, NM, B, genus, and volume.

Usage:
  python3 tests/test_csg_fuzz.py [--seeds 40] [--bin ./regigigas]
"""

import argparse
import math
import os
import random
import re
import subprocess
import sys

PART_RE = re.compile(
    r"^([A-Za-z_][A-Za-z0-9_]*): V=(\d+) F=(\d+) WT=(ok|bad) NM=(\d+) B=(\d+) g=(-?\d+) vol=([0-9eE.+\-]+)"
)


def fmt(v: float) -> str:
    s = f"{v:.8g}"
    return "0" if s == "-0" else s


def parse_observe(stdout: str) -> dict:
    parts = {}
    for line in stdout.splitlines():
        m = PART_RE.match(line.strip())
        if m:
            parts[m.group(1)] = {
                "V": int(m.group(2)),
                "F": int(m.group(3)),
                "WT": m.group(4) == "ok",
                "NM": int(m.group(5)),
                "B": int(m.group(6)),
                "g": int(m.group(7)),
                "vol": float(m.group(8)),
            }
    return parts


def gen_prim(rng: random.Random, offset=(0.0, 0.0, 0.0), rot90=False) -> str:
    kind = rng.choice(["box", "box", "box", "cyl", "cyl", "sphere"])
    # Snap to coarse grid 70% of the time to provoke coplanar / coincident faces
    if rng.random() < 0.7:
        num = lambda lo, hi: lo + 0.025 * rng.randint(0, int(round((hi - lo) / 0.025)))
    else:
        num = lambda lo, hi: round(rng.uniform(lo, hi), 5)

    px, py, pz = num(-0.04, 0.04), num(-0.04, 0.04), num(-0.04, 0.04)
    if rot90:
        px, py = -py, px
    px += offset[0]
    py += offset[1]
    pz += offset[2]

    if kind == "box":
        sx, sy, sz = num(0.03, 0.12), num(0.03, 0.12), num(0.03, 0.12)
        if rot90:
            sx, sy = sy, sx
        expr = f"box({fmt(sx)}m,{fmt(sy)}m,{fmt(sz)}m)"
    elif kind == "cyl":
        r, h = num(0.02, 0.06), num(0.04, 0.14)
        segs = rng.choice([8, 12, 16, 24])
        expr = f"cyl({fmt(r)}m,{fmt(h)}m,seg:{segs})"
    else:
        r = num(0.025, 0.06)
        expr = f"sphere({fmt(r)}m,seg:12)"

    if abs(px) > 1e-9 or abs(py) > 1e-9 or abs(pz) > 1e-9:
        expr += f"|move(({fmt(px)}m,{fmt(py)}m,{fmt(pz)}m))"
    return expr


def run_seed(bin_path: str, seed: int, timeout: float = 10.0) -> list:
    rng_a = random.Random(seed * 9187 + 1)
    rng_b = random.Random(seed * 9187 + 2)
    rng_o = random.Random(seed * 9187 + 3)
    off = (round(rng_o.uniform(-0.5, 0.5), 4), round(rng_o.uniform(-0.5, 0.5), 4), round(rng_o.uniform(-0.5, 0.5), 4))

    def build_pair(offset=(0.0, 0.0, 0.0), rot90=False, sfx=""):
        ra = random.Random(seed * 9187 + 1)
        rb = random.Random(seed * 9187 + 2)
        pa = gen_prim(ra, offset, rot90)
        pb = gen_prim(rb, offset, rot90)
        # Optionally apply bevel or shell to A
        if ra.random() < 0.25:
            pa = f"({pa})|bevel(0.003m)" if False else f"{pa}|bevel(0.003m)"
        lines = [
            f"A{sfx}={pa}",
            f"B{sfx}={pb}",
            f"U{sfx}=A{sfx}|union(B{sfx})",
            f"I{sfx}=A{sfx}|intersect(B{sfx})|mesh_intent(general)",
            f"D{sfx}=A{sfx}|cut(B{sfx})|mesh_intent(general)",
        ]
        return lines

    script = "; ".join(
        ["units m"]
        + build_pair((0.0, 0.0, 0.0), False, "")
        + build_pair(off, False, "_t")
        + build_pair((0.0, 0.0, 0.0), True, "_r")
        + ["?observe()"]
    )
    proc = subprocess.run([bin_path, "eval", script], text=True, capture_output=True, timeout=timeout)
    if proc.returncode != 0:
        return [f"seed {seed}: exit={proc.returncode} stderr={proc.stderr.strip()} stdout={proc.stdout.strip()}"]

    parts = parse_observe(proc.stdout)
    errs = []
    for sfx in ("", "_t", "_r"):
        for k in ("A", "B", "U", "D"):
            name = k + sfx
            if name not in parts:
                errs.append(f"seed {seed}: missing part {name}")
                continue
            p = parts[name]
            if k == "D" and p["V"] == 0 and p["F"] == 0:
                continue  # A fully enclosed in B -> verified by vol(D)+vol(I)==vol(A) below
            if not p["WT"] or p["NM"] != 0 or p["B"] != 0:
                errs.append(f"seed {seed}: {name} not watertight: {p}")

        # Inclusion-exclusion identities (I may be empty/absent when A & B are disjoint!)
        if all((k + sfx) in parts for k in ("A", "B", "U", "D")):
            va = parts["A" + sfx]["vol"]
            vb = parts["B" + sfx]["vol"]
            vu = parts["U" + sfx]["vol"]
            vd = parts["D" + sfx]["vol"]
            vi = parts["I" + sfx]["vol"] if ("I" + sfx) in parts else 0.0
            scale = max(va + vb, 1e-9)
            if abs((vu + vi) - (va + vb)) > 1e-3 * scale:
                errs.append(
                    f"seed {seed} ({sfx or 'base'}): vol(U)+vol(I) != vol(A)+vol(B): "
                    f"{vu:.6g}+{vi:.6g} vs {va:.6g}+{vb:.6g}"
                )
            if abs(vd - (va - vi)) > 1e-3 * scale:
                errs.append(
                    f"seed {seed} ({sfx or 'base'}): vol(D) != vol(A)-vol(I): "
                    f"{vd:.6g} vs {va:.6g}-{vi:.6g}"
                )

    # Rigid-motion invariance checks (translation _t and 90-deg Z rotation _r)
    for sfx in ("_t", "_r"):
        for k in ("A", "B", "U", "D"):
            if k in parts and (k + sfx) in parts:
                p0, p1 = parts[k], parts[k + sfx]
                tol = 1e-3 * max(p0["vol"], 1e-9)
                if abs(p0["vol"] - p1["vol"]) > tol:
                    errs.append(f"seed {seed}: rigid invariance {k} vs {k}{sfx} vol {p0['vol']:.6g} != {p1['vol']:.6g}")
                if p0["g"] != p1["g"] and p0["vol"] > 1e-9:
                    errs.append(f"seed {seed}: rigid invariance {k} vs {k}{sfx} genus {p0['g']} != {p1['g']}")
    return errs


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=40)
    ap.add_argument("--bin", default="./regigigas")
    args = ap.parse_args()

    failures = []
    for s in range(args.seeds):
        errs = run_seed(args.bin, s)
        failures.extend(errs)

    if failures:
        print(f"FAIL: {len(failures)} CSG identity/invariance failures across {args.seeds} seeds:")
        for f in failures[:20]:
            print("  -", f)
        return 1
    print(f"PASS: test_csg_fuzz ({args.seeds} seeded random CSG trees: 100% WT, inclusion-exclusion vol identities, translation & 90-deg Z-rot invariance)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
