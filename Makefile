KYOGRE ?= /home/sky/Projects/kyogre/kyogre
HOST_ARCH := $(shell uname -m)
ifeq ($(HOST_ARCH),aarch64)
TARGET ?= aapcs64
else
TARGET ?= sysv_x64
endif

CHECK_TARGETS ?= sysv_x64,aapcs64
# Temporary hides for upstream sharkkhq/kyogre#60 (std/json.asm), #61 (portable ret0<->arg0), #62 (linux_fs.asm)
PORTABLE_HIDE ?= -H redundant-move
STD_CHECK_HIDE ?= -H alias-clobber -H redundant-move -H pin-clobber

SRC_ALL := src/main.asm src/l0_abi/core.asm src/l2_core/f64_ops.asm src/l2_core/store.asm \
           src/l2_core/eval_graph.asm src/l2_core/edit_mesh.asm src/l2_core/csg.asm src/l2_core/brick_tree.asm \
           src/l3_domain/tape_verify.asm src/l3_domain/sdf/field.asm src/l3_domain/sdf/mesh_sdf.asm src/l3_domain/sdf/grid_sdf.asm \
           src/l3_domain/sdf/to_mesh.asm src/l3_domain/remesh.asm src/l3_domain/sculpt/sculpt.asm \
           src/l3_domain/uv/uv.asm src/l3_domain/rig/armature.asm src/l3_domain/rig/constraints.asm \
           src/l3_domain/anim/animation.asm src/l3_domain/sdf/warp_cage.asm \
           src/l3_domain/physics/rigid_sdf.asm src/l3_domain/physics/soft_cloth.asm \
           src/l3_domain/physics/fluid_vol.asm src/l3_domain/drawing/drawing.asm \
           src/l3_domain/sequencer/sequencer.asm src/l3_domain/tracking/tracking.asm \
           src/l4_render/compositor/compositor.asm \
           src/l3_domain/graph.asm src/l3_domain/modifiers.asm \
           src/l4_render/studio.asm src/l4_render/core/render_core.asm \
           src/l4_render/path_trace/scene_bvh.asm src/l4_render/path_trace/integrator.asm \
           src/l4_render/path_trace/gpu_kernel.asm src/l5_lang/eval.asm src/l5_lang/topics_data.asm \
           src/l5_lang/topics.asm src/l6_io/export.asm \
           src/l6_io/codec_vox.asm src/l6_io/codec_extra.asm \
           src/l6_io/codec/blend.asm src/l6_io/codec/usd_scene.asm src/l6_io/codec/image_io.asm \
           src/l6_io/import_glb.asm src/l6_io/anim_glb.asm \
           src/l7_runtime/wal_intent.asm src/l7_runtime/preview/events.asm \
           src/l7_runtime/preview/browser.asm src/l7_runtime/preview/window.asm src/l7_runtime/mcp.asm

.PHONY: all check test test-foundation test-f64 test-store test-mesh test-csg test-brick test-studio test-export test-eval test-topics test-eval-tape test-sdf test-graph-mods test-render-core test-scene-bvh test-path-trace test-gpu-shader test-mesh-sdf test-qef-remesh test-sculpt test-uv-mikk test-armature test-constraints test-animation test-warp-cage test-rigid-sdf test-soft-cloth test-fluid-vol test-drawing test-compositor test-sequencer test-tracking test-blend-sdna test-usd-scene test-image-io test-fuzz-cert test-wal test-preview-events test-preview-http test-preview-window test-m3 test-m10 test-mcp clean

all: regigigas

# Note: omit --prune until upstream sharkkhq/kyogre#63 (std/enc/codec.asm:102 assert on pruned table) is fixed
regigigas: $(SRC_ALL)
	$(KYOGRE) build --target $(TARGET) -I . src/main.asm -o $@
	chmod +x $@
	readelf -lW $@ | grep -q 'GNU_STACK.*RW '
	! readelf -lW $@ | grep -q 'RWE'
	! readelf -lW $@ | grep -q 'INTERP'

