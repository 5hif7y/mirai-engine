#include "native.slang"
// Unpacks referenced skinned poses directly from the renderer's persistent
// GPU skin_joints buffer (pass_skin_bones_bind) into world-space Gpu_Bone rows
// inside particle_world_bytes for Vfx programs (`//! resource name bones`).
#define PARTICLES_WRITABLE
#include "particles.slang"
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Skin_Joint { float4 current[3]; float4 previous[3]; };

struct Bone_Job {
    uint joint_first;
    uint joint_count;
    uint out_at;
    uint bind_at;
    float4 world[3];
    float4 previous[3];
    uint start_bone;
    uint dt_bits;
    uint pad0;
    uint pad1;
};

struct Params_Block {
    uint job_count;
    uint total_bones;
    uint pad0;
    uint pad1;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS7, 0)]] StructuredBuffer<Skin_Joint> skin_joints : register(MIRAI_REGISTER(t, SLOT_PASS7), space0);
[[vk::binding(SLOT_PASS8, 0)]] StructuredBuffer<Bone_Job> bone_jobs : register(MIRAI_REGISTER(t, SLOT_PASS8), space0);

// Composes two 3x4 row-major affine transforms: a * b.
void affine_mul(float4 a[3], float4 b[3], out float4 r[3]) {
    for (uint row = 0u; row < 3u; row++) {
        float4 ar = a[row];
        r[row] = float4(
            ar.x * b[0].x + ar.y * b[1].x + ar.z * b[2].x,
            ar.x * b[0].y + ar.y * b[1].y + ar.z * b[2].y,
            ar.x * b[0].z + ar.y * b[1].z + ar.z * b[2].z,
            ar.x * b[0].w + ar.y * b[1].w + ar.z * b[2].w + ar.w
        );
    }
}

// Shortest-arc angular velocity (rad/s) turning from `from` to `to` in `dt` seconds.
float3 bone_turn_rate(float4 from, float4 to, float dt) {
    if (!(dt > 0.0)) return float3(0.0);
    // delta = to * conj(from)
    float4 c = float4(-from.xyz, from.w);
    float4 d = float4(
        to.w * c.xyz + c.w * to.xyz + cross(to.xyz, c.xyz),
        to.w * c.w - dot(to.xyz, c.xyz)
    );
    if (d.w < 0.0) d = -d;
    float s = length(d.xyz);
    if (!(s > 1e-6)) return float3(0.0);
    return d.xyz * (2.0 * atan2(s, d.w) / (s * dt));
}

Bone_Job find_job(uint bone_index) {
    uint lo = 0u, hi = params.job_count;
    while (hi - lo > 1u) {
        uint mid = (lo + hi) >> 1u;
        if (bone_jobs[mid].start_bone <= bone_index) lo = mid;
        else hi = mid;
    }
    return bone_jobs[lo];
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.total_bones || params.job_count == 0u) return;
    Bone_Job job = find_job(id.x);
    uint local = id.x - job.start_bone;
    if (local >= job.joint_count) return;
    Skin_Joint joint = skin_joints[job.joint_first + local];
    float4 local_curr[3] = joint.current;
    float4 local_prev[3] = joint.previous;
    uint parent = INVALID;
    if (job.bind_at != INVALID) {
        uint bat = job.bind_at + local * 64u;
        float4 bind_rows[3] = {
            particle_frame_row(bat),
            particle_frame_row(bat + 16u),
            particle_frame_row(bat + 32u),
        };
        parent = particle_frame.Load(bat + 48u);
        affine_mul(joint.current, bind_rows, local_curr);
        affine_mul(joint.previous, bind_rows, local_prev);
    }
    float4 curr[3], prev[3];
    affine_mul(job.world, local_curr, curr);
    affine_mul(job.previous, local_prev, prev);
    float3 pos = float3(curr[0].w, curr[1].w, curr[2].w);
    float3 prev_pos = float3(prev[0].w, prev[1].w, prev[2].w);
    float4 rot = particle_turn_of(curr);
    float4 prev_rot = particle_turn_of(prev);
    float3 scl = particle_scale_of(curr);
    float dt = asfloat(job.dt_bits);
    float3 vel = dt > 0.0 ? (pos - prev_pos) / dt : float3(0.0);
    float3 ang = bone_turn_rate(prev_rot, rot, dt);
    uint out_at = job.out_at + local * PARTICLE_BONE_BYTES;
    particle_world_bytes.Store4(out_at, uint4(asuint(pos), parent));
    particle_world_bytes.Store4(out_at + 16u, asuint(rot));
    particle_world_bytes.Store4(out_at + 32u, uint4(asuint(scl), 0u));
    particle_world_bytes.Store4(out_at + 48u, uint4(asuint(vel), 0u));
    particle_world_bytes.Store4(out_at + 64u, uint4(asuint(ang), 0u));
}
