#include "native.slang"
// Each indirect draw covers a mesh level and one run of the emitter’s draw list.
#include "gbuffer_vertex.slang"
#include "particle_programs.slang"
struct Params_Block { uint emitter; uint program; uint choice; uint pad1; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);

[shader("vertex")]
Gbuffer_Vertex main(uint vertex_id : SV_VulkanVertexID, uint instance_id : SV_VulkanInstanceID) {
    Gbuffer_Vertex output = (Gbuffer_Vertex)0;

    Mesh mesh = meshes[particle_emitters[params.emitter].mesh_handles[params.choice]];
    Cluster c;
    Mesh_Point v;
    if (!particle_mesh_point(mesh, vertex_id, c, v)) {
        output.position = float4(2.0, 2.0, 2.0, 1.0);
        return output;
    }
    uint material = particle_emitters[params.emitter].mesh.w;
    if (material == 0u) material = cluster_material(mesh, c) & 0xffffffu;
    Material row = material_row(material);
    if (material_apart(row) || (params.program != INVALID && row.program_id != params.program)) {
        output.position = float4(2.0, 2.0, 2.0, 1.0);
        return output;
    }
    Particle p;
    Particle_Look look;
    float3x3 rotation;
    Particle launch;
    if (!particle_mesh_vertex(params.emitter, instance_id, p, look, rotation, launch)) {
        output.position = float4(2.0, 2.0, 2.0, 1.0);
        return output;
    }
    bool turned = particle_look_turned(look);
    float3 scale = particle_look_scale(params.emitter, look);
    float3 shape = v.position * look.size * scale;
    float3 world = particle_world(params.emitter, p.position) + particle_mesh_vector(params.emitter, rotation, shape, turned);
    if ((frame.flags & FRAME_FLAG_MOTION) != 0u) {
        uint slot = params.emitter;
        uint flags = particle_emitters[slot].range.w;
        float dt = (flags & PARTICLE_FLAG_PAUSED) != 0u ? 0.0 : particle_frame_step().x;
        float3 previous = p.position - p.velocity * dt;
        float3x3 previous_rotation = rotation;
        float3 previous_shape = shape;
        if ((flags & FLAG_STATELESS) != 0u && dt > 0.0) {
            Particle prior = particle_at_age(slot, launch, max(p.age - dt, 0.0));
            previous = prior.position;
            previous_rotation = particle_mesh_rotation(slot, prior, particle_birth_pose(slot, 1.0));
            previous_shape = v.position * particle_look(slot, prior).size * scale;
        }
        float4 before[3] = particle_emitters[slot].previous;
        if ((flags & PARTICLE_FLAG_LOCAL) != 0u) previous = transform_point(before, previous);
        float3 prev_world = previous + particle_mesh_vector_by(slot, before, previous_rotation, previous_shape, turned);
        gbuffer_vertex_place(output, world, prev_world);
    } else {
        gbuffer_vertex_place_now(output, world);
    }
    output.out_normal = particle_mesh_normal(params.emitter, rotation, v.normal, scale, turned);
    output.out_tangent = float4(particle_unit(particle_mesh_vector(params.emitter, rotation, v.tangent.xyz * scale, turned), v.tangent.xyz), v.tangent.w);
    output.out_color = material_vertex_tint(row, v.color.rgb) * look.color.rgb;
    output.out_vertex_color = v.color;
    output.out_emission = float3(0.0);
    output.out_flags = 0u;
    output.out_material = material;
    output.out_instance = INVALID;
    output.out_uv = v.uv;
    output.out_uv1 = v.uv1;
    return output;
}