check:
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . src/main.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_foundation.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_f64_ops.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_store.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_edit_mesh.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_csg.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_brick_vox.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_studio.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_export.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_eval.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_topics.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_eval_tape.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_sdf_field.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_graph_mods.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_render_core.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_scene_bvh.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_path_trace.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_gpu_shader.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_mesh_sdf.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_qef_remesh.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_sculpt.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_uv_mikk.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_armature.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_constraints.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_animation.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_warp_cage.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_rigid_sdf.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_soft_cloth.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_fluid_vol.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_drawing.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_compositor.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_sequencer.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_tracking.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_blend_sdna.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_usd_scene.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_image_io.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_fuzz_cert.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_wal_hardening.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_preview_events.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/bench_tri_to_sdf.asm

tests/bin:
	mkdir -p tests/bin

test-foundation: tests/test_foundation.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_foundation.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_foundation.asm -o tests/bin/test_foundation
	chmod +x tests/bin/test_foundation
	readelf -lW tests/bin/test_foundation | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_foundation | grep -q 'RWE'
	! readelf -lW tests/bin/test_foundation | grep -q 'INTERP'
	./tests/bin/test_foundation

test-f64: tests/test_f64_ops.asm src/l2_core/f64_ops.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_f64_ops.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_f64_ops.asm -o tests/bin/test_f64_ops
	chmod +x tests/bin/test_f64_ops
	readelf -lW tests/bin/test_f64_ops | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_f64_ops | grep -q 'RWE'
	! readelf -lW tests/bin/test_f64_ops | grep -q 'INTERP'
	./tests/bin/test_f64_ops

test-store: tests/test_store.asm src/l2_core/store.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_store.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_store.asm -o tests/bin/test_store
	chmod +x tests/bin/test_store
	readelf -lW tests/bin/test_store | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_store | grep -q 'RWE'
	! readelf -lW tests/bin/test_store | grep -q 'INTERP'
	./tests/bin/test_store

test-mesh: tests/test_edit_mesh.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_edit_mesh.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_edit_mesh.asm -o tests/bin/test_edit_mesh
	chmod +x tests/bin/test_edit_mesh
	readelf -lW tests/bin/test_edit_mesh | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_edit_mesh | grep -q 'RWE'
	! readelf -lW tests/bin/test_edit_mesh | grep -q 'INTERP'
	./tests/bin/test_edit_mesh

test-csg: tests/test_csg.asm src/l2_core/csg.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_csg.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_csg.asm -o tests/bin/test_csg
	chmod +x tests/bin/test_csg
	readelf -lW tests/bin/test_csg | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_csg | grep -q 'RWE'
	! readelf -lW tests/bin/test_csg | grep -q 'INTERP'
	./tests/bin/test_csg

test-brick: tests/test_brick_vox.asm src/l2_core/brick_tree.asm src/l6_io/codec_vox.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_brick_vox.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_brick_vox.asm -o tests/bin/test_brick_vox
	chmod +x tests/bin/test_brick_vox
	readelf -lW tests/bin/test_brick_vox | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_brick_vox | grep -q 'RWE'
	! readelf -lW tests/bin/test_brick_vox | grep -q 'INTERP'
	./tests/bin/test_brick_vox

test-studio: tests/test_studio.asm src/l4_render/studio.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_studio.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_studio.asm -o tests/bin/test_studio
	chmod +x tests/bin/test_studio
	readelf -lW tests/bin/test_studio | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_studio | grep -q 'RWE'
	! readelf -lW tests/bin/test_studio | grep -q 'INTERP'
	./tests/bin/test_studio

test-export: tests/test_export.asm src/l6_io/export.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_export.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_export.asm -o tests/bin/test_export
	chmod +x tests/bin/test_export
	readelf -lW tests/bin/test_export | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_export | grep -q 'RWE'
	! readelf -lW tests/bin/test_export | grep -q 'INTERP'
	./tests/bin/test_export

