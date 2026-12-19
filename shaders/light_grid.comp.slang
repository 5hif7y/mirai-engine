#include "native.slang"
//! variant fill MIRAI_LIGHT_GRID_FILL=1
//! variant weights MIRAI_LIGHT_GRID_WEIGHTS=1
// Count and reserve the rows of each wave, then fill the lists. Only dense
// cells draw from an alias table (Vose). The weights pass initializes the
// allocation cursor after the records of the lights. With params.words, each
// cell also lists the lights that cast no shadows that may reach some point
// of its box, with any normal (light_cells.slang), into out_lists: counted
// and placed with the rows, written with the entries.
#define LIGHT_LISTS_WRITTEN
#include "scene.slang"
#include "lighting.slang"
#include "light_weight.slang"
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

// origin: the corner of the first cell; cell: metres a side; size: cells
// along each axis, x first; cells: all of them; lights: all of them, whose
// records come before the entries; grow: 1 for a cell to take the lights
// that reach it grown by half a cell to each side; rows: of the buffer;
// words: of out_lists the lists may take, 0 for none.
struct Params_Block { float3 origin; float cell; uint3 size; uint cells; uint lights; uint grow; uint rows; uint words; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
// A row for each cell, the row of its first entry, how many there are in its
// table, how many after them it lists apart and what those of its table could
// give it together; the records of the lights;
// then the entries: a light, the entry of its cell, from the first, a draw
// goes to when this one does not keep it, the chance that it keeps it and the
// chance of drawing its light in the cell. Up to LIGHT_GRID_APART lights the
// edge of whose cone or plane crosses the cell go apart, after the table, with
// what they could give the cell in .w: the table is that of the cell without
// them, and a point their light does not reach draws from it as if they were
// not there (direct_grid.slang).
// In .y of the cursor, the words of out_lists placed after the cells; after
// it a row of what the lists hold (Light_List_Stats of render/light_lists.odin):
// the cells with one, their entries, the cells that walk and the longest.
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<uint4> light_grid : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
// The lists of the lights that cast no shadows of the cells (light_lists.slang).
[[vk::binding(SLOT_PASS1, 0)]] [[vk::image_format("r32ui")]] RWTexture2D<uint> out_lists : register(MIRAI_REGISTER(u, SLOT_PASS1), space0);
#include "light_cells.slang"

uint light_cursor() { return params.cells + LIGHT_WEIGHT_ROWS * params.lights; }

// The list that starts at word `first` of out_lists, which writes none past `end`.
struct Grid_Out : ILight_List_Out {
    uint first;
    uint end;
    void put(uint word, uint value) {
        if (first + word < end) out_lists[light_grid_texel(first + word)] = value;
    }
}

// The word of out_lists that names where the list of a cell starts.
uint grid_header(uint cell) { return LIGHT_GRID_LIST_HEADERS + cell; }

// The list of the lights that cast no shadows of the cell whose lowest corner
// is low, loose by a little past its sides: a point on the border of two
// cells is in either.
bool grid_cell_list<O : ILight_List_Out>(O list, float3 low, out uint count) {
    float loose = params.cell * 1e-3;
    cell.low = low - loose;
    cell.high = low + params.cell + loose;
    cell.normal_low = float3(-1.0);
    cell.normal_high = float3(1.0);
    cell.middle = 0.5 * (cell.low + cell.high);
    cell.radius = 0.5 * length(cell.high - cell.low);
    return cell_list(list, false, count);
}

#if defined(MIRAI_LIGHT_GRID_WEIGHTS)
[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 dispatch_id : SV_DispatchThreadID) {
    uint light = dispatch_id.x;
    if (light >= params.lights) return;
    if (light == 0u) {
        light_grid[light_cursor()] = uint4(light_cursor() + 2u, 0u, 0u, 0u);
        light_grid[light_cursor() + 1u] = uint4(0u);
        if (params.words != 0u) {
            out_lists[light_grid_texel(LIGHT_GRID_LIST_EMPTY)] = 0u;
            out_lists[light_grid_texel(LIGHT_GRID_LIST_WALK)] = LIGHT_LIST_WALK;
        }
    }
    uint4 center, shape;
    light_weight_rows(lights[light], center, shape);
    light_grid[params.cells + LIGHT_WEIGHT_ROWS * light] = center;
    light_grid[params.cells + LIGHT_WEIGHT_ROWS * light + 1u] = shape;
}
#else
// With params.grow, a cell takes the lights that reach it grown by half a
// cell to each side, so that a point near the border of its cell finds there
// the lights that reach it from beyond.

// What a light could give the cell whose lowest corner is low: its power by
// the window of its range at the nearest point of the grown cell, over the
// square of the distance to its center; none when no point of the grown cell
// is in its range, in the cone of a spot or on the side a rectangle lights,
// or for a light turned off (scene_light_off).
float light_grid_weight(Light l, float3 low, out bool edged) {
    edged = false;
    if (!(l.color_intensity.w > 0.0)) return 0.0;
    float3 center = l.position_range.xyz;
    float range = l.position_range.w;
    float grown = params.grow != 0u ? 0.5 * params.cell : 0.0;
    float near = length(clamp(center, low - grown, low + params.cell + grown) - center);
    if (near >= range) return 0.0;
    float half_side = 0.5 * params.cell + grown;
    float3 to = low + 0.5 * params.cell - center;
    float distance = length(to);
    bool rect = l.direction_cone.w < 0.5 * (LIGHT_POINT + LIGHT_RECT);
    float extent = rect ? length(l.size.yz) : l.size.x + l.size.y;
    float corner = half_side * 1.7320508;
    if (rect) {
        float3 facing = l.direction_cone.xyz;
        float ahead = dot(to, facing);
        float spread = half_side * (abs(facing.x) + abs(facing.y) + abs(facing.z));
        if (ahead + spread <= 0.0) return 0.0;
        edged = ahead - spread <= 0.0;
    } else if (l.direction_cone.w > 0.5 * LIGHT_POINT) {
        // Within the cone a spot lights the cell as a point; the edge fades from
        // where it stops shining whole out (light_contribution).
        edged = true;
        if (distance > corner + extent) {
            float off = acos(clamp(dot(to / distance, l.direction_cone.xyz), -1.0, 1.0));
            float across = asin(min((corner + extent) / distance, 1.0));
            float edge = acos(clamp(l.direction_cone.w, -1.0, 1.0));
            if (off - across >= edge) return 0.0;
            edged = off + across > edge * (float(asuint(l.size.z) >> 24u) / 255.0);
        }
    }
    return max(luminance(l.color_intensity.rgb) * l.color_intensity.w * light_window(near, range) / max(distance * distance, corner * corner + extent * extent), 1e-30);
}

// The lights whose range reaches the grown cell whose lowest corner is low, down the
// tree of the lights, and what those of its table could give it together; with
// room, those of the table written from row `first`, each with its weight, and
// the `apart` of them it lists apart from the last row of the room back.
uint light_grid_walk(float3 low, uint first, uint room, out float total, out uint apart) {
    total = 0.0;
    apart = 0u;
    uint count = 0u;
    if (frame.light_nodes == 0u) return 0u;
    float grown = params.grow != 0u ? 0.5 * params.cell : 0.0;
    float3 grown_low = low - grown, grown_high = low + params.cell + grown;
    // The shadow tree is in preorder. A rejected subtree of n leaves
    // occupies exactly 2*n-1 consecutive nodes (shadowed_lights_reach).
    uint end = frame.shadowless_lights != 0u ? frame.shadowless_lights : frame.light_nodes;
    [loop]
    for (uint at = 0u; at < end; ) {
        Light_Node node = light_nodes[at];
        float3 away = clamp(node.center_radius.xyz, grown_low, grown_high) - node.center_radius.xyz;
        if (dot(away, away) >= node.power_reach.w * node.power_reach.w) {
            at += 2u * max(node.flags >> LIGHT_NODE_COUNT_SHIFT, 1u) - 1u;
            continue;
        }
        at++;
        if ((node.flags & LIGHT_NODE_LEAF) != 0u) {
            bool edged;
            float weight = light_grid_weight(lights[node.child], low, edged);
            if (weight > 0.0 && edged && apart < LIGHT_GRID_APART) {
                if (room > 0u) light_grid[first + room - 1u - apart] = uint4(node.child, 0u, 0u, asuint(weight));
                apart++;
            } else if (weight > 0.0) {
                if (count < room) light_grid[first + count] = uint4(node.child, count, 0u, asuint(weight));
                total += weight;
                count++;
            }
        }
    }
    return count + apart;
}

#ifdef MIRAI_LIGHT_GRID_FILL
// The first entry from `from` on whose draws exceed one, of the n from `first`; n for none.
uint light_grid_large(uint first, uint n, uint from) {
    for (uint i = from; i < n; i++) {
        if (asfloat(light_grid[first + i].z) >= 1.0) return i;
    }
    return n;
}
#endif

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 dispatch_id : SV_DispatchThreadID) {
    uint cell = dispatch_id.x;
    if (cell >= params.cells) return;
    uint3 place = uint3(cell % params.size.x, (cell / params.size.x) % params.size.y, cell / (params.size.x * params.size.y));
    float3 low = params.origin + float3(place) * params.cell;
    float total;
#ifdef MIRAI_LIGHT_GRID_FILL
    if (params.words != 0u) {
        uint start = out_lists[light_grid_texel(grid_header(cell))];
        if (start >= grid_header(params.cells)) {
            Grid_Out list;
            list.first = start;
            list.end = params.words;
            uint listed;
            grid_cell_list(list, low, listed);
        }
    }
    uint4 row = light_grid[cell];
    if (row.y == 0u) return;
    uint first = row.x;
    // A cell whose entries would go past the rows the CPU counted lists none.
    if (first > params.rows || row.y > params.rows - first) {
        light_grid[cell] = uint4(first, 0u, 0u, 0u);
        return;
    }
    uint apart;
    uint n = min(light_grid_walk(low, first, row.y, total, apart), row.y) - apart;
    light_grid[cell] = uint4(first, n, apart, asuint(total));
    if (n + apart <= DIRECT_FEW) return;
    // In .z the draws of each entry out of n, to be shared by the alias
    // table; in .w the chance of drawing its light.
    for (uint i = 0u; i < n; i++) {
        uint4 entry = light_grid[first + i];
        float weight = asfloat(entry.w);
        light_grid[first + i] = uint4(entry.x, i, asuint(weight * float(n) / total), asuint(weight / total));
    }
    // An entry with less than one draw keeps that much and hands the rest to
    // one with more, which may then have less than one: it is the next to
    // hand out. An entry is done when it names another.
    uint scan = 0u;
    uint large = light_grid_large(first, n, 0u);
    uint handed = INVALID;
    [loop]
    while (true) {
        uint small = n;
        if (handed != INVALID) {
            small = handed;
            handed = INVALID;
        } else {
            for (; scan < n; scan++) {
                uint4 entry = light_grid[first + scan];
                if (asfloat(entry.z) < 1.0 && entry.y == scan) {
                    small = scan;
                    scan++;
                    break;
                }
            }
        }
        if (small >= n || large >= n) break;
        float keep = asfloat(light_grid[first + small].z);
        light_grid[first + small].y = large;
        float left = asfloat(light_grid[first + large].z) + keep - 1.0;
        light_grid[first + large].z = asuint(left);
        if (left < 1.0) {
            handed = large;
            large = light_grid_large(first, n, large + 1u);
        }
    }
    // What none was handed to keeps all of its draws.
    for (uint i = 0u; i < n; i++) {
        if (light_grid[first + i].y == i) light_grid[first + i].z = asuint(1.0);
    }
#else
    uint apart;
    uint count = light_grid_walk(low, 0u, 0u, total, apart);
    uint rows = WaveActiveSum(count);
    uint base = 0u;
    if (WaveIsFirstLane() && rows != 0u) InterlockedAdd(light_grid[light_cursor()].x, rows, base);
    light_grid[cell] = uint4(WaveReadLaneFirst(base) + WavePrefixSum(count), count, 0u, 0u);
    if (params.words == 0u) return;
    // A list of n entries takes n + 1 words; one that does not fit what a
    // list holds, or the words left, walks.
    Light_List_Count counted;
    uint listed;
    bool fits = grid_cell_list(counted, low, listed);
    uint words = fits && listed > 0u ? listed + 1u : 0u;
    uint placed = WaveActiveSum(words);
    uint at = 0u;
    if (WaveIsFirstLane() && placed != 0u) InterlockedAdd(light_grid[light_cursor()].y, placed, at);
    uint first = grid_header(params.cells) + WaveReadLaneFirst(at) + WavePrefixSum(words);
    bool walks = !fits || words != 0u && first + words > params.words;
    uint start = walks ? LIGHT_GRID_LIST_WALK : words == 0u ? LIGHT_GRID_LIST_EMPTY : first;
    out_lists[light_grid_texel(grid_header(cell))] = start;
    uint4 held = WaveActiveSum(uint4(walks || words != 0u ? 1u : 0u, walks ? 0u : listed, walks ? 1u : 0u, 0u));
    uint longest = WaveActiveMax(walks ? 0u : listed);
    if (WaveIsFirstLane()) {
        uint stats = light_cursor() + 1u;
        InterlockedAdd(light_grid[stats].x, held.x);
        InterlockedAdd(light_grid[stats].y, held.y);
        InterlockedAdd(light_grid[stats].z, held.z);
        InterlockedMax(light_grid[stats].w, longest);
    }
#endif
}
#endif
