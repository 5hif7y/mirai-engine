//! mirai ui Ui_Frosted_Glass
//! parameter sheen {"default":0.25,"min":0,"max":1}
//! parameter frost {"default":0.1,"min":0,"max":1}
//! parameter rim {"default":0.4,"min":0,"max":1}
//! parameter width {"default":3,"min":0.5,"max":32}
namespace Ui_Frosted_Glass {
struct Parameters {float sheen;float frost;float rim;float width;};
float4 evaluate(Mirai_Ui_Context ctx, Parameters p) {
    float2 uv=saturate(ctx.uv);
    float2 at=uv*min(ctx.size,1e6);
    float grain=mirai_cell_value(int3(int2(floor(at)),0))-0.5;
    float2 edge=min(uv,1.0-uv)*ctx.size;
    float rim=1.0-smoothstep(0.0,clamp(p.width,0.5,32.0),min(edge.x,edge.y));
    float light=1.0-dot(uv,float2(0.35,0.65));
    float shine=saturate(p.sheen)*light*light+saturate(p.rim)*rim;
    float3 tint=lerp(ctx.color.rgb,float3(1.0),saturate(shine));
    return float4(saturate(tint+grain*saturate(p.frost)),ctx.color.a);
}
}