test-eval: tests/test_eval.asm src/l5_lang/eval.asm src/l2_core/store.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_eval.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_eval.asm -o tests/bin/test_eval
	chmod +x tests/bin/test_eval
	readelf -lW tests/bin/test_eval | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_eval | grep -q 'RWE'
	! readelf -lW tests/bin/test_eval | grep -q 'INTERP'
	./tests/bin/test_eval

test-topics: tests/test_topics.asm src/l5_lang/topics.asm src/l5_lang/topics_data.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_topics.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_topics.asm -o tests/bin/test_topics
	chmod +x tests/bin/test_topics
	readelf -lW tests/bin/test_topics | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_topics | grep -q 'RWE'
	! readelf -lW tests/bin/test_topics | grep -q 'INTERP'
	./tests/bin/test_topics

test-eval-tape: tests/test_eval_tape.asm src/l2_core/eval_graph.asm src/l3_domain/tape_verify.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_eval_tape.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_eval_tape.asm -o tests/bin/test_eval_tape
	chmod +x tests/bin/test_eval_tape
	readelf -lW tests/bin/test_eval_tape | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_eval_tape | grep -q 'RWE'
	! readelf -lW tests/bin/test_eval_tape | grep -q 'INTERP'
	./tests/bin/test_eval_tape

test-sdf: tests/test_sdf_field.asm src/l3_domain/sdf/field.asm src/l3_domain/tape_verify.asm src/l2_core/f64_ops.asm src/l2_core/edit_mesh.asm src/l2_core/brick_tree.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_sdf_field.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_sdf_field.asm -o tests/bin/test_sdf_field
	chmod +x tests/bin/test_sdf_field
	readelf -lW tests/bin/test_sdf_field | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_sdf_field | grep -q 'RWE'
	! readelf -lW tests/bin/test_sdf_field | grep -q 'INTERP'
	./tests/bin/test_sdf_field

test-graph-mods: tests/test_graph_mods.asm src/l3_domain/graph.asm src/l3_domain/modifiers.asm src/l2_core/eval_graph.asm src/l3_domain/sdf/field.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_graph_mods.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_graph_mods.asm -o tests/bin/test_graph_mods
	chmod +x tests/bin/test_graph_mods
	readelf -lW tests/bin/test_graph_mods | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_graph_mods | grep -q 'RWE'
	! readelf -lW tests/bin/test_graph_mods | grep -q 'INTERP'
	./tests/bin/test_graph_mods

test-render-core: tests/test_render_core.asm src/l4_render/core/render_core.asm src/l2_core/f64_ops.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_render_core.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_render_core.asm -o tests/bin/test_render_core
	chmod +x tests/bin/test_render_core
	readelf -lW tests/bin/test_render_core | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_render_core | grep -q 'RWE'
	! readelf -lW tests/bin/test_render_core | grep -q 'INTERP'
	./tests/bin/test_render_core

test-scene-bvh: tests/test_scene_bvh.asm src/l4_render/path_trace/scene_bvh.asm src/l3_domain/sdf/field.asm src/l2_core/edit_mesh.asm src/l2_core/brick_tree.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_scene_bvh.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_scene_bvh.asm -o tests/bin/test_scene_bvh
	chmod +x tests/bin/test_scene_bvh
	readelf -lW tests/bin/test_scene_bvh | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_scene_bvh | grep -q 'RWE'
	! readelf -lW tests/bin/test_scene_bvh | grep -q 'INTERP'
	./tests/bin/test_scene_bvh

test-path-trace: tests/test_path_trace.asm src/l4_render/path_trace/integrator.asm src/l4_render/path_trace/scene_bvh.asm src/l4_render/core/render_core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_path_trace.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_path_trace.asm -o tests/bin/test_path_trace
	chmod +x tests/bin/test_path_trace
	readelf -lW tests/bin/test_path_trace | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_path_trace | grep -q 'RWE'
	! readelf -lW tests/bin/test_path_trace | grep -q 'INTERP'
	./tests/bin/test_path_trace

