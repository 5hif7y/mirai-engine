//! mirai ui Ui_Phosphor
//! parameter strength {"default":0.35,"min":0,"max":1}
//! parameter lines {"default":64,"min":1,"max":1024}
//! parameter glow {"default":0.2,"min":0,"max":1}
//! parameter vignette {"default":0.4,"min":0,"max":1}
namespace Ui_Phosphor {
struct Parameters {float strength;float lines;float glow;float vignette;};
float4 evaluate(Mirai_Ui_Context ctx, Parameters p) {
    float phase=ctx.uv.y*clamp(p.lines,1.0,1024.0);
    // Fade to the mean when two scanlines would alias into the same pixel.
    float contrast=1.0-smoothstep(0.25,0.5,fwidth(phase));
    float line=0.5+0.5*contrast*cos(6.2831853*phase);
    float2 q=ctx.uv*2.0-1.0;
    float falloff=saturate(0.5*dot(q,q));
    float3 lit=ctx.color.rgb*(1.0+saturate(p.glow)*(1.0-ctx.color.rgb));
    lit*=1.0-saturate(p.strength)*line;
    return float4(lit*(1.0-saturate(p.vignette)*falloff*falloff),ctx.color.a);
}
}
