// The cells of the lists of the lights that cast no shadows
// (light_lists.slang). The list includes the nodes the walks of the tree
// visit for any point and any normal in the cell.
#ifndef MIRAI_LIGHT_CELLS_SLANG
#define MIRAI_LIGHT_CELLS_SLANG
#include "light_lists.slang"
#if LIGHT_LIST_ROUGH + LIGHT_LIST_FINE >= LIGHT_LIST_WORDS
#error a list holds its count and the nodes of both walks
#endif

// Where a list goes: word 0 its count, then its entries.
interface ILight_List_Out {
    void put(uint word, uint value);
}
// A list that is only counted.
struct Light_List_Count : ILight_List_Out {
    void put(uint word, uint value) {}
}

// The box of points the list serves and the sphere around it.
struct Cell {
    float3 low;
    float3 high;
    float3 middle;
    float radius;
};
static Cell cell;

// Distance to the node center and bounds on the fraction of light aimed
// at the cell (node_aims). Every cell admits every normal, including one
// facing the light, one grazing it and one facing away.
struct Span {
    float near;
    float far;
    float rise;
    float most;
    float least;
};

Span cell_span(Light_Node node) {
    Span span = (Span)0;
    float3 center = node.center_radius.xyz;
    span.near = length(clamp(center, cell.low, cell.high) - center);
    if (span.near >= node.power_reach.w) return span;
    float3 farthest = max(abs(center - cell.low), abs(center - cell.high));
    span.far = length(farthest);
    span.rise = farthest.x + farthest.y + farthest.z;
    span.most = 1.0;
    span.least = 1.0;
    float inner = min(node_inner(node), node.cone.w);
    if (node.cone.w < PI - 1e-3 || inner < PI - 1e-2) {
        float3 away = cell.middle - center;
        float distance = length(away);
        float radius = node.center_radius.w;
        span.least = 0.0;
        if (distance - cell.radius > radius) {
            // From the node, the cell spans `around` to each side of its middle,
            // and from the cell the sphere of the node at most `sphere`.
            float theta = acos(clamp(dot(node.cone.xyz, away / distance), -1.0, 1.0));
            float around = asin(min(cell.radius / distance, 1.0));
            float sphere = asin(min(radius / (distance - cell.radius), 1.0));
            float falloff = node_falloff(node);
            if (node.cone.w < PI - 1e-3) span.most = node_aim_past(max(theta - around - node.cone.w - sphere, 0.0), falloff);
            span.least = node_aim_past(max(theta + around + sphere + node.cone.w - 2.0 * inner, 0.0), falloff);
        }
    }
    return span;
}

// Whether a node may reach some point of the cell (node_reaches).
bool span_reaches(Light_Node node, Span span) {
    return span.near < node.power_reach.w && span.rise > -node.center_radius.w && span.most > 0.0;
}

// The most the window of a group bends at a point of the cell (node_bend).
float span_bend(Light_Node node, Span span) {
    return light_window(span.near - node.center_radius.w, node.range_high) - light_window(span.far + node.center_radius.w, node.range_low);
}

// The most a group may err at a point of the cell (the doubt of group_contribution).
float span_doubt(Light_Node node, Span span) {
    float unaimed = luminance(node.power_reach.rgb) * sphere_irradiance(1.0, span.near, node.spread);
    float spread = node.spread / max(span.near, 1e-6);
    float deviation = node.spread * 0.57735027;
    float window = 0.5 * (node_window(node, span.near - deviation) + node_window(node, span.near + deviation));
    return unaimed * span.most * ((3.0 * spread * spread + 1.0) * window + 0.5 * span_bend(node, span)) + unaimed * (span.most - span.least) * window;
}

// What a group is to every point of a cell: it stands for its lights, it
// opens whole, or neither is sure.
#define GROUP_STANDS 0u
#define GROUP_MAY_OPEN 1u
#define GROUP_OPENS 2u

// For the estimate (estimate_node).
uint rough_group(Light_Node node, Span span) {
    float radius = node.center_radius.w;
    if (radius >= ESTIMATE_OPENED * span.far) return GROUP_OPENS;
    if (radius <= ESTIMATE_GROUPED * span.near && span_bend(node, span) <= ESTIMATE_GROUPED) return GROUP_STANDS;
    return GROUP_MAY_OPEN;
}
// The estimate has a lower bound of zero for unrestricted normals.
// Use the same floor as the per-point walk (local_node).
uint fine_group(Light_Node node, Span span) {
    float radius = node.center_radius.w;
    if (radius >= GROUP_INSIDE * span.far) return GROUP_OPENS;
    if (radius <= GROUP_NEAR * span.near && span_doubt(node, span) <= LIGHTS_GROUPED * 1e-8) return GROUP_STANDS;
    return GROUP_MAY_OPEN;
}

