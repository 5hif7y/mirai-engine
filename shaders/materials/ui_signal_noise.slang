//! mirai ui Ui_Signal_Noise
//! parameter intensity {"default":0.25,"min":0,"max":1}
//! parameter rate {"default":24,"min":0,"max":60}
//! parameter grain {"default":2,"min":0.5,"max":32}
//! parameter jitter {"default":0.5,"min":0,"max":1}
namespace Ui_Signal_Noise {
struct Parameters {float intensity;float rate;float grain;float jitter;};
float4 evaluate(Mirai_Ui_Context ctx, Parameters p) {
    float strength=saturate(p.intensity);
    if (strength==0.0) return ctx.color;
    int tick=int(floor(frac(ctx.time*clamp(p.rate,0.0,60.0)/65536.0)*65536.0));
    float2 at=saturate(ctx.uv)*min(ctx.size,1e6)/clamp(p.grain,0.5,32.0);
    // Occasional strips of broken signal shift independently of the fine static.
    int row=int(at.y/5.0);
    float shift=mirai_cell_value(int3(0,row,tick))*2.0-1.0;
    float tear=saturate(p.jitter)*smoothstep(0.7,1.0,abs(shift));
    at.x+=shift*tear*24.0;
    float grain=mirai_cell_value(int3(int2(floor(at)),tick));
    float streak=mirai_cell_value(int3(int(floor(at.x/16.0)),row,tick));
    float signal=lerp(grain,streak,tear);
    return float4(lerp(ctx.color.rgb,float3(signal),saturate(strength*(1.0+tear))),ctx.color.a);
}
}
