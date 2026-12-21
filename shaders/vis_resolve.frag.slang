#include "native.slang"
//! per surface program =opaque plain=opaque layers=opaque still=opaque still_plain=opaque still_layers=opaque
//! specialize
// The material of each pixel of the visibility target (visibility.slang),
// once: a draw of each Surface program covers the view at the depth its
// pixels were classified at (vis_resolve.vert, vis_classify.frag), so only
// they run it. The triangle a pixel shows is built again with the function of
// the raster (gbuffer_build.slang), its barycentrics at the pixel and at the
// next pixels along x and y give the inputs and their exact screen gradients,
// and the targets are those gbuffer_output.slang writes. The stage of a
// program with a function vertex builds the corners of an instance of a batch
// where that function puts them, now and in the frame before (batch_programmed).
//
// A pixel of the quad that is not of this program (a helper) is given the
// triangle of a neighbor, at its own place, for the derivatives of the
// shading normal (specular antialiasing). A program that takes derivatives
// across the quad itself (mirai_program_derivatives: of its own uv, sampled
// by a plain uv, or ddx) gets them as the raster would: where the triangles
// of a quad do not continue one another (a silhouette, a seam of the uv) the
// quad evaluates again with the triangle of each of its pixels in all four.
// One that carries its derivatives (mirai_dual.slang), and the rows, which
// take the exact gradients of their uv, evaluate once.
//
// plain: without the reflectance target; layers: with the reflectance and the
// layers targets (as gbuffer.frag).
// quiet: in a frame off the feedback turn of the program, nothing it samples
// is recorded (textures_feedback_turn). decals: the view drew decals, which
// change the surface before it is packed (decal_buffer.slang).
//! variant plain MIRAI_GBUFFER_PLAIN=1
//! variant layers MIRAI_GBUFFER_LAYERS=1
//! variant still MIRAI_STILL=1
//! variant still_plain MIRAI_STILL=1 MIRAI_GBUFFER_PLAIN=1
//! variant still_layers MIRAI_STILL=1 MIRAI_GBUFFER_LAYERS=1
//! constant quiet MIRAI_TEXTURE_FEEDBACK_QUIET
//! constant decals MIRAI_DECALS
// No pose, row override, normal map, anisotropy or far surface on any live use.
//! constant simple MIRAI_SIMPLE_INPUTS
#include "vis_surface.slang"

// The tests of the program depth run before the fragment: a pixel of
// another program fails them, and is a helper of its quad.
[shader("fragment")]
[earlydepthstencil]
Stage_Output main(float4 pixel : SV_Position) {
    // A helper is a pixel of the quad that is not of this program: it gives
    // the others its derivatives and writes nothing, nor reports what it samples.
    bool helper = IsHelperLane();
    uint own = helper ? 0u : visibility.Load(int3(int2(pixel.xy), 0));
    return resolve_pixel(pixel.xy, helper, own);
}
