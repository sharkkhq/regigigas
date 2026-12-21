SAPPHIRE     ?= $(HOME)/Sharkk/sapphire/sapphire
HYDRO        ?= $(HOME)/Sharkk/sapphire/hydro
KAHLUA_DIR   ?= $(HOME)/Sharkk/kahlua
CHAI_DIR     ?= $(HOME)/Sharkk/chai
ESPRESSO_DIR ?= $(HOME)/Sharkk/espresso
HOST_ARCH := $(shell uname -m)
ifeq ($(HOST_ARCH),aarch64)
TARGET ?= aapcs64
else
TARGET ?= sysv_x64
endif

CHECK_TARGETS ?= sysv_x64,aapcs64
SAPPHIRE_OPT  ?= --opt max

SRC_ALL := src/main.asm src/l0_abi/core.asm src/l2_core/f64_ops.asm src/l2_core/store.asm \
           src/l2_core/eval_graph.asm src/l2_core/edit_mesh.asm src/l2_core/modeling_ops.asm src/l2_core/csg_fast.asm src/l2_core/csg.asm src/l2_core/brick_tree.asm \
           src/l3_domain/tape_verify.asm src/l3_domain/sdf/field.asm src/l3_domain/sdf/mesh_sdf.asm src/l3_domain/sdf/grid_sdf.asm \
           src/l3_domain/sdf/to_mesh.asm src/l3_domain/remesh.asm src/l3_domain/sculpt/sculpt.asm \
           src/l3_domain/uv/uv.asm src/l3_domain/rig/armature.asm src/l3_domain/rig/constraints.asm \
           src/l3_domain/anim/animation.asm src/l3_domain/sdf/warp_cage.asm \
           src/l3_domain/physics/rigid_sdf.asm src/l3_domain/physics/soft_cloth.asm \
           src/l3_domain/physics/fluid_vol.asm src/l3_domain/drawing/drawing.asm \
           src/l3_domain/sequencer/sequencer.asm src/l3_domain/tracking/tracking.asm \
           src/l4_render/compositor/compositor.asm \
           src/l3_domain/graph.asm src/l3_domain/modifiers.asm \
           src/l4_render/studio.asm src/l4_render/bifrost_studio.asm src/l4_render/core/render_core.asm \
           src/l4_render/path_trace/pt_fast.asm src/l4_render/path_trace/scene_bvh.asm src/l4_render/path_trace/pt_shading.asm src/l4_render/path_trace/integrator.asm \
           src/l5_lang/eval.asm src/l5_lang/topics_data.asm \
           src/l5_lang/topics.asm src/l6_io/io_util.asm src/l6_io/export.asm \
           src/l6_io/codec_vox.asm src/l6_io/codec_extra.asm \
           src/l6_io/codec_step.asm src/l6_io/import_mesh.asm \
           src/l6_io/codec/blend.asm src/l6_io/codec/usd_scene.asm src/l6_io/codec/image_io.asm \
           src/l6_io/png_downscale.asm src/l6_io/anim_export.asm src/l6_io/glb_scene.asm \
           src/l6_io/codec_mex.asm src/l6_io/codec_tex.asm src/l6_io/codec_dds.asm src/l6_io/codec_spk.asm src/l6_io/asset_cli.asm \
           src/l6_io/import_glb.asm src/l6_io/anim_glb.asm \
           src/l7_runtime/wal_intent.asm src/l7_runtime/preview/events.asm \
           src/l7_runtime/preview/browser.asm src/l7_runtime/preview/window.asm src/l7_runtime/mcp.asm \
           src/l7_runtime/project.asm src/l7_runtime/project_cli.asm

define VERIFY_WX
chmod +x $(1) && \
readelf -lW $(1) | grep -q 'GNU_STACK.*RW ' && \
! readelf -lW $(1) | grep -q 'RWE' && \
! readelf -lW $(1) | grep -q 'INTERP'
endef

ASM_TEST_TARGETS :=
ASM_CHECK_TARGETS :=

# ASM_TEST(name, src_asm, extra_deps)
define ASM_TEST
ASM_TEST_TARGETS += $(1)
ASM_CHECK_TARGETS += check-$(1)

tests/bin/$(basename $(notdir $(2))): $(2) $$(SRC_ALL) $(3) | tests/bin
	$$(SAPPHIRE) check --target $$(CHECK_TARGETS) --contracts --lint --fmt $(2)
	$$(SAPPHIRE) build --target $$(TARGET) --prune $$(SAPPHIRE_OPT) $(2) -o $$@
	$$(call VERIFY_WX,$$@)

