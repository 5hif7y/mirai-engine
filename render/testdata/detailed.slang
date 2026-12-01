//! mirai surface Detailed
//! detail 0.01
//! parameter color {"default":[1,0,0],"min":0,"max":1,"color":true}
// A program whose row stands for it where a pixel spans more than a
// centimetre: it paints its row over with color.
namespace Detailed {
struct Parameters {float3 color;};
Mirai_Surface evaluate(Mirai_Surface_Context ctx, Parameters p) {
    Mirai_Surface s=mirai_surface_standard(ctx);
    s.base_color=p.color;
    return s;
}
}