// What the thread keeps of a walk of the tree over its cell: the nodes it
// lists, in the order of the tree, each the node from LIGHT_ENTRY_NODE and its
// field; and of each group it is under, its second child and how many listed
// groups that may open lie over that.
static uint walk_entries[LIGHT_LIST_FINE];
static uint walk_count;
static uint walk_pending[LIGHT_TREE_DEPTH];
static uint walk_under[LIGHT_TREE_DEPTH];

// Lists what the walk of the estimate, or with `fine` that of the light,
// visits for the points of the cell: a group before what lies under it, its
// first child and what lies under that before its second. False when they
// are more than `room` or the walk would visit more than LIGHT_WALK_MAX
// nodes, so no cell lists a walk that would cut short at a point of it.
bool cell_walk(bool fine, uint room) {
    walk_count = 0u;
    uint depth = 0u;
    uint at = frame.shadowless_lights;
    uint under = 0u;
    uint visits = 1u;
    [loop]
    while (true) {
        Light_Node node = light_nodes[at];
        Span span = cell_span(node);
        if (span_reaches(node, span)) {
            bool leaf = (node.flags & LIGHT_NODE_LEAF) != 0u;
            uint group = leaf || !light_node_opens(node, at) ? GROUP_STANDS : fine ? fine_group(node, span) : rough_group(node, span);
            if (group != GROUP_OPENS) {
                if (walk_count >= room) return false;
                walk_entries[walk_count] = (at << LIGHT_ENTRY_NODE) | LIGHT_ENTRY_IN | (group == GROUP_STANDS ? LIGHT_ENTRY_STANDS : 0u) | under;
                walk_count++;
            }
            if (group != GROUP_STANDS) {
                if (visits + 2u > LIGHT_WALK_MAX) return false;
                visits += 2u;
                if (group == GROUP_MAY_OPEN) under++;
                if (under >= LIGHT_LIST_DEPTH || depth >= LIGHT_TREE_DEPTH) return false;
                walk_pending[depth] = node.child;
                walk_under[depth] = under;
                depth++;
                at++;
                continue;
            }
        }
        if (depth == 0u) break;
        depth--;
        at = walk_pending[depth];
        under = walk_under[depth];
    }
    return true;
}

// The rough walk of the cell, kept while the fine one lies in walk_entries.
static uint walk_rough[LIGHT_LIST_ROUGH];
static uint walk_rough_count;

// Walks the tree over the cell for both walks of its list (cell_list_put).
// False when it would list more than a list holds: each of its points walks.
bool cell_list_walk() {
    walk_count = 0u;
    walk_rough_count = 0u;
    if (frame.shadowless_lights == 0u) return true;
    if (!cell_walk(false, LIGHT_LIST_ROUGH)) return false;
    walk_rough_count = walk_count;
    for (uint i = 0u; i < walk_rough_count; i++) walk_rough[i] = walk_entries[i];
    return cell_walk(true, LIGHT_LIST_FINE);
}

// Writes the list of the last cell_list_walk that fit: how many entries,
// then both walks in one list, in the order of the tree, a node once.
uint cell_list_put<O : ILight_List_Out>(O list) {
    uint count = 0u, i = 0u, j = 0u;
    [loop]
    while (i < walk_rough_count || j < walk_count) {
        uint a = i < walk_rough_count ? walk_rough[i] >> LIGHT_ENTRY_NODE : INVALID;
        uint b = j < walk_count ? walk_entries[j] >> LIGHT_ENTRY_NODE : INVALID;
        uint entry = min(a, b) << LIGHT_ENTRY_NODE;
        if (a <= b) {
            entry |= (walk_rough[i] & ((1u << LIGHT_ENTRY_ROUGH) - 1u)) << LIGHT_ENTRY_ROUGH;
            i++;
        }
        if (b <= a) {
            entry |= walk_entries[j] & ((1u << LIGHT_ENTRY_ROUGH) - 1u);
            j++;
        }
        count++;
        list.put(count, entry);
    }
    list.put(0u, count);
    return count;
}
#endif
