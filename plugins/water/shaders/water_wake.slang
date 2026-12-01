//! mirai vfx Water_Wake
//! resource water_wakes grid
//! resource wakes channel
//! stage ripple over water_wakes
//! parameter speed {"default":1.5,"min":0,"max":8}
//! parameter damping {"default":0.6,"min":0,"max":8}
//! parameter foam_fade {"default":0.35,"min":0,"max":8}
//! parameter foam_width {"default":1.5,"min":1,"max":4}
// The wakes of what moves across the water, on the cells of the grid
// water_wakes, flat along y, that follows the view (water.WAKE_GRID). Its
// layer 0, which a Particle_World_Texture hands to Water_Surface:
//
//   x  metres the surface stands over its rest
//   y  what x was the step before
//   z  foam, 0 to 1
//
// Each step the heights run out as the waves of a membrane at speed metres a
// second, losing damping of themselves a second; each wake of the channel
// wakes sinks the surface along the way its body swept since the step before
// (water.wake_of: values.x metres, values.y foam), which the waves carry away
// as the ripples of its wake, and leaves its foam over foam_width of its
// radius. The foam fades by foam_fade a second.
namespace Water_Wake {
struct Parameters {
    float speed;      // m/s the ripples run
    float damping;    // of their height, a second
    float foam_fade;  // of the foam, a second
    float foam_width; // of the foam of a wake, in radii of its way
};
struct Attributes { float unused; };

static const float WAKE_HEIGHT_MAX = 2.0; // metres the field keeps either way: waves that pile up stay finite
// The explicit step of the membrane on four neighbours holds while speed·dt/cell stays under 1/√2; under
// this it also keeps the ripples round.
static const float WAKE_COURANT_MAX = 0.5;

void initialize(Mirai_Vfx_Context ctx, Parameters p, inout Mirai_Vfx_Particle particle, inout Attributes a) {}

// How far a point is from the segment from a to b.
float segment_distance(float2 u, float2 a, float2 b) {
    float2 ua = u - a, ba = b - a;
    float h = saturate(dot(ua, ba) / max(dot(ba, ba), 1e-12));
    return length(ua - ba * h);
}

void ripple(Mirai_Vfx_Cell cell, Parameters p) {
    float dt = cell.ctx.delta_time;
    Mirai_Vfx_Grid g = mirai_vfx_grid(cell.ctx, water_wakes);
    float4 here = mirai_vfx_grid_load(cell.ctx, water_wakes, cell.index, 0u);
    float around = 0.0;
    for (uint side = 0u; side < 4u; side++) {
        int3 step = side < 2u ? int3(side == 0u ? 1 : -1, 0, 0) : int3(0, 0, side == 2u ? 1 : -1);
        around += mirai_vfx_grid_load(cell.ctx, water_wakes, cell.index + step, 0u).x;
    }
    float c = min(p.speed * dt / max(g.cell_size, 1e-4), WAKE_COURANT_MAX);
    float height = (2.0 * here.x - here.y + c * c * (around - 4.0 * here.x)) * exp(-p.damping * dt);
    float foam = here.z * exp(-p.foam_fade * dt);
    uint count = mirai_vfx_channel_count(cell.ctx, wakes);
    for (uint i = 0u; i < count; i++) {
        Mirai_Vfx_Birth b = mirai_vfx_channel_birth(cell.ctx, wakes, i);
        float radius = max(b.size, 1e-3);
        float2 now = b.position.xz, before = now - b.velocity.xz * dt;
        // How far the cell is from the way of the wake, in radii: 1 at its edge.
        float reach = segment_distance(cell.position.xz, before, now) / radius;
        float inside = 1.0 - smoothstep(0.0, 1.0, reach);
        if (inside > 0.0) height = min(height, -max(b.values.x, 0.0) * inside);
        foam = max(foam, saturate(b.values.y) * (1.0 - smoothstep(0.5, max(p.foam_width, 0.5 + 1e-3), reach)));
    }
    mirai_vfx_grid_store(cell, 0u, float4(clamp(height, -WAKE_HEIGHT_MAX, WAKE_HEIGHT_MAX), here.x, saturate(foam), 0.0));
}

void update(Mirai_Vfx_Context ctx, Parameters p, inout Mirai_Vfx_Particle particle, inout Attributes a) {}

void render(Mirai_Vfx_Context ctx, Parameters p, Mirai_Vfx_Particle particle, Attributes a, inout Mirai_Vfx_Visual visual) {}
}