test-gpu-shader: tests/test_gpu_shader.asm src/l4_render/path_trace/gpu_kernel.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_gpu_shader.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_gpu_shader.asm -o tests/bin/test_gpu_shader
	chmod +x tests/bin/test_gpu_shader
	readelf -lW tests/bin/test_gpu_shader | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_gpu_shader | grep -q 'RWE'
	! readelf -lW tests/bin/test_gpu_shader | grep -q 'INTERP'
	./tests/bin/test_gpu_shader

test-mesh-sdf: tests/test_mesh_sdf.asm src/l3_domain/sdf/mesh_sdf.asm src/l2_core/edit_mesh.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_mesh_sdf.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_mesh_sdf.asm -o tests/bin/test_mesh_sdf
	chmod +x tests/bin/test_mesh_sdf
	readelf -lW tests/bin/test_mesh_sdf | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_mesh_sdf | grep -q 'RWE'
	! readelf -lW tests/bin/test_mesh_sdf | grep -q 'INTERP'
	./tests/bin/test_mesh_sdf

test-qef-remesh: tests/test_qef_remesh.asm src/l3_domain/sdf/to_mesh.asm src/l3_domain/sdf/mesh_sdf.asm src/l3_domain/sdf/field.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_qef_remesh.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_qef_remesh.asm -o tests/bin/test_qef_remesh
	chmod +x tests/bin/test_qef_remesh
	readelf -lW tests/bin/test_qef_remesh | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_qef_remesh | grep -q 'RWE'
	! readelf -lW tests/bin/test_qef_remesh | grep -q 'INTERP'
	./tests/bin/test_qef_remesh

test-sculpt: tests/test_sculpt.asm src/l3_domain/sculpt/sculpt.asm src/l2_core/edit_mesh.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_sculpt.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_sculpt.asm -o tests/bin/test_sculpt
	chmod +x tests/bin/test_sculpt
	readelf -lW tests/bin/test_sculpt | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_sculpt | grep -q 'RWE'
	! readelf -lW tests/bin/test_sculpt | grep -q 'INTERP'
	./tests/bin/test_sculpt

test-uv-mikk: tests/test_uv_mikk.asm src/l3_domain/uv/uv.asm src/l2_core/edit_mesh.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_uv_mikk.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_uv_mikk.asm -o tests/bin/test_uv_mikk
	chmod +x tests/bin/test_uv_mikk
	readelf -lW tests/bin/test_uv_mikk | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_uv_mikk | grep -q 'RWE'
	! readelf -lW tests/bin/test_uv_mikk | grep -q 'INTERP'
	./tests/bin/test_uv_mikk

test-armature: tests/test_armature.asm src/l3_domain/rig/armature.asm src/l2_core/edit_mesh.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_armature.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_armature.asm -o tests/bin/test_armature
	chmod +x tests/bin/test_armature
	readelf -lW tests/bin/test_armature | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_armature | grep -q 'RWE'
	! readelf -lW tests/bin/test_armature | grep -q 'INTERP'
	./tests/bin/test_armature

test-constraints: tests/test_constraints.asm src/l3_domain/rig/constraints.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_constraints.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_constraints.asm -o tests/bin/test_constraints
	chmod +x tests/bin/test_constraints
	readelf -lW tests/bin/test_constraints | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_constraints | grep -q 'RWE'
	! readelf -lW tests/bin/test_constraints | grep -q 'INTERP'
	./tests/bin/test_constraints

test-animation: tests/test_animation.asm src/l3_domain/anim/animation.asm src/l3_domain/tape_verify.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_animation.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_animation.asm -o tests/bin/test_animation
	chmod +x tests/bin/test_animation
	readelf -lW tests/bin/test_animation | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_animation | grep -q 'RWE'
	! readelf -lW tests/bin/test_animation | grep -q 'INTERP'
	./tests/bin/test_animation

