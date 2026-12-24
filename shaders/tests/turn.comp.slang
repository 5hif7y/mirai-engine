#include "native.slang"
#include "base.slang"
// turn_between of each four: v, from and to, and where the result goes.
[[vk::binding(0, 0)]] RWStructuredBuffer<float4> values : register(u0, space0);

[shader("compute")]
[numthreads(64, 1, 1)]
void main(uint3 dispatch_id : SV_DispatchThreadID) {
    uint at = dispatch_id.x * 4u;
    values[at + 3u] = float4(turn_between(values[at].xyz, values[at + 1u].xyz, values[at + 2u].xyz), 0.0);
}