.PHONY: $(1) check-$(1)
$(1): tests/bin/$(basename $(notdir $(2)))
	./tests/bin/$(basename $(notdir $(2)))

check-$(1):
	$$(SAPPHIRE) check --target $$(CHECK_TARGETS) --contracts --lint --fmt $(2)
endef

.PHONY: all hydro check check-main check-bench bench-zone-stream test gen-topics clean \
        test-preview-http test-preview-window test-m3 test-m10 test-mcp \
        test-csg-fuzz test-edge-cases \
        test-bind-kahlua test-bind-chai test-bind-espresso test-bindings

all: regigigas

hydro: src/l2_core/modeling_ops.asm src/l2_core/csg_fast.asm src/l4_render/path_trace/pt_fast.asm src/l4_render/path_trace/pt_shading.asm src/l6_io/codec_mex.asm src/l6_io/codec_tex.asm src/l6_io/codec_dds.asm src/l6_io/codec_spk.asm src/l6_io/asset_cli.asm src/l6_io/png_downscale.asm src/l6_io/anim_export.asm src/l6_io/glb_scene.asm src/l7_runtime/project.asm src/l7_runtime/project_cli.asm src/l7_runtime/bind_kahlua.asm src/l7_runtime/bind_chai.asm src/l7_runtime/bind_espresso.asm tests/bench_zone_core.asm

src/l2_core/modeling_ops.asm: src/l2_core/modeling_ops.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l2_core/csg_fast.asm: src/l2_core/csg_fast.hydro src/l2_core/modeling_ops.asm
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l4_render/path_trace/pt_fast.asm: src/l4_render/path_trace/pt_fast.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l4_render/path_trace/pt_shading.asm: src/l4_render/path_trace/pt_shading.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l7_runtime/project.asm: src/l7_runtime/project.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l7_runtime/project_cli.asm: src/l7_runtime/project_cli.hydro src/l7_runtime/project.asm
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l7_runtime/bind_kahlua.asm: src/l7_runtime/bind_kahlua.hydro src/l7_runtime/project.asm
	$(HYDRO) compile -t portable --reproducible -I src -I $(KAHLUA_DIR) $< -o $@

src/l7_runtime/bind_chai.asm: src/l7_runtime/bind_chai.hydro src/l7_runtime/project.asm
	$(HYDRO) compile -t portable --reproducible -I src -I $(CHAI_DIR) $< -o $@

src/l7_runtime/bind_espresso.asm: src/l7_runtime/bind_espresso.hydro src/l7_runtime/project.asm
	$(HYDRO) compile -t portable --reproducible -I src -I $(ESPRESSO_DIR) $< -o $@

src/l6_io/glb_scene.asm: src/l6_io/glb_scene.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l6_io/png_downscale.asm: src/l6_io/png_downscale.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l6_io/anim_export.asm: src/l6_io/anim_export.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

tests/bench_zone_core.asm: tests/bench_zone_core.hydro src/l6_io/codec_mex.asm src/l6_io/codec_tex.asm
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

tests/bin/bench_zone_stream: tests/bench_zone_stream.asm tests/bench_zone_core.asm $(SRC_ALL) | tests/bin
	$(SAPPHIRE) check --target $(CHECK_TARGETS) --contracts --lint --fmt tests/bench_zone_stream.asm
	$(SAPPHIRE) build --target $(TARGET) --prune $(SAPPHIRE_OPT) tests/bench_zone_stream.asm -o $@
	$(call VERIFY_WX,$@)

bench-zone-stream: tests/bin/bench_zone_stream

src/l6_io/codec_mex.asm: src/l6_io/codec_mex.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l6_io/codec_tex.asm: src/l6_io/codec_tex.hydro
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l6_io/codec_dds.asm: src/l6_io/codec_dds.hydro src/l6_io/codec_tex.asm
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l6_io/codec_spk.asm: src/l6_io/codec_spk.hydro src/l6_io/codec_tex.asm
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

src/l6_io/asset_cli.asm: src/l6_io/asset_cli.hydro src/l6_io/codec_tex.asm src/l6_io/codec_dds.asm
	$(HYDRO) compile -t portable --reproducible -I src $< -o $@

regigigas: $(SRC_ALL)
	$(SAPPHIRE) build --target $(TARGET) --prune $(SAPPHIRE_OPT) src/main.asm -o $@.tmp
	$(call VERIFY_WX,$@.tmp)
	mv -f $@.tmp $@

gen-topics:
	python3 tools/gen_registry.py

tests/bin:
	mkdir -p tests/bin

