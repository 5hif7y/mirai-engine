//! mirai ui Ui_Hologram
//! parameter reveal {"default":1,"min":0,"max":1}
//! parameter scatter {"default":0.2,"min":0,"max":1}
//! parameter cell {"default":3,"min":0.5,"max":64}
//! parameter highlight {"default":0.8,"min":0,"max":1}
namespace Ui_Hologram {
struct Parameters {float reveal;float scatter;float cell;float highlight;};
float4 evaluate(Mirai_Ui_Context ctx, Parameters p) {
    if (p.reveal<=0.0) return float4(ctx.color.rgb,0.0);
    if (p.reveal>=1.0) return ctx.color;
    float2 at=saturate(ctx.uv)*min(ctx.size,1e6)/clamp(p.cell,0.5,64.0);
    float grain=mirai_cell_value(int3(int2(floor(at)),0));
    float threshold=lerp(ctx.uv.y,grain,saturate(p.scatter));
    float inside=saturate(p.reveal)-threshold;
    float pixel=max(fwidth(ctx.uv.y),1e-5);
    float coverage=saturate(0.5+inside/pixel);
    float band=1.0-smoothstep(0.0,max(0.04,pixel),inside);
    float3 color=lerp(ctx.color.rgb,float3(1.0),band*saturate(p.highlight));
    return float4(color,ctx.color.a*coverage);
}
}
