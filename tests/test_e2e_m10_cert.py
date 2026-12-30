#!/usr/bin/env python3
"""M10 Final Certification Suite for Regigigas 1.0.0:
  1. Dual-Arch (sysv_x64 + aapcs64) W^X ELF64 build, <8 MiB size gate, & bit-exact live QEMU cross-arch parity
  2. Cold-start latency (<5 ms) benchmark
  3. Token-reduction audit (>=3x reduction vs Blender Python `bpy`) + frozen cold MCP tools/list
  4. Adversarial MCP JSON-RPC stdio fuzzing (500 hostile frames + clean recovery)
"""
import json
import os
import platform
import re
import shlex
import shutil
import statistics
import subprocess
import time

HOST_IS_ARM64 = platform.machine() in ("aarch64", "arm64")
NATIVE_BIN = os.path.abspath("./regigigas")
SAPPHIRE = os.environ.get("SAPPHIRE", os.path.abspath("../sapphire/sapphire"))
SAPPHIRE_OPT = shlex.split(os.environ.get("SAPPHIRE_OPT", "--opt max"))
if HOST_IS_ARM64:
    REGI_A64 = NATIVE_BIN
    REGI_X64 = os.path.abspath("./tests/bin/regigigas_x64")
    CROSS_TARGET = "sysv_x64"
    CROSS_BIN = REGI_X64
    CMD_A64 = [REGI_A64]
    CMD_X64 = ["qemu-x86_64", REGI_X64]
else:
    REGI_X64 = NATIVE_BIN
    REGI_A64 = os.path.abspath("./tests/bin/regigigas_arm64")
    CROSS_TARGET = "aapcs64"
    CROSS_BIN = REGI_A64
    CMD_X64 = [REGI_X64]
    CMD_A64 = ["qemu-aarch64", REGI_A64]
WS_X64 = "/tmp/opencode/regi_m10_x64"
WS_A64 = "/tmp/opencode/regi_m10_a64"


def approx_tokens(text: str) -> int:
    # Conservative BPE-like token counter (words + punctuation + numbers)
    return len(re.findall(r"[A-Za-z_][A-Za-z0-9_]*|\d+(?:\.\d+)?|[^\sA-Za-z0-9_]", text))


def check_wx_elf(path: str) -> int:
    sz = os.path.getsize(path)
    assert sz < 8 * 1024 * 1024, f"{path} too large: {sz}"
    ph = subprocess.run(["readelf", "-lW", path], capture_output=True, text=True, check=True).stdout
    assert "GNU_STACK" in ph and "RW " in ph, ph
    assert "RWE" not in ph, f"W^X violated in {path}:\n{ph}"
    assert "INTERP" not in ph, f"Dynamic INTERP found in {path}:\n{ph}"
    return sz