$(eval $(call ASM_TEST,test-foundation,tests/test_foundation.asm))
$(eval $(call ASM_TEST,test-f64,tests/test_f64_ops.asm))
$(eval $(call ASM_TEST,test-store,tests/test_store.asm))
$(eval $(call ASM_TEST,test-mesh,tests/test_edit_mesh.asm))
$(eval $(call ASM_TEST,test-csg,tests/test_csg.asm))
$(eval $(call ASM_TEST,test-brick,tests/test_brick_vox.asm))
$(eval $(call ASM_TEST,test-studio,tests/test_studio.asm))
$(eval $(call ASM_TEST,test-export,tests/test_export.asm))
$(eval $(call ASM_TEST,test-eval,tests/test_eval.asm))
$(eval $(call ASM_TEST,test-topics,tests/test_topics.asm))
$(eval $(call ASM_TEST,test-eval-tape,tests/test_eval_tape.asm))
$(eval $(call ASM_TEST,test-sdf,tests/test_sdf_field.asm))
$(eval $(call ASM_TEST,test-graph-mods,tests/test_graph_mods.asm))
$(eval $(call ASM_TEST,test-render-core,tests/test_render_core.asm))
$(eval $(call ASM_TEST,test-scene-bvh,tests/test_scene_bvh.asm))
$(eval $(call ASM_TEST,test-path-trace,tests/test_path_trace.asm))
$(eval $(call ASM_TEST,test-gpu-shader,tests/test_gpu_shader.asm,src/l4_render/path_trace/gpu_kernel.asm))
$(eval $(call ASM_TEST,test-mesh-sdf,tests/test_mesh_sdf.asm))
$(eval $(call ASM_TEST,test-qef-remesh,tests/test_qef_remesh.asm))
$(eval $(call ASM_TEST,test-sculpt,tests/test_sculpt.asm))
$(eval $(call ASM_TEST,test-uv-mikk,tests/test_uv_mikk.asm))
$(eval $(call ASM_TEST,test-armature,tests/test_armature.asm))
$(eval $(call ASM_TEST,test-constraints,tests/test_constraints.asm))
$(eval $(call ASM_TEST,test-animation,tests/test_animation.asm))
$(eval $(call ASM_TEST,test-warp-cage,tests/test_warp_cage.asm))
$(eval $(call ASM_TEST,test-rigid-sdf,tests/test_rigid_sdf.asm))
$(eval $(call ASM_TEST,test-soft-cloth,tests/test_soft_cloth.asm))
$(eval $(call ASM_TEST,test-fluid-vol,tests/test_fluid_vol.asm))
$(eval $(call ASM_TEST,test-drawing,tests/test_drawing.asm))
$(eval $(call ASM_TEST,test-compositor,tests/test_compositor.asm))
$(eval $(call ASM_TEST,test-sequencer,tests/test_sequencer.asm))
$(eval $(call ASM_TEST,test-tracking,tests/test_tracking.asm))
$(eval $(call ASM_TEST,test-blend-sdna,tests/test_blend_sdna.asm))
$(eval $(call ASM_TEST,test-usd-scene,tests/test_usd_scene.asm))
$(eval $(call ASM_TEST,test-image-io,tests/test_image_io.asm))
$(eval $(call ASM_TEST,test-anim-glb,tests/test_anim_glb.asm))
$(eval $(call ASM_TEST,test-fuzz-cert,tests/test_fuzz_cert.asm))
$(eval $(call ASM_TEST,test-wal,tests/test_wal_hardening.asm))
$(eval $(call ASM_TEST,test-preview-events,tests/test_preview_events.asm))
$(eval $(call ASM_TEST,test-codec-cad,tests/test_codec_cad.asm))
$(eval $(call ASM_TEST,test-mex-tex-spk,tests/test_mex_tex_spk.asm))
$(eval $(call ASM_TEST,test-import-glb,tests/test_import_glb.asm))
$(eval $(call ASM_TEST,test-asset-cli,tests/test_asset_cli.asm))
$(eval $(call ASM_TEST,test-bifrost-studio,tests/test_bifrost_studio.asm,src/l4_render/bifrost_studio.asm))
$(eval $(call ASM_TEST,test-glb-scene,tests/test_glb_scene.asm,src/l6_io/glb_scene.asm))
$(eval $(call ASM_TEST,test-project,tests/test_project.asm,src/l7_runtime/project.asm))
$(eval $(call ASM_TEST,test-modeling-ops,tests/test_modeling_ops.asm,src/l2_core/modeling_ops.asm))
$(eval $(call ASM_TEST,test-csg-fast,tests/test_csg_fast.asm,src/l2_core/csg_fast.asm))
$(eval $(call ASM_TEST,test-pt-shading,tests/test_pt_shading.asm,src/l4_render/path_trace/pt_shading.asm))
$(eval $(call ASM_TEST,test-pt-fast,tests/test_pt_fast.asm,src/l4_render/path_trace/pt_fast.asm))

