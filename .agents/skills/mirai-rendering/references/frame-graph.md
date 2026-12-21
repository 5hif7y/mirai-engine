# Frame graph

Passes run on GPU; CPU uploads dirty data through the frame ring. Texture views record before
window views. Passes 2–15 form standard `Full`; custom [pipelines](views.md#render-pipelines) may
omit or interleave stages.

## Passes

1. **upload & air:** Dirty skinning, instances/materials/lights + [tree](lights.md#local-lights),
   `Geometry` extensions, ray refit + hw TLAS, whole-mesh indices, and
   [atmosphere](gi.md#atmosphere) tables (`air`) / per-view sky row + aerial on move.
2. **cull (phase 0):** `cull.comp`, `cull_clusters.comp`, `cull_bins.comp` (prev transform vs prev
   pyramid, cluster DAG `cut.slang`, frustum, normal cone). Bins clusters (two-sided/tested
   depth-bucketed nearest-first), records surface program IDs and activates glass dispatches.
3. **visibility & resolve:** Per-round compute (`raster_lists.slang`, up to `RASTER_ROUNDS`;
   `raster_programs.comp` + indirect `raster_vertices__<Program>.comp` for vertex programs) ->
   indexed indirect `visibility.slang` (tested uses fade + [mask map](materials.md#alpha), no
   programs). With material readers, `vis_classify.frag` writes 16-bit program depth for
   early-Z equal resolve once/pixel
   (`gbuffer_build.slang`; read G-buffer strictly via `include/gbuffer.slang`). Reflectance/layers
   targets follow each camera's opaque instances and batches. All layer writers use one attachment.
   Raster extensions clear the visibility ID where they win depth. With no material reader,
   a separate bin shades just these pixels. Empty depth still belongs to the sky.
   Transmission, subsurface and stylized payloads fit R32 when no visible row needs a coat, fuzz
   or anisotropy and no extension requests layers. Matching views share the target.
   Mask stages that may add nested cameras reserve room for wider layers before the parent
   draws. Ray hits use the whole scene.
   Raster material exports take 14 bytes per pixel before optional targets. Albedo and metallic use
   RGBA8 sRGB. R32U packs the octahedral normal in two signed 12-bit coordinates plus a byte
   of flags. RG8 holds roughness and ambient occlusion, bound together at `SLOT_DETAILS`.
   RG11B10F stores half the emission so the blue channel covers the finite lighting range
   through 65504 after decoding. Glass has separate formats and flags.
   PostProcess requests a packed normal only when its shader retains the normal binding.
   Shadow change marks need TAA or a temporal resolve reading the reactive mask.
   Motion (RG16F) and previous positions require TAA, a declared reader or inspection.
   The main depth is reversed D32. Only a simultaneous depth attachment and sample, a temporal
   sheet or a nested view can require separate storage for opaque depth.
   Ordinary opaque views bin visible pixels by program. `vis_shade.comp` reconstructs the
   triangle, evaluates the material and lights it directly into the scene image. TAA, auto
   exposure, light lists, glass and GI do not require material attachments. Normal readers after
   lighting need only the packed normal. Quad derivatives, pending programs, decal coverage and
   cinematic subsurface pixels use `vis_classify.frag` to select raster exports. The unused
   signed 12-bit value -2048 marks untouched normals. `vis_bin.comp` routes exported pixels to
   `vis_import.comp`, which uses the same lighting function in `vis_lighting.slang`. These sparse
   writes still reserve full-size attachments. Early attribute readers, full material exports,
   requested instance IDs, resolve counters and nested views can require a full export.
   Program shaders share the view's lighting constants and pipeline key cache.
4. **occlusion & extension geometry:** Farthest reversed-Z depth pyramid -> phase 1 retest/raster
   -> rebuild pyramid for consumers (`Stats.cull_dropped` grows lists and caches peaks in
   `Capacity_Marks`) -> sun atlas (`shadow receivers`/`cull`/`lists`/`raster` with `Direct`, so
   `Simulate` and later stages read this frame's maps via `.Shadow_Atlas`). Direct visibility
   without shadow receivers or a `.Hiz` reader keeps only the early culling pyramid. Extensions
   never receive partial depth as a complete previous pyramid. Runs `Simulate` (1st window view, or
   texture view if textures-only), `Gbuffer`, `Mask`, and [nested](views.md#nested-views) G-buffers.
   Pre-resolve [decals](materials.md#decals) (`cluster_draws.comp`, `decal.vert`/`frag`, `Decal`
   stage) apply in resolve (`decals` constant). Post-resolve `rest.comp` writes swaying batch
   displacement (zero hook clears pixel without rebuilding triangle).
5. **direct:** Build the light grid. Local shadow casters, light hooks and views requiring
   sun rays use `direct_samples` and `direct_points`, with `direct_rays` for software traversal.
   Ray scene maintenance follows readers, including explicit `.Ray_Scene` declarations.
   Opaque [sun lighting](lights.md#direct-light-of-a-view) samples the atlas in visibility shading.
6. **ddgi:** First window view updates [probe volume](gi.md#probe-volume) by priority.
7. **gather:** Reconstruct the receiving plane from depth and visibility. Gather probe radiance
   at the lighting resolution even with [contact occlusion](gi.md#contact-occlusion) off. When
   enabled, the contact horizon and optional rays attenuate the gathered light.
8. **composite:** Reconstruct nearby light samples, combine direct and indirect light, emission,
   air and background, then draw `Lit` (split around glass when visible). The same shader writes
   requested motion vectors for direct visibility surfaces.
9. **overlay:** Up to 4 Surface materials/instance over opaque/masked (depth-equal, no write, out
   of BVH/TLAS).
10. **translucent:** Each glass or lit blend peel clears private reverse Z. Its fragment
    rejects a depth at or behind opaque D32 before texture feedback. Only a split peel
    stores and reloads private Z. Additive blends and overflow draw back-to-front past
    the layers. Additive draws feed `Targets.reactive`. The first
    forward pass clears Composition independently of Reactive. Without draws only an explicit
    custom reader needs a clear. Temporal passes ignore retained coverage from earlier frames.
11. Shade [glass](materials.md#glass) layers back-to-front. Pixels without a layer belong
    to front `Blend`. Each layer runs rear `Blend` over its interval before its snapshot.
    With effects in water, first attenuate the background behind the pane or sea surface.
    Each effect travels its own wet path to that layer. Fog starts at the nearest pane.
    The point pass bounds transmission by the last group row needing the scene. In a medium this
    includes exits and bounds lighting too. Refraction can reach outside that rectangle,
    so a requested copy covers the whole view at every required mip. Run front
    `Lit`, integrate the eye path in `glass_inside`, then run front `Blend`. With no layers,
    `glass_inside` preserves the fog already integrated over the path. Distortion uses
    `distortion.frag` via shared `scene_copy`, feeding `Targets.reactive`.
12. **blended:** The `Blended` stage over the render-size image before the resolve (lens depth of
    field), in place, so TAA and a pipeline's own resolve (FSR) read it.
13. **taa:** Upscales to resolved size (10% moving, <= 64-frame still average, 3x3 YCoCg clamp,
    `Targets.reactive` + shadow-change marks, depth in alpha, disocclusion reset). A thick open
    sheet in the nearest glass layer reprojects at its world position and depth. Thin panes
    retain the opaque motion beneath them.
14. **exposure & HDR post:** Pre-TAA [exposure](display.md#exposure) meter (end of the last of
    `Transparency`, `Lit`, `Composite`), `Post` stage, ordered
    HDR PostProcess stack (`renderer_set_view_postprocesses` / `renderer_set_postprocesses`,
    mid-gray 0.18).
15. Exposure + [display transform](display.md#display-transform) + triangular 8-bit dither
    -> [outlines](#outlines) -> LDR PostProcess -> world panels -> debug lines ->
    [UI layers](ui.md#ui-world-panels-and-debug-lines).
16. **present:** Copy to swapchain; retains LDR for `renderer_capture`.

## Outlines

Unified editor (`Renderer.highlight`) and game (`Renderer.outlines`, `outline_level`) via
`Instance_Desc.highlight` (editor overrides game). Drawn unjittered at point resolution after
G-buffer (`mirai_outline` sees game styles only), occluded against 2x2 scene depth (`behind`
scale), filtered over conservative screen bounds into tonemap. `outline_only` draws mask only.

## Reference grid

`Environment.ground_grid` draws a procedural Y=0 plane in composite background (antialiased, depth-
limited, TAA-reprojected, zero meshes/shadows/picking); updates via `scene_set_environment` without
TLAS rebuild.

## Statistics

- `renderer_stats` reports GPU intervals (`cmd_timestamp` under `host.profile_request` /
  `rhi.timestamps_want`), cull/probe/ray counts, capacity drops, textures/memory, and
  `Stats.counters`. `renderer_gpu_submissions` / `renderer_gpu_clear` capture every submission of a
  host frame (calibrated timestamps aligned to `time.tick_now`).
- **Pass times:** Vulkan writes a timestamp after all prior commands at each mark. Metal samples
  only at encoder boundaries, so a timed frame ends the encoder and waits for the prior work at each
  mark (event signal/wait); a pass runs from the previous pass's end to its last encoder end
  (small encoders' start samples precede the wait), so passes never overlap or exceed the frame.
  Timing each pass prevents overlap across marks. `profile.capture` with `frame_only:true` keeps
  the normal command stream. Both modes count time shared with the preceding buffer once. The
  latency of a single submission still includes the overlap. Use display times for frame pacing.
- **Commands & kinds:** RHI counts draws, indirects, dispatches, and pipeline binds per pass on CPU
  (`rhi.Pass_Commands`, zero queries). Counts split by `Draw_Kind` (`Static`, `Skinned`, `Terrain`,
  `Foliage`, `Impostor`, `Grass`): `tested_kinds` vs `visible_kinds`, plus sub-pixel
  `small_triangles` / `rastered_triangles` (and per-level `Shadow_Stats`).
- **Per-mesh/material cost (`profile.cost`):** `renderer_cost_ask` / `renderer_cost` bind the
  `cost` constant pipelines (`.Debug` feature, made on request) on the first non-cut window frame
  (visibility pixels + forward fragments); no generation compiles a stage of its own for them.