def main() -> None:
    os.makedirs("tests/bin", exist_ok=True)
    shutil.rmtree(WS_X64, ignore_errors=True)
    shutil.rmtree(WS_A64, ignore_errors=True)
    os.makedirs(WS_X64, exist_ok=True)
    os.makedirs(WS_A64, exist_ok=True)

    # 1. Dual-Arch (x86_64 + aarch64) Build, W^X ELF64, < 8 MiB Gate & Bit-Exact Live QEMU Parity!
    subprocess.run(
        [SAPPHIRE, "build", "--target", CROSS_TARGET, "--prune", *SAPPHIRE_OPT, "src/main.asm", "-o", CROSS_BIN],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    os.chmod(CROSS_BIN, 0o755)
    sz_x64 = check_wx_elf(REGI_X64)
    sz_a64 = check_wx_elf(REGI_A64)

    v_x64 = subprocess.run([*CMD_X64, "--version"], capture_output=True, text=True, check=True).stdout
    v_a64 = subprocess.run([*CMD_A64, "--version"], capture_output=True, text=True, check=True).stdout
    assert "regigigas 1.0.0" in v_x64 and v_x64 == v_a64, (v_x64, v_a64)

    parity_script = (
        "units m; "
        "_hole = box(0.4m, 0.4m, 1.0m); "
        "Base = qef_box(2.0m, 2.0m, 0.35m) | mat(slate); "
        "Bracket = box(1.2m, 0.9m, 0.4m) | bevel(0.08m) | cut(_hole) | move((0m, 0m, 0.4m)) | mat(steel); "
        "Arm = cyl(r:0.18m, h:1.4m) | subsurf() | move((0.6m, 0m, 0.9m)) | bend_ik(1.1m, 0.2m, 1.4m) | mat(copper); "
        "Halo = stroke_loop(0.8m, 0.07m, 0.10m) | move((0m, 0m, 1.7m)) | mat(gold); "
        "?observe()"
    )
    out_x64 = subprocess.run([*CMD_X64, "eval", parity_script], cwd=WS_X64, capture_output=True, text=True, check=True).stdout
    out_a64 = subprocess.run(
        [*CMD_A64, "eval", parity_script], cwd=WS_A64, capture_output=True, text=True, check=True
    ).stdout
    assert out_x64.count("WT=ok NM=0 B=0") == 4, out_x64
    assert out_x64 == out_a64, f"Cross-arch mismatch!\nx64:\n{out_x64}\na64:\n{out_a64}"

    # 2. Cold-Start Latency Benchmark (< 5.0 ms median across 50 runs!)
    times_ms = []
    for _ in range(50):
        t0 = time.perf_counter()
        subprocess.run([NATIVE_BIN, "--version"], stdout=subprocess.DEVNULL, check=True)
        times_ms.append((time.perf_counter() - t0) * 1000.0)
    med_ms = statistics.median(times_ms)
    assert med_ms < 5.0, f"Cold start too slow: {med_ms:.2f} ms"

    # 3. Token-Reduction Audit vs Equivalent Blender Python (bpy) Scripts (>= 3.0x reduction!)
    pairs = [
        (
            "units mm; _h=box(14mm,14mm,30mm); Base=box(40mm,30mm,16mm)|bevel(3mm)|cut(_h)|mat(steel); Post=cyl(8mm,18mm)|on(Base)|mat(terracotta); ?observe()",
            """import bpy, bmesh
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.mesh.primitive_cube_add(size=1.0)
base = bpy.context.active_object
base.name = "Base"
base.scale = (0.04, 0.03, 0.016)
bpy.ops.object.transform_apply(scale=True)
bev = base.modifiers.new("Bevel", "BEVEL")
bev.width = 0.003
bev.segments = 2
bpy.ops.object.modifier_apply(modifier="Bevel")
bpy.ops.mesh.primitive_cube_add(size=1.0)
hole = bpy.context.active_object
hole.scale = (0.014, 0.014, 0.030)
bpy.ops.object.transform_apply(scale=True)
bool_mod = base.modifiers.new("Cut", "BOOLEAN")
bool_mod.operation = "DIFFERENCE"
bool_mod.object = hole
bpy.context.view_layer.objects.active = base
bpy.ops.object.modifier_apply(modifier="Cut")
bpy.data.objects.remove(hole, do_unlink=True)
mat_s = bpy.data.materials.new("Steel")
mat_s.use_nodes = True
mat_s.node_tree.nodes["Principled BSDF"].inputs["Metallic"].default_value = 0.9
base.data.materials.append(mat_s)
bpy.ops.mesh.primitive_cylinder_add(radius=0.008, depth=0.018, location=(0, 0, 0.017))
post = bpy.context.active_object
post.name = "Post"
mat_t = bpy.data.materials.new("Terracotta")
mat_t.use_nodes = True
mat_t.node_tree.nodes["Principled BSDF"].inputs["Base Color"].default_value = (0.76, 0.36, 0.24, 1.0)
post.data.materials.append(mat_t)
for obj in [base, post]:
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    print(obj.name, len(bm.verts), len(bm.faces), bm.calc_volume())
    bm.free()""",
        ),
        (
            "units m; Orb=sphere(r:0.8m)|remesh(0.2m)|sculpt(0.8m,0m,0m,0.6m,0.25m)|smooth(0m,0m,0m,1.5m,0.3m)|uv_unwrap()|mat(copper)",
            """import bpy
bpy.ops.mesh.primitive_uv_sphere_add(radius=0.8)
orb = bpy.context.active_object
orb.name = "Orb"
rm = orb.modifiers.new("Remesh", "REMESH")
rm.mode = "VOXEL"
rm.voxel_size = 0.2
bpy.ops.object.modifier_apply(modifier="Remesh")
bpy.ops.object.mode_set(mode="SCULPT")
bpy.context.scene.tool_settings.sculpt.brush = bpy.data.brushes["SculptDraw"]
bpy.ops.sculpt.brush_stroke(stroke=[{"name":"s","location":(0.8,0,0),"mouse":(100,100),"pressure":1.0,"size":60,"time":0.0,"is_start":True}])
bpy.ops.object.mode_set(mode="EDIT")
bpy.ops.mesh.select_all(action="SELECT")
bpy.ops.uv.smart_project(angle_limit=1.15, island_margin=0.02)
bpy.ops.object.mode_set(mode="OBJECT")
mat = bpy.data.materials.new("Copper")
mat.use_nodes = True
mat.node_tree.nodes["Principled BSDF"].inputs["Base Color"].default_value = (0.85, 0.45, 0.25, 1.0)
mat.node_tree.nodes["Principled BSDF"].inputs["Metallic"].default_value = 0.9
orb.data.materials.append(mat)""",
        ),
        (
            "units m; Arm=cyl(r:0.25m,h:2.4m)|subsurf()|move((0m,0m,1.2m))|bend_ik(1.1m,0.2m,1.9m)|mat(gold)",
            """import bpy
bpy.ops.mesh.primitive_cylinder_add(radius=0.25, depth=2.4, location=(0, 0, 1.2))
arm = bpy.context.active_object
sub = arm.modifiers.new("Subsurf", "SUBSURF")
sub.levels = 1
bpy.ops.object.modifier_apply(modifier="Subsurf")
bpy.ops.object.armature_add(location=(0, 0, 0))
rig = bpy.context.active_object
bpy.ops.object.mode_set(mode="EDIT")
b0 = rig.data.edit_bones[0]
b0.head = (0, 0, 0)
b0.tail = (0, 0, 1.2)
b1 = rig.data.edit_bones.new("Bone.001")
b1.parent = b0
b1.head = (0, 0, 1.2)
b1.tail = (0, 0, 2.4)
bpy.ops.object.mode_set(mode="OBJECT")
arm.select_set(True)
rig.select_set(True)
bpy.context.view_layer.objects.active = rig
bpy.ops.object.parent_set(type="ARMATURE_AUTO")
arm.modifiers["Armature"].use_deform_preserve_volume = True
bpy.ops.object.empty_add(location=(1.1, 0.2, 1.9))
tgt = bpy.context.active_object
bpy.context.view_layer.objects.active = rig
bpy.ops.object.mode_set(mode="POSE")
ik = rig.pose.bones["Bone.001"].constraints.new("IK")
ik.target = tgt
ik.chain_count = 2
bpy.ops.object.mode_set(mode="OBJECT")""",
        ),
    ]
    regi_tok = sum(approx_tokens(r) for r, _ in pairs)
    bpy_tok = sum(approx_tokens(b) for _, b in pairs)
    ratio = bpy_tok / regi_tok
    assert ratio >= 3.0, f"Token reduction below 3x: {ratio:.2f}x ({regi_tok} vs {bpy_tok})"

    # 4. Adversarial MCP JSON-RPC Stdio Fuzzing (500 hostile frames + healthy tools/list recovery!)
    hostile_lines = []
    for i in range(500):
        k = i % 10
        if k == 0:
            hostile_lines.append("")
        elif k == 1:
            hostile_lines.append("{" * (i % 64 + 1))
        elif k == 2:
            hostile_lines.append('{"jsonrpc":"2.0","id":' + str(i) + ',"method":"nonexistent/op"}')
        elif k == 3:
            hostile_lines.append('{"jsonrpc":"2.0","id":' + str(i) + ',"method":"tools/call","params":{"name":"eval","arguments":{"src":"???invalid!!!"}}}')
        elif k == 4:
            hostile_lines.append('{"jsonrpc":"2.0","id":' + str(i) + ',"method":"tools/call","params":{"name":"export","arguments":{"spec":"../../../etc/passwd"}}}')
        elif k == 5:
            hostile_lines.append('{"jsonrpc":"2.0","method":"notifications/bogus"}')
        elif k == 6:
            hostile_lines.append("not json at all " + ("x" * (i % 200)))
        elif k == 7:
            hostile_lines.append('{"jsonrpc":"2.0","id":"str_' + str(i) + '","method":"tools/call","params":{"name":"inspect","arguments":{"topic":"does_not_exist"}}}')
        elif k == 8:
            hostile_lines.append('{"jsonrpc":"2.0","id":' + str(i) + ',"method":"tools/call","params":{"name":"tx","arguments":{"action":"commit"}}}')
        else:
            hostile_lines.append('{"jsonrpc":"2.0","id":' + str(i) + ',"method":"tools/call","params":{}}')
    hostile_lines.append('{"jsonrpc":"2.0","id":"final_ok","method":"tools/list"}')

    proc = subprocess.run(
        [NATIVE_BIN, "mcp"],
        input="\n".join(hostile_lines) + "\n",
        cwd=WS_A64 if HOST_IS_ARM64 else WS_X64,
        capture_output=True,
        text=True,
        check=True,
    )
    resp_lines = [ln for ln in proc.stdout.splitlines() if ln.strip()]
    last = json.loads(resp_lines[-1])
    assert last["id"] == "final_ok", last
    tools = last["result"]["tools"]
    assert [t["name"] for t in tools] == ["eval", "inspect", "tx", "export"]
    cold_bytes = len(resp_lines[-1].encode("utf-8"))
    assert cold_bytes <= 2200, f"Cold tools/list grew: {cold_bytes} B"

    print(
        f"PASS: test_e2e_m10_cert (x64={sz_x64}B a64={sz_a64}B W^X <8MiB; bit-exact x64==a64 QEMU parity; "
        f"cold start={med_ms:.2f}ms <5ms; {ratio:.2f}x token reduction vs bpy; cold MCP={cold_bytes}B; 500 hostile MCP frames survived)"
    )


if __name__ == "__main__":
    main()
