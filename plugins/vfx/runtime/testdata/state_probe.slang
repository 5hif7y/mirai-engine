//! mirai vfx State_Probe
//! prepare
// Writes a counter into PARTICLE_STATES_AT on prepare and copies it to each
// spawned particle's rotation so tests can verify PARTICLE_FLAG_RESET zeroes
// PARTICLE_STATES_AT before prepare runs.
namespace State_Probe {
struct Parameters { uint stamp; };
struct Attributes { uint unused; };

void prepare(Mirai_Vfx_Context ctx, Parameters p) {
    uint prev = mirai_vfx_state_load(ctx, 0u);
    mirai_vfx_state_store(ctx, 0u, prev + 1u);
    mirai_vfx_state_store(ctx, 1u, p.stamp);
    mirai_vfx_state_store(ctx, 127u, prev + 100u);
}

void initialize(Mirai_Vfx_Context ctx, Parameters p, inout Mirai_Vfx_Particle particle, inout Attributes a) {
    particle.rotation = float(mirai_vfx_state_load(ctx, 0u));
}

void update(Mirai_Vfx_Context ctx, Parameters p, inout Mirai_Vfx_Particle particle, inout Attributes a) {}
void render(Mirai_Vfx_Context ctx, Parameters p, Mirai_Vfx_Particle particle, Attributes a, inout Mirai_Vfx_Visual visual) {}
}