test-warp-cage: tests/test_warp_cage.asm src/l3_domain/sdf/warp_cage.asm src/l3_domain/sdf/mesh_sdf.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_warp_cage.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_warp_cage.asm -o tests/bin/test_warp_cage
	chmod +x tests/bin/test_warp_cage
	readelf -lW tests/bin/test_warp_cage | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_warp_cage | grep -q 'RWE'
	! readelf -lW tests/bin/test_warp_cage | grep -q 'INTERP'
	./tests/bin/test_warp_cage

test-rigid-sdf: tests/test_rigid_sdf.asm src/l3_domain/physics/rigid_sdf.asm src/l3_domain/sdf/field.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_rigid_sdf.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_rigid_sdf.asm -o tests/bin/test_rigid_sdf
	chmod +x tests/bin/test_rigid_sdf
	readelf -lW tests/bin/test_rigid_sdf | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_rigid_sdf | grep -q 'RWE'
	! readelf -lW tests/bin/test_rigid_sdf | grep -q 'INTERP'
	./tests/bin/test_rigid_sdf

test-soft-cloth: tests/test_soft_cloth.asm src/l3_domain/physics/soft_cloth.asm src/l2_core/edit_mesh.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_soft_cloth.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_soft_cloth.asm -o tests/bin/test_soft_cloth
	chmod +x tests/bin/test_soft_cloth
	readelf -lW tests/bin/test_soft_cloth | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_soft_cloth | grep -q 'RWE'
	! readelf -lW tests/bin/test_soft_cloth | grep -q 'INTERP'
	./tests/bin/test_soft_cloth

test-fluid-vol: tests/test_fluid_vol.asm src/l3_domain/physics/fluid_vol.asm src/l2_core/brick_tree.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_fluid_vol.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_fluid_vol.asm -o tests/bin/test_fluid_vol
	chmod +x tests/bin/test_fluid_vol
	readelf -lW tests/bin/test_fluid_vol | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_fluid_vol | grep -q 'RWE'
	! readelf -lW tests/bin/test_fluid_vol | grep -q 'INTERP'
	./tests/bin/test_fluid_vol

test-drawing: tests/test_drawing.asm src/l3_domain/drawing/drawing.asm src/l2_core/edit_mesh.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_drawing.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_drawing.asm -o tests/bin/test_drawing
	chmod +x tests/bin/test_drawing
	readelf -lW tests/bin/test_drawing | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_drawing | grep -q 'RWE'
	! readelf -lW tests/bin/test_drawing | grep -q 'INTERP'
	./tests/bin/test_drawing

test-compositor: tests/test_compositor.asm src/l4_render/compositor/compositor.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_compositor.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_compositor.asm -o tests/bin/test_compositor
	chmod +x tests/bin/test_compositor
	readelf -lW tests/bin/test_compositor | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_compositor | grep -q 'RWE'
	! readelf -lW tests/bin/test_compositor | grep -q 'INTERP'
	./tests/bin/test_compositor

test-sequencer: tests/test_sequencer.asm src/l3_domain/sequencer/sequencer.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_sequencer.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_sequencer.asm -o tests/bin/test_sequencer
	chmod +x tests/bin/test_sequencer
	readelf -lW tests/bin/test_sequencer | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_sequencer | grep -q 'RWE'
	! readelf -lW tests/bin/test_sequencer | grep -q 'INTERP'
	./tests/bin/test_sequencer

test-tracking: tests/test_tracking.asm src/l3_domain/tracking/tracking.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_tracking.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_tracking.asm -o tests/bin/test_tracking
	chmod +x tests/bin/test_tracking
	readelf -lW tests/bin/test_tracking | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_tracking | grep -q 'RWE'
	! readelf -lW tests/bin/test_tracking | grep -q 'INTERP'
	./tests/bin/test_tracking

test-blend-sdna: tests/test_blend_sdna.asm src/l6_io/codec/blend.asm src/l2_core/edit_mesh.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_blend_sdna.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_blend_sdna.asm -o tests/bin/test_blend_sdna
	chmod +x tests/bin/test_blend_sdna
	readelf -lW tests/bin/test_blend_sdna | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_blend_sdna | grep -q 'RWE'
	! readelf -lW tests/bin/test_blend_sdna | grep -q 'INTERP'
	./tests/bin/test_blend_sdna

