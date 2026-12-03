//! mirai surface Gloss
//! parameter roughness {"default":0.2,"min":0,"max":1}
// A Surface program built on the standard model that changes only roughness:
// its row already carries diffuse and emission for probe rays.
namespace Gloss {
struct Parameters {float roughness;};
Mirai_Surface evaluate(Mirai_Surface_Context ctx, Parameters p) {
    Mirai_Surface s=mirai_surface_standard(ctx);
    s.roughness=p.roughness;
    return s;
}
}
