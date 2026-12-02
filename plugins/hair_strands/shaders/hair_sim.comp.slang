#include "native.slang"
#include "common.slang"
#include "hair_common.slang"
// Barycentric triangle-anchored GPU XPBD hair strand simulation.
// Each thread reads its root's live deformed scalp triangle directly from
// the scalp mesh's Pose_Slot (or static mesh), reconstructs the live TBN frame,
// and runs all XPBD substeps (predict, rest-shape restoration, bend, stretch,
// bone-attached GPU capsule collisions) in registers in one dispatch.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Hair_Sim_Params {
    uint root_first;
    uint strand_count;
    uint scalp_mesh;
    uint scalp_pose_slot; // Gpu_Pose word in indices, or INVALID for static scalp
    uint substeps;
    uint collider_count;
    uint joint_first;
    uint joint_count;
    uint flags;           // bit 0 = reset to live rest shape
    float dt;
    float damping;
    float stretch_compliance;
    float bend_compliance;
    float rest_stiffness;
    float wind_drag;
    float inertia_scale;
    float collision_margin;
    float time;
    uint pad0;
    uint pad1;
    float4 gravity_local; // xyz object-space gravity (m/s^2)
    float4 wind_local;    // xyz object-space wind (m/s), w gust Hz
    float4 prev_to_curr0; // inv(world_curr) * world_prev 3x4
    float4 prev_to_curr1;
    float4 prev_to_curr2;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Hair_Sim_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Hair_Root> roots : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] RWStructuredBuffer<Hair_Point> points : register(MIRAI_REGISTER(u, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<Hair_Collider> colliders : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] StructuredBuffer<Skin_Joint> skin_joints : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
[[vk::binding(SLOT_MESHES, 0)]] StructuredBuffer<Mesh> meshes : register(MIRAI_REGISTER(t, SLOT_MESHES), space0);
[[vk::binding(SLOT_VERTICES, 0)]] StructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(t, SLOT_VERTICES), space0);
[[vk::binding(SLOT_INDICES, 0)]] StructuredBuffer<uint> indices : register(MIRAI_REGISTER(t, SLOT_INDICES), space0);
#include "geometry.slang"

groupshared float4 gs_col_a[HAIR_COLLIDERS_MAX]; // xyz = posed point_a, w = radius + margin
groupshared float4 gs_col_b[HAIR_COLLIDERS_MAX]; // xyz = posed point_b, w = kind (0 sphere, 1 capsule)

float3 xform_point(float4 r0, float4 r1, float4 r2, float3 p) {
    return float3(dot(r0.xyz, p) + r0.w, dot(r1.xyz, p) + r1.w, dot(r2.xyz, p) + r2.w);
}

float3 xform_vec(float4 r0, float4 r1, float4 r2, float3 v) {
    return float3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
}

float3 skin_xform(Skin_Joint j, float3 p) {
    return float3(
        dot(j.current[0].xyz, p) + j.current[0].w,
        dot(j.current[1].xyz, p) + j.current[1].w,
        dot(j.current[2].xyz, p) + j.current[2].w
    );
}