check-main:
	$(SAPPHIRE) check --target $(CHECK_TARGETS) --contracts --lint --fmt src/main.asm

check-bench:
	$(SAPPHIRE) check --target $(CHECK_TARGETS) --contracts --lint --fmt tests/bench_tri_to_sdf.asm
	$(SAPPHIRE) check --target $(CHECK_TARGETS) --contracts --lint --fmt tests/bench_zone_stream.asm

check: check-main $(ASM_CHECK_TARGETS) check-bench

test-preview-http: regigigas tests/test_e2e_preview_http.py
	python3 tests/test_e2e_preview_http.py

test-preview-window: regigigas tests/test_e2e_preview_window.py
	@if command -v offscreen >/dev/null 2>&1; then python3 tests/test_e2e_preview_window.py; else echo "SKIP: test_e2e_preview_window (offscreen not installed)"; fi

test-m3: regigigas tests/test_e2e_m3.py
	python3 tests/test_e2e_m3.py

test-m10: regigigas tests/test_e2e_m10_cert.py
	python3 tests/test_e2e_m10_cert.py

test-mcp: regigigas tests/test_e2e_mcp.py
	$(SAPPHIRE) check --target $(CHECK_TARGETS) --contracts --lint --fmt src/main.asm
	python3 tests/test_e2e_mcp.py

test-bind-kahlua: tests/test_bind_kahlua.asm src/l7_runtime/bind_kahlua.asm $(SRC_ALL) | tests/bin
	@if [ -d "$(KAHLUA_DIR)" ]; then \
		$(SAPPHIRE) check --target $(CHECK_TARGETS) --contracts --lint --fmt -I src -I $(KAHLUA_DIR) tests/test_bind_kahlua.asm && \
		$(SAPPHIRE) build --target $(TARGET) --prune $(SAPPHIRE_OPT) -I src -I $(KAHLUA_DIR) tests/test_bind_kahlua.asm -o tests/bin/test_bind_kahlua && \
		$(call VERIFY_WX,tests/bin/test_bind_kahlua) && \
		./tests/bin/test_bind_kahlua; \
	else echo "SKIP: test-bind-kahlua ($(KAHLUA_DIR) not found)"; fi

test-bind-chai: tests/test_bind_chai.asm src/l7_runtime/bind_chai.asm $(SRC_ALL) | tests/bin
	@if [ -d "$(CHAI_DIR)" ]; then \
		$(SAPPHIRE) check --target $(CHECK_TARGETS) --contracts --lint --fmt -I src -I $(CHAI_DIR) tests/test_bind_chai.asm && \
		$(SAPPHIRE) build --target $(TARGET) --prune $(SAPPHIRE_OPT) -I src -I $(CHAI_DIR) tests/test_bind_chai.asm -o tests/bin/test_bind_chai && \
		$(call VERIFY_WX,tests/bin/test_bind_chai) && \
		./tests/bin/test_bind_chai; \
	else echo "SKIP: test-bind-chai ($(CHAI_DIR) not found)"; fi

test-bind-espresso: tests/test_bind_espresso.asm src/l7_runtime/bind_espresso.asm $(SRC_ALL) | tests/bin
	@if [ -d "$(ESPRESSO_DIR)" ]; then \
		$(SAPPHIRE) check --target $(CHECK_TARGETS) --contracts --lint --fmt -I src -I $(ESPRESSO_DIR) tests/test_bind_espresso.asm && \
		$(SAPPHIRE) build --target $(TARGET) --prune $(SAPPHIRE_OPT) -I src -I $(ESPRESSO_DIR) tests/test_bind_espresso.asm -o tests/bin/test_bind_espresso && \
		$(call VERIFY_WX,tests/bin/test_bind_espresso) && \
		./tests/bin/test_bind_espresso; \
	else echo "SKIP: test-bind-espresso ($(ESPRESSO_DIR) not found)"; fi

test-csg-fuzz: regigigas tests/test_csg_fuzz.py
	python3 tests/test_csg_fuzz.py --seeds 30

test-edge-cases: regigigas tests/test_edge_cases.py
	python3 tests/test_edge_cases.py

test-bindings: test-bind-kahlua test-bind-chai test-bind-espresso

test: $(ASM_TEST_TARGETS) test-bindings test-csg-fuzz test-edge-cases test-mcp test-preview-http test-preview-window test-m3 test-m10

clean:
	rm -rf regigigas tests/bin build *.lst *.map *.dfg *.d