test-usd-scene: tests/test_usd_scene.asm src/l6_io/codec/usd_scene.asm src/l3_domain/rig/armature.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_usd_scene.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_usd_scene.asm -o tests/bin/test_usd_scene
	chmod +x tests/bin/test_usd_scene
	readelf -lW tests/bin/test_usd_scene | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_usd_scene | grep -q 'RWE'
	! readelf -lW tests/bin/test_usd_scene | grep -q 'INTERP'
	./tests/bin/test_usd_scene

test-image-io: tests/test_image_io.asm src/l6_io/codec/image_io.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_image_io.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_image_io.asm -o tests/bin/test_image_io
	chmod +x tests/bin/test_image_io
	readelf -lW tests/bin/test_image_io | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_image_io | grep -q 'RWE'
	! readelf -lW tests/bin/test_image_io | grep -q 'INTERP'
	./tests/bin/test_image_io

test-fuzz-cert: tests/test_fuzz_cert.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_fuzz_cert.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_fuzz_cert.asm -o tests/bin/test_fuzz_cert
	chmod +x tests/bin/test_fuzz_cert
	readelf -lW tests/bin/test_fuzz_cert | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_fuzz_cert | grep -q 'RWE'
	! readelf -lW tests/bin/test_fuzz_cert | grep -q 'INTERP'
	./tests/bin/test_fuzz_cert

test-wal: tests/test_wal_hardening.asm src/l7_runtime/wal_intent.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . tests/test_wal_hardening.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_wal_hardening.asm -o tests/bin/test_wal_hardening
	chmod +x tests/bin/test_wal_hardening
	readelf -lW tests/bin/test_wal_hardening | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_wal_hardening | grep -q 'RWE'
	! readelf -lW tests/bin/test_wal_hardening | grep -q 'INTERP'
	./tests/bin/test_wal_hardening

test-preview-events: tests/test_preview_events.asm src/l7_runtime/preview/events.asm src/l2_core/store.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_preview_events.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_preview_events.asm -o tests/bin/test_preview_events
	chmod +x tests/bin/test_preview_events
	readelf -lW tests/bin/test_preview_events | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_preview_events | grep -q 'RWE'
	! readelf -lW tests/bin/test_preview_events | grep -q 'INTERP'
	./tests/bin/test_preview_events

test-preview-http: regigigas tests/test_e2e_preview_http.py
	python3 tests/test_e2e_preview_http.py

test-preview-window: regigigas tests/test_e2e_preview_window.py
	@if command -v offscreen >/dev/null 2>&1; then python3 tests/test_e2e_preview_window.py; else echo "SKIP: test_e2e_preview_window (offscreen not installed)"; fi

test-m3: regigigas tests/test_e2e_m3.py
	python3 tests/test_e2e_m3.py

test-m10: regigigas tests/test_e2e_m10_cert.py
	python3 tests/test_e2e_m10_cert.py

test-mcp: regigigas tests/test_e2e_mcp.py
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(STD_CHECK_HIDE) -I . src/main.asm
	python3 tests/test_e2e_mcp.py

test: test-foundation test-f64 test-store test-mesh test-csg test-brick test-studio test-export test-eval test-topics test-eval-tape test-sdf test-graph-mods test-render-core test-scene-bvh test-path-trace test-gpu-shader test-mesh-sdf test-qef-remesh test-sculpt test-uv-mikk test-armature test-constraints test-animation test-warp-cage test-rigid-sdf test-soft-cloth test-fluid-vol test-drawing test-compositor test-sequencer test-tracking test-blend-sdna test-usd-scene test-image-io test-fuzz-cert test-wal test-preview-events test-mcp test-preview-http test-preview-window test-m3 test-m10

clean:
	rm -rf regigigas tests/bin build *.lst *.map *.dfg *.d