void triangle_frame(float3 a, float3 b, float3 c, out float3 T, out float3 B, out float3 N) {
    float3 ab = b - a;
    float3 ac = c - a;
    float3 fn = cross(ab, ac);
    float fn2 = dot(fn, fn);
    N = fn2 > 1e-20 ? fn * rsqrt(fn2) : float3(0.0, 1.0, 0.0);
    float ab2 = dot(ab, ab);
    if (ab2 > 1e-20) {
        T = ab * rsqrt(ab2);
        T = T - N * dot(N, T);
        float t2 = dot(T, T);
        T = t2 > 1e-20 ? T * rsqrt(t2) : float3(1.0, 0.0, 0.0);
    } else {
        make_basis(N, T, B);
        return;
    }
    B = cross(N, T);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID) {
    uint col_count = min(params.collider_count, HAIR_COLLIDERS_MAX);
    if (lane.x < col_count) {
        Hair_Collider col = colliders[lane.x];
        float3 a = col.point_a;
        float3 b = col.point_b;
        if (col.bone >= 0 && uint(col.bone) < params.joint_count) {
            Skin_Joint j = skin_joints[params.joint_first + uint(col.bone)];
            a = skin_xform(j, a);
            if (col.kind != 0u) b = skin_xform(j, b);
        }
        gs_col_a[lane.x] = float4(a, col.radius + params.collision_margin);
        gs_col_b[lane.x] = float4(b, float(col.kind));
    }
    GroupMemoryBarrierWithGroupSync();

    if (id.x >= params.strand_count) return;
    Hair_Root root = roots[params.root_first + id.x];
    uint count = min(root.point_count, HAIR_MAX_POINTS_PER_STRAND);
    if (count < 2u) return;

    // Read live deformed scalp triangle directly from Pose_Slot (or static mesh).
    float3 ta, tb, tc;
    uint mat_word;
    mesh_triangle_positions_posed(meshes[params.scalp_mesh], params.scalp_pose_slot, root.primitive, ta, tb, tc, mat_word);
    float3 tri_t, tri_b, tri_n;
    triangle_frame(ta, tb, tc, tri_t, tri_b, tri_n);
    float bary_w = max(0.0, 1.0 - root.bary_u - root.bary_v);
    float3 live_root = ta * bary_w + tb * root.bary_u + tc * root.bary_v + tri_n * root.normal_offset;

    float3 pos[HAIR_MAX_POINTS_PER_STRAND];
    float3 prev[HAIR_MAX_POINTS_PER_STRAND];
    float3 vel[HAIR_MAX_POINTS_PER_STRAND];
    float3 target[HAIR_MAX_POINTS_PER_STRAND];
    float seg_len[HAIR_MAX_POINTS_PER_STRAND];
    float bend_len[HAIR_MAX_POINTS_PER_STRAND];
    float stiff_w[HAIR_MAX_POINTS_PER_STRAND];

    bool is_reset = (params.flags & 1u) != 0u;
    float3 prev_root = live_root;

    for (uint k = 0u; k < count; ++k) {
        Hair_Point hp = points[root.point_first + k];
        if (k == 0u && !is_reset) {
            prev_root = hp.prev_root_dir.xyz;
        }
        float3 local_off = hp.rest_local.xyz;
        target[k] = live_root + tri_t * local_off.x + tri_b * local_off.y + tri_n * local_off.z;
        seg_len[k] = hp.pos_seg_len.w;
        bend_len[k] = hp.vel_bend_len.w;
        stiff_w[k] = hp.rest_local.w;

        if (is_reset || k == 0u) {
            pos[k] = is_reset ? target[k] : live_root;
            prev[k] = pos[k];
            vel[k] = float3(0.0);
        } else {
            float3 p_cur = hp.pos_seg_len.xyz;
            float3 v_cur = hp.vel_bend_len.xyz;
            float3 p_moved = xform_point(params.prev_to_curr0, params.prev_to_curr1, params.prev_to_curr2, p_cur);
            float3 v_moved = xform_vec(params.prev_to_curr0, params.prev_to_curr1, params.prev_to_curr2, v_cur);
            pos[k] = lerp(p_cur, p_moved, params.inertia_scale);
            prev[k] = pos[k];
            vel[k] = lerp(v_cur, v_moved, params.inertia_scale);
        }
    }

    if (!is_reset && params.dt > 1e-6) {
        uint steps = max(params.substeps, 1u);
        float sub_dt = params.dt / float(steps);
        float inv_dt2 = 1.0 / max(sub_dt * sub_dt, 1e-8);
        float stretch_alpha = max(params.stretch_compliance, 0.0) * inv_dt2;
        float bend_alpha = max(params.bend_compliance, 0.0) * inv_dt2;
        float damp = exp(-max(params.damping, 0.0) * sub_dt);

        for (uint s = 0u; s < steps; ++s) {
            float frac = float(s + 1u) / float(steps);
            float3 sub_root = lerp(prev_root, live_root, frac);
            float3 root_delta = sub_root - live_root;
            pos[0] = sub_root;
            prev[0] = sub_root;

            // 1. Predict free points under gravity, wind (with gusts), and damping.
            for (uint k = 1u; k < count; ++k) {
                float3 wind_v = params.wind_local.xyz;
                float gust_hz = params.wind_local.w;
                if (gust_hz > 0.0 && dot(wind_v, wind_v) > 1e-8) {
                    float phase = 6.2831853 * (params.time * gust_hz + dot(pos[k], float3(0.7, 0.5, 0.9)) + float(id.x) * 0.13);
                    wind_v *= (0.85 + 0.3 * sin(phase));
                }
                float3 wind_accel = (wind_v - vel[k]) * params.wind_drag;
                vel[k] = vel[k] * damp + (params.gravity_local.xyz + wind_accel) * sub_dt;
                prev[k] = pos[k];
                pos[k] = pos[k] + vel[k] * sub_dt;
            }

            // 2. XPBD strand constraints (rest-shape restoration, 2-hop bend, 1-hop stretch).
            for (uint iter = 0u; iter < 2u; ++iter) {
                // Rest-shape restoration toward live scalp-frame rest curve.
                if (params.rest_stiffness > 0.0) {
                    for (uint k = 1u; k < count; ++k) {
                        float w_restore = saturate(params.rest_stiffness * stiff_w[k] * sub_dt * 10.0);
                        pos[k] = lerp(pos[k], target[k] + root_delta, w_restore);
                    }
                }
                // 2-hop bending distance constraints.
                for (uint k = 2u; k < count; ++k) {
                    float rlen = bend_len[k];
                    if (rlen <= 1e-6) continue;
                    float wa = (k == 2u) ? 0.0 : 1.0;
                    float wb = 1.0;
                    float3 d = pos[k] - pos[k - 2u];
                    float dist = length(d);
                    if (dist > 1e-6) {
                        float corr = (dist - rlen) / (wa + wb + bend_alpha);
                        float3 dir = d / dist;
                        if (wa > 0.0) pos[k - 2u] += dir * (corr * wa);
                        pos[k] -= dir * (corr * wb);
                    }
                }
                // 1-hop stretch distance constraints (root-to-tip).
                for (uint k = 1u; k < count; ++k) {
                    float rlen = seg_len[k];
                    if (rlen <= 1e-6) continue;
                    float wa = (k == 1u) ? 0.0 : 1.0;
                    float wb = 1.0;
                    float3 d = pos[k] - pos[k - 1u];
                    float dist = length(d);
                    if (dist > 1e-6) {
                        float corr = (dist - rlen) / (wa + wb + stretch_alpha);
                        float3 dir = d / dist;
                        if (wa > 0.0) pos[k - 1u] += dir * (corr * wa);
                        pos[k] -= dir * (corr * wb);
                    }
                }
            }

            // 3. Bone-attached sphere/capsule collisions.
            for (uint k = 1u; k < count; ++k) {
                float3 p = pos[k];
                for (uint ci = 0u; ci < col_count; ++ci) {
                    float3 ca = gs_col_a[ci].xyz;
                    float r = gs_col_a[ci].w;
                    float3 cb = gs_col_b[ci].xyz;
                    bool is_capsule = gs_col_b[ci].w > 0.5;
                    float3 closest = ca;
                    if (is_capsule) {
                        float3 ab = cb - ca;
                        float ab2 = dot(ab, ab);
                        float t = ab2 > 1e-8 ? saturate(dot(p - ca, ab) / ab2) : 0.0;
                        closest = ca + ab * t;
                    }
                    float3 diff = p - closest;
                    float dist = length(diff);
                    if (dist < r) {
                        float3 n = dist > 1e-6 ? diff / dist : float3(0.0, 1.0, 0.0);
                        p = closest + n * r;
                    }
                }
                pos[k] = p;
            }

            // Final stretch projection after collision so strands stay inextensible.
            for (uint k = 1u; k < count; ++k) {
                float rlen = seg_len[k];
                if (rlen <= 1e-6) continue;
                float3 d = pos[k] - pos[k - 1u];
                float dist = length(d);
                if (dist > 1e-6) {
                    pos[k] = pos[k - 1u] + d * (rlen / dist);
                }
            }

            // 4. Derive substep velocities with stability cap.
            const float MAX_SPEED = 30.0;
            for (uint k = 1u; k < count; ++k) {
                float3 v = (pos[k] - prev[k]) / sub_dt;
                float s2 = dot(v, v);
                if (s2 > MAX_SPEED * MAX_SPEED) v *= MAX_SPEED * rsqrt(s2);
                vel[k] = v;
            }
        }
    }

    // Store final simulated points and live scalp normal for ribbon orientation.
    for (uint k = 0u; k < count; ++k) {
        uint pi = root.point_first + k;
        points[pi].pos_seg_len.xyz = pos[k];
        points[pi].vel_bend_len.xyz = vel[k];
        points[pi].prev_root_dir.xyz = (k == 0u) ? live_root : tri_n;
    }
}
