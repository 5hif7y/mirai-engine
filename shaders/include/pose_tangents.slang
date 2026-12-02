#ifndef MIRAI_POSE_TANGENTS_SLANG
#define MIRAI_POSE_TANGENTS_SLANG
// Shared structures and frame resolution helpers for batched GPU recompute
// tangents (pose_tangents_accum.comp.slang & pose_tangents_resolve.comp.slang).

struct Pose_Tangent_Params {
    uint count;
    uint total_groups;
    uint pad0;
    uint pad1;
};

struct Pose_Tangent_Job {
    uint start_group;
    uint cluster_first;
    uint mesh;
    uint posed_word;
    uint first_vertex;
    uint weld_base;
    uint normal_accum_base;
    uint tangent_accum_base;
};

// Rotates the imported rest-pose authored normal V by the shortest-arc
// Rodrigues rotation taking rest face-normal sum A to deformed face-normal
// sum B. Preserves authored/weighted/stylized normals while matching geometric
// normals whenever V agrees with A.
bool resolve_recomputed_normal(float3 rest_sum, float3 posed_sum, float3 imported_n, out float3 out_n) {
    out_n = imported_n;
    float posed_len2 = dot(posed_sum, posed_sum);
    float imp_len2 = dot(imported_n, imported_n);
    if (!(posed_len2 > 1.0) || !(imp_len2 > 1e-12)) return false;
    float3 B = posed_sum * rsqrt(posed_len2);
    float3 V = imported_n * rsqrt(imp_len2);
    float rest_len2 = dot(rest_sum, rest_sum);
    if (!(rest_len2 > 1.0)) {
        out_n = B;
        return true;
    }
    float3 A = rest_sum * rsqrt(rest_len2);
    float C = dot(A, B);
    if (C < -0.9999) {
        out_n = B;
        return true;
    }
    float3 K = cross(A, B);
    float3 rotated = V * C + cross(K, V) + K * (dot(K, V) / (1.0 + C));
    float rot_len2 = dot(rotated, rotated);
    out_n = rot_len2 > 1e-12 ? rotated * rsqrt(rot_len2) : B;
    return true;
}

// Gram-Schmidt orthonormalizes the accumulated UV tangent against n, falling
// back to projecting the existing tangent or constructing an arbitrary basis.
void resolve_tangent_frame(float3 n, float3 acc_t, float acc_s, uint existing_tangent, out float3 out_t, out float out_sign) {
    float3 t_ortho = acc_t - n * dot(n, acc_t);
    if (dot(t_ortho, t_ortho) > 1e-6) {
        out_t = normalize(t_ortho);
        out_sign = acc_s < 0.0 ? -1.0 : 1.0;
        return;
    }
    float4 old_t = unpack_tangent(existing_tangent);
    float3 proj = old_t.xyz - n * dot(n, old_t.xyz);
    if (dot(proj, proj) > 1e-6) {
        out_t = normalize(proj);
        out_sign = old_t.w;
        return;
    }
    float3 b_tmp;
    make_basis(n, out_t, b_tmp);
    out_sign = 1.0;
}

#endif
