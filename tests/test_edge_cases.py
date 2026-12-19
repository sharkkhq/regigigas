#!/usr/bin/env python3
"""Adversarial CAD & Geometry Edge-Case Regression Suite for Regigigas.

Inspired by Bob's bench/cases/ corpus: verifies classic CAD/CSG/bevel/shell/
scale/near-miss/rigid-invariance edge cases end-to-end through `./regigigas eval`.
"""

import argparse
import re
import subprocess
import sys

PART_RE = re.compile(
    r"^([A-Za-z_][A-Za-z0-9_]*): V=(\d+) F=(\d+) WT=(ok|bad) NM=(\d+) B=(\d+) g=(-?\d+) vol=([0-9eE.+\-]+)"
)


def run_eval(bin_path: str, script: str):
    p = subprocess.run([bin_path, "eval", script], text=True, capture_output=True, timeout=15)
    parts = {}
    for line in p.stdout.splitlines():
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
    return p.returncode, p.stdout, p.stderr, parts


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="./regigigas")
    args = ap.parse_args()

    cases = [
        ("00_identical_boxes_union", "units m; A=box(1m,1m,1m); B=box(1m,1m,1m); R=A|union(B); ?observe()", 1.0),
        ("01_coplanar_tops_cut", "units m; A=box(1m,1m,1m); B=box(0.5m,0.5m,1m); R=A|cut(B); ?observe()", 0.75),
        ("02_box_inside_box_cut", "units m; A=box(1m,1m,1m); B=box(0.5m,0.5m,0.5m); R=A|cut(B); ?observe()", 0.875),
        ("03_tiny_mm_scale", "units mm; A=box(2mm,2mm,2mm); B=cyl(0.5mm,4mm,seg:16); R=A|cut(B); ?observe()", None),
        ("04_large_km_scale", "units m; A=box(1000m,1000m,1000m); B=box(500m,500m,1200m); R=A|cut(B); ?observe()", 7.5e8),
        ("05_far_from_origin", "units m; A=box(1m,1m,1m)|move((500m,500m,500m)); B=box(0.5m,0.5m,2m)|move((500m,500m,500m)); R=A|cut(B); ?observe()", 0.75),
        ("06_bevel_box", "units mm; R=box(40mm,30mm,20mm)|bevel(3mm); ?observe()", None),
        ("07_bevel_cyl12_rot", "units mm; R=cyl(20mm,30mm,seg:12)|rot((0deg,0deg,15deg))|bevel(2mm); ?observe()", None),
        ("08_shell_then_cut", "units mm; _c=cyl(6mm,60mm,seg:16); R=box(40mm,40mm,40mm)|shell(4mm)|cut(_c); ?observe()", None),
        ("09_coaxial_cyl_segs", "units mm; A=cyl(20mm,40mm,seg:24); B=cyl(10mm,50mm,seg:16); R=A|cut(B); ?observe()", None),
        ("10_multi_hole_plate", "units mm; _h=cyl(3mm,20mm,seg:16); R=box(60mm,40mm,6mm)|cut(_h,at:[(-20mm,-10mm,0mm),(20mm,-10mm,0mm),(-20mm,10mm,0mm),(20mm,10mm,0mm)]); ?observe()", None),
        ("11_cone_cut_box", "units m; A=box(1m,1m,1m); B=cone(0.35m,0.1m,1.4m,seg:16); R=A|cut(B); ?observe()", None),
        ("12_sphere_union_box", "units m; A=box(0.8m,0.8m,0.8m); B=sphere(0.5m,seg:16); R=A|union(B); ?observe()", None),
        ("13_intersect_rot45", "units m; A=box(1m,1m,1m); B=box(1m,1m,1m)|rot((0deg,0deg,45deg)); R=A|intersect(B); ?observe()", None),
        ("14_seed5_box_union_cyl24", "units m; A=box(0.055m,0.055m,0.08m)|move((0.035m,-0.04m,0.035m)); B=cyl(0.07m,0.14m,seg:24)|move((0.035m,-0.015m,-0.015m)); R=A|union(B); ?observe()", None),
        ("15_sliver_overlap_1e-4", "units m; A=box(1m,1m,1m); B=box(1m,1m,1m)|move((0.9999m,0m,0m)); R=A|union(B); ?observe()", 1.9999),
        ("16_pipe_primitive", "units mm; R=pipe(20mm,14mm,50mm,seg:32); ?observe()", None),
        ("17_gear_primitive", "units mm; R=gear(teeth:16,module:2mm,height:10mm,bore:6mm); ?observe()", None),
        ("18_sdf_blend_to_mesh", "units m; R=sdf_blend(0.5m,0.2m,0.15m); ?observe()", None),
    ]

    failures = []
    for name, script, exp_vol in cases:
        rc, out, err, parts = run_eval(args.bin, script)
        if rc != 0 or "R" not in parts:
            failures.append(f"{name}: rc={rc} err={err.strip()}")
            continue
        p = parts["R"]
        if not p["WT"] or p["NM"] != 0 or p["B"] != 0:
            failures.append(f"{name}: not watertight: {p}")
        if exp_vol is not None and abs(p["vol"] - exp_vol) > 2e-3 * exp_vol:
            failures.append(f"{name}: vol={p['vol']} expected={exp_vol}")

    # Near-miss warning tests (warns when gap < 2% of min diag, quiet when far)
    rc1, out1, _, _ = run_eval(args.bin, "units mm; Mug=box(80mm,80mm,100mm); Handle=box(20mm,10mm,60mm)|move((50.5mm,0mm,0mm)); ?observe()")
    if rc1 != 0 or "warning: near-miss" not in out1:
        failures.append(f"near_miss_warns: expected warning, got rc={rc1} out={out1}")
    rc2, out2, _, _ = run_eval(args.bin, "units mm; Mug=box(80mm,80mm,100mm); Handle=box(20mm,10mm,60mm)|move((150mm,0mm,0mm)); ?observe()")
    if rc2 != 0 or "warning: near-miss" in out2:
        failures.append(f"near_miss_quiet: unexpected warning, got rc={rc2} out={out2}")

    # Quarter-turn 90-deg Z invariance check
    rc3, _, err3, p3 = run_eval(
        args.bin,
        "units m; A=box(0.8m,0.4m,0.6m)|bevel(0.05m); B=cyl(0.15m,1.0m,seg:16)|move((0.15m,0.05m,0m)); R0=A|cut(B); "
        "A1=box(0.4m,0.8m,0.6m)|bevel(0.05m); B1=cyl(0.15m,1.0m,seg:16)|move((-0.05m,0.15m,0m)); R1=A1|cut(B1); ?observe()",
    )
    if rc3 != 0 or "R0" not in p3 or "R1" not in p3:
        failures.append(f"quarter_turn_invariance: rc={rc3} err={err3}")
    elif abs(p3["R0"]["vol"] - p3["R1"]["vol"]) > 1e-4 * p3["R0"]["vol"] or p3["R0"]["g"] != p3["R1"]["g"]:
        failures.append(f"quarter_turn_invariance: mismatch R0={p3['R0']} R1={p3['R1']}")

    if failures:
        print(f"FAIL: {len(failures)} edge-case failures:")
        for f in failures:
            print("  -", f)
        return 1
    print(f"PASS: test_edge_cases ({len(cases) + 3} adversarial CAD/CSG/bevel/shell/scale/near-miss/invariance cases 100% WT=ok)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
