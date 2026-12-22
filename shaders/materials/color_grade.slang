//! mirai postprocess ColorGrade
//! parameter tint {"default":[1,1,1],"min":0,"max":16}
//! parameter offset {"default":[0,0,0],"min":-1,"max":1}
//! parameter contrast {"default":[1,1,1],"min":0,"max":8}
//! parameter saturation {"default":1,"min":0,"max":8}
// The grade of the exposed image, an ASC CDL (slope, offset, power and
// saturation, in that order) whose power turns around middle gray (0.18), so
// that contrast keeps the brightness of the image. By channel, tint colors the
// lights, offset the shadows and contrast pulls the two apart. How much of it
// shows is the fade of its layer.
namespace ColorGrade {
struct Parameters {float3 tint;float3 offset;float3 contrast;float saturation;};
float4 evaluate(Mirai_PostProcess_Context ctx, Parameters p) {
    float3 color=pow(max(ctx.color.rgb*p.tint+p.offset,1e-8)/0.18,p.contrast)*0.18;
    float luma=dot(color,float3(0.2126,0.7152,0.0722));
    return float4(max(lerp(float3(luma),color,p.saturation),0.0),ctx.color.a);
}
}
