// The geometry of the scene, read here alone: the clusters of the meshes,
// their triangles and vertices, and where a skinned or deformed mesh is now
// (render/gpu_types.odin, asset/mesh.odin). The vertices and triangles of a
// cluster are read through the entry of its page, never from the mesh as a
// whole. The includer declares the pools before it: vertex_words
// (SLOT_VERTICES), indices (SLOT_INDICES, the u32 pool) and meshes
// (SLOT_MESHES).
#ifndef MIRAI_GEOMETRY_SLANG
#define MIRAI_GEOMETRY_SLANG
#include "posed.slang"

// CLUSTER_DRAW_VERTICES: the vertices a draw gives a cluster, the corners of
// as many triangles as one has. A primitive a ray meets is the cluster among
// those of its mesh, then the triangle of the cluster in the low
// PRIMITIVE_TRIANGLE_BITS bits.

Cluster cluster_at(uint word) {
    Cluster c;
    c.position = int3(asint(indices[word]), asint(indices[word + 1u]), asint(indices[word + 2u]));
    c.vertex_first = indices[word + 3u];
    c.uv = int2(asint(indices[word + 4u]), asint(indices[word + 5u]));
    c.uv1 = int2(asint(indices[word + 6u]), asint(indices[word + 7u]));
    c.triangle_first = indices[word + 8u];
    c.counts = indices[word + 9u];
    c.size_xy = indices[word + 10u];
    c.size_z_cone = indices[word + 11u];
    c.lod = asfloat(uint4(indices[word + 12u], indices[word + 13u], indices[word + 14u], indices[word + 15u]));
    c.error = asfloat(indices[word + 16u]);
    c.parent = asfloat(uint4(indices[word + 17u], indices[word + 18u], indices[word + 19u], indices[word + 20u]));
    c.parent_error = asfloat(indices[word + 21u]);
    c.page = indices[word + 22u];
    c.child_page = indices[word + 23u];
    return c;
}
// A cluster of a mesh by its place among those of the mesh.
uint mesh_cluster_word(Mesh mesh, uint ordinal) { return mesh.cluster_word + ordinal * CLUSTER_WORDS; }
Cluster mesh_cluster(Mesh mesh, uint ordinal) { return cluster_at(mesh_cluster_word(mesh, ordinal)); }
uint cluster_vertex_count(Cluster c) { return (c.counts & 0xffu) + 1u; }
uint cluster_triangle_count(Cluster c) { return (c.counts >> 8u) & 0xffu; }
uint cluster_slot(Cluster c) { return (c.counts >> 16u) & 0x1fu; }

// A level of a mesh (asset.Mesh_Level): its first cluster, how many, then past
// their triangles the least error of its clusters and the greatest of what replaces them.
uint2 mesh_level_clusters(Mesh mesh, uint level) { return uint2(indices[mesh.level_word + level * LEVEL_WORDS], indices[mesh.level_word + level * LEVEL_WORDS + 1u]); }
float2 mesh_level_errors(Mesh mesh, uint level) { return asfloat(uint2(indices[mesh.level_word + level * LEVEL_WORDS + 3u], indices[mesh.level_word + level * LEVEL_WORDS + 4u])); }

// A page of a mesh (render.Gpu_Mesh_Page): where its block is in the vertex
// pool, and the first vertex, the vertices and the first word of triangles
// of the mesh it holds.
struct Mesh_Page {
    uint base;
    uint first_vertex;
    uint vertex_count;
    uint first_triangle;
};
Mesh_Page page_at(Mesh mesh, uint page) {
    uint word = mesh.page_word + page * PAGE_ENTRY_WORDS;
    Mesh_Page p;
    p.base = indices[word];
    p.first_vertex = indices[word + 1u];
    p.vertex_count = indices[word + 2u];
    p.first_triangle = indices[word + 3u];
    return p;
}
// Whether the block of a page is in the vertex pool. The root of a mesh
// always is; a page of a streamed mesh (MESH_FLAG_STREAMED) out of it only
// while it has a slot.
bool page_resident(Mesh mesh, uint page) { return indices[mesh.page_word + page * PAGE_ENTRY_WORDS] != INVALID; }
// Whether a cluster can be read: what reads a mesh without the cut
// (cull_clusters, cut.slang) leaves out those whose page is not there.
bool cluster_resident(Mesh mesh, Cluster c) { return page_resident(mesh, c.page); }
// Where each stream of the block of a page starts in the vertex pool, as
// asset.mesh_page_layout lays it out: its vertices (VERTEX_HALVES halves of
// 16 bits each, one after another to a whole word) at its base, then uv1,
// colors, surfaces and islands (two words each) of the streams the mesh has,
// a vertex each, then the words of its triangles.
struct Page_Layout {
    uint uv1s;
    uint colors;
    uint surfaces;
    uint islands;
    uint triangles;
};
Page_Layout page_layout(Mesh mesh, Mesh_Page p) {
    Page_Layout l;
    l.uv1s = p.base + (p.vertex_count * VERTEX_HALVES + 1u) / 2u;
    l.colors = l.uv1s + ((mesh.flags & MESH_FLAG_UV1) != 0u ? p.vertex_count : 0u);
    l.surfaces = l.colors + ((mesh.flags & MESH_FLAG_COLORS) != 0u ? p.vertex_count : 0u);
    l.islands = l.surfaces + ((mesh.flags & MESH_FLAG_SURFACE) != 0u ? p.vertex_count * 2u : 0u);
    l.triangles = l.islands + ((mesh.flags & MESH_FLAG_ISLANDS) != 0u ? p.vertex_count * 2u : 0u);
    return l;
}

// The page of a mesh that holds a vertex of it, by the index of the vertex
// in the mesh: the last whose first vertex is not past it.
uint mesh_vertex_page(Mesh mesh, uint vertex) {
    uint low = 0u, high = mesh.page_count;
    while (high - low > 1u) {
        uint middle = (low + high) / 2u;
        if (indices[mesh.page_word + middle * PAGE_ENTRY_WORDS + 1u] <= vertex) low = middle;
        else high = middle;
    }
    return low;
}
// The color of a vertex of a mesh by its index in the mesh, for what walks
// the vertices without their clusters: white for a mesh without colors.
float4 mesh_vertex_color(Mesh mesh, uint vertex) {
    if ((mesh.flags & MESH_FLAG_COLORS) == 0u) return float4(1.0);
    Mesh_Page p = page_at(mesh, mesh_vertex_page(mesh, vertex));
    return unpack_rgba8(vertex_words[page_layout(mesh, p).colors + vertex - p.first_vertex]);
}

// The color of a vertex of an instance by its index in its mesh: of the
// colors the instance was given, else the one its mesh has.
float4 instance_vertex_color(Instance inst, uint vertex, float4 color) {
    return vertex < inst.color_count ? unpack_rgba8(vertex_words[inst.colors + vertex]) : color;
}

// Where the streams of a cluster start in the vertex pool: its first vertex
// in each, of its vertices in halves of words (block_vertex) and of the
// others in words, and its first word of triangles.
struct Cluster_Block {
    uint vertices;
    uint uv1s;
    uint colors;
    uint surfaces;
    uint islands;
    uint triangles;
};
// Of a page entry at a word of the index pool.
Mesh_Page page_at_word(uint word) {
    Mesh_Page p;
    p.base = indices[word];
    p.first_vertex = indices[word + 1u];
    p.vertex_count = indices[word + 2u];
    p.first_triangle = indices[word + 3u];
    return p;
}
uint cluster_page_word(Mesh mesh, Cluster c) { return mesh.page_word + c.page * PAGE_ENTRY_WORDS; }
Cluster_Block page_block(Mesh mesh, Cluster c, Mesh_Page p) {
    Page_Layout l = page_layout(mesh, p);
    uint local = c.vertex_first - p.first_vertex;
    Cluster_Block b;
    b.vertices = p.base * 2u + local * VERTEX_HALVES;
    b.uv1s = l.uv1s + local;
    b.colors = l.colors + local;
    b.surfaces = l.surfaces + local * 2u;
    b.islands = l.islands + local * 2u;
    b.triangles = l.triangles + c.triangle_first - p.first_triangle;
    return b;
}
Cluster_Block cluster_block(Mesh mesh, Cluster c) { return page_block(mesh, c, page_at_word(cluster_page_word(mesh, c))); }

// The vertex of its cluster a corner of a cluster names: corner 3t + k is
// corner k of triangle t.
uint block_corner(Cluster_Block b, uint corner) {
    return (vertex_words[b.triangles + corner / 4u] >> ((corner & 3u) * 8u)) & 0xffu;
}
uint3 block_triangle(Cluster_Block b, uint t) {
    return uint3(block_corner(b, t * 3u), block_corner(b, t * 3u + 1u), block_corner(b, t * 3u + 2u));
}
uint cluster_corner(Mesh mesh, Cluster c, uint corner) { return block_corner(cluster_block(mesh, c), corner); }
uint3 cluster_triangle(Mesh mesh, Cluster c, uint t) { return block_triangle(cluster_block(mesh, c), t); }

// A live pose of a mesh (render.Gpu_Pose), stored in the index pool at Instance.pose_slot.
struct Pose_Slot {
    uint posed_word;
    uint previous_word;
    uint part_word;
    uint part_layers;
    uint bounds_word;
    uint vertices_posed;
    uint first_vertex;
    uint first_cluster;
    uint flags;
    float lod_reach;
    uint bvh_root;
    uint triangle_offset;
};
Pose_Slot pose_at(uint slot) {
    Pose_Slot p;
    p.posed_word = indices[slot];
    p.previous_word = indices[slot + 1u];
    p.part_word = indices[slot + 2u];
    p.part_layers = indices[slot + 3u];
    p.bounds_word = indices[slot + 4u];
    p.vertices_posed = indices[slot + 5u];
    p.first_vertex = indices[slot + 6u];
    p.first_cluster = indices[slot + 7u];
    p.flags = indices[slot + 8u];
    p.lod_reach = asfloat(indices[slot + 9u]);
    p.bvh_root = indices[slot + 10u];
    p.triangle_offset = indices[slot + 11u];
    return p;
}
uint pose_first_level(Pose_Slot p) { return p.flags >> POSE_LEVEL_SHIFT; }
// Whether a pose holds the vertices of a cluster: one that starts at a coarser
// level or stays at level 0 holds some of those of its mesh alone, and the
// others are where they rest.
bool pose_holds(Pose_Slot p, Cluster c) {
    return p.posed_word != INVALID && c.vertex_first >= p.first_vertex && (c.vertex_first - p.first_vertex) < p.vertices_posed;
}

// The box and the cone of the normals of cluster k of a pose as posed now;
// false where the pose has none for it.
struct Posed_Bounds { float3 low; float3 high; bool cone; float3 axis; float cutoff; };
bool posed_bounds(Pose_Slot pose, uint k, out Posed_Bounds b) {
    b.low = float3(0.0);
    b.high = float3(0.0);
    b.cone = false;
    b.axis = float3(0.0, 0.0, 1.0);
    b.cutoff = 1.0;
    if (pose.bounds_word == INVALID || k < pose.first_cluster) return false;
    uint at = pose.bounds_word + (k - pose.first_cluster) * POSED_BOUNDS_WORDS;
    uint flags = vertex_words[at + 3u];
    if ((flags & POSED_BOUNDS_BOX) == 0u) return false;
    b.low = asfloat(uint3(vertex_words[at], vertex_words[at + 1u], vertex_words[at + 2u]));
    b.high = asfloat(uint3(vertex_words[at + 4u], vertex_words[at + 5u], vertex_words[at + 6u]));
    b.cone = (flags & POSED_BOUNDS_CONE) != 0u;
    b.cutoff = float(int(flags << 16u) >> 24) / 127.0;
    uint axis = vertex_words[at + 7u];
    b.axis = oct_decode(max(float2(float(int(axis << 24u) >> 24), float(int(axis << 16u) >> 24)) / 127.0, float2(-1.0)));
    return true;
}
// The material word of the slot of a cluster: the row of the table, and its source slot << 24.
uint cluster_material(Mesh mesh, Cluster c) { return indices[mesh.slot_word + cluster_slot(c)]; }

// The box of a cluster in the space of its mesh, from its grid.
void cluster_box(Mesh mesh, Cluster c, out float3 low, out float3 high) {
    low = float3(c.position) * mesh.position_step;
    high = float3(c.position + int3(int(c.size_xy & 0xffffu), int(c.size_xy >> 16u), int(c.size_z_cone & 0xffffu))) * mesh.position_step;
}

// A vertex of a mesh as shading reads it, in the space of the mesh.
struct Mesh_Point {
    float3 position;
    float3 normal;  // unit
    float4 tangent; // xyz along u, w the sign of its bitangent, sign * cross(normal, tangent)
    float2 uv;
    float2 uv1;
    float4 color;
    // A far mesh says its surface at each vertex (asset.Surface_Vertex):
    // roughness and metallic in x, MESH_SURFACE_SET with them, and the
    // emission in y; 0 for the others, whose material says it.
    uint2 surface;
};
#define MESH_SURFACE_SET (1u << 31u)

// A vertex of a cluster (asset.Cluster_Vertex) as words: x | y << 16,
// z | u << 16, v | the low half of its frame << 16, and the high half of its
// frame in bits 0-15 (and what follows it above).
uint4 block_vertex(Cluster_Block b, uint local) {
    uint first = b.vertices + local * VERTEX_HALVES;
    uint at = first >> 1u;
    uint4 w = uint4(vertex_words[at], vertex_words[at + 1u], vertex_words[at + 2u], vertex_words[at + 3u]);
    if ((first & 1u) != 0u) w = uint4((w.x >> 16u) | (w.y << 16u), (w.y >> 16u) | (w.z << 16u), (w.z >> 16u) | (w.w << 16u), w.w >> 16u);
    return w;
}
// Its normal and tangent (unpack_frame_normal, unpack_frame_tangent).
uint vertex_frame(uint4 w) { return (w.z >> 16u) | (w.w << 16u); }

// Each part of a vertex alone, from the two words that hold it: its steps
// of the grid of places, of the grid of uvs, and its frame.
uint3 block_position_steps(Cluster_Block b, uint local) {
    uint first = b.vertices + local * VERTEX_HALVES;
    uint at = first >> 1u;
    uint xy = vertex_words[at], zu = vertex_words[at + 1u];
    if ((first & 1u) != 0u) return uint3(xy >> 16u, zu & 0xffffu, zu >> 16u);
    return uint3(xy & 0xffffu, xy >> 16u, zu & 0xffffu);
}
uint2 block_uv_steps(Cluster_Block b, uint local) {
    uint first = b.vertices + local * VERTEX_HALVES;
    uint at = first >> 1u;
    uint vf = vertex_words[at + 2u];
    if ((first & 1u) != 0u) return uint2(vf & 0xffffu, vf >> 16u);
    return uint2(vertex_words[at + 1u] >> 16u, vf & 0xffffu);
}
uint block_frame(Cluster_Block b, uint local) {
    uint first = b.vertices + local * VERTEX_HALVES;
    uint at = first >> 1u;
    uint high = vertex_words[at + 3u];
    if ((first & 1u) != 0u) return high;
    return (vertex_words[at + 2u] >> 16u) | (high << 16u);
}

// The place of a vertex of a cluster at rest, on the grid of its mesh.
float3 block_rest_position(Mesh mesh, Cluster c, Cluster_Block b, uint local) {
    return float3(c.position + int3(block_position_steps(b, local))) * mesh.position_step;
}
float3 cluster_rest_position(Mesh mesh, Cluster c, uint local) { return block_rest_position(mesh, c, cluster_block(mesh, c), local); }

// How far a vertex of an island (asset.Island_Vertex) has moved from where
// it is at rest, `along` of the way from its cluster to its group: a
// survivor grows to its size in the next level, its area linearly; one its
// group drops shrinks to nothing in a band of ISLAND_FADE_BAND of the ranks
// of those dropped, the last first (Cook et al. 2007). Nothing for a mesh
// without islands or where along is 0.
float3 block_island_offset(Mesh mesh, Cluster c, Cluster_Block b, uint local, float along) {
    if ((mesh.flags & MESH_FLAG_ISLANDS) == 0u || along <= 0.0) return float3(0.0);
    uint xy = vertex_words[b.islands + local * 2u], z_fate = vertex_words[b.islands + local * 2u + 1u];
    uint fate = z_fate >> 16u;
    float scale;
    if ((fate & ISLAND_DROPPED) != 0u) {
        float rank = float(fate & (ISLAND_DROPPED - 1u)) / 32768.0;
        float band = 1.0 + ISLAND_FADE_BAND - along * (1.0 + 2.0 * ISLAND_FADE_BAND);
        scale = sqrt(saturate((band + ISLAND_FADE_BAND - rank) / (2.0 * ISLAND_FADE_BAND)));
    } else {
        float grown = float(fate) / ISLAND_SCALE_ONE;
        scale = sqrt(max(1.0 + (grown * grown - 1.0) * along, 0.0));
    }
    if (scale == 1.0) return float3(0.0);
    float3 center = float3(c.position + int3(int(xy & 0xffffu), int(xy >> 16u), int(z_fate & 0xffffu))) * mesh.position_step;
    return (block_rest_position(mesh, c, b, local) - center) * (scale - 1.0);
}
float3 island_offset(Mesh mesh, Cluster c, uint local, float along) {
    if ((mesh.flags & MESH_FLAG_ISLANDS) == 0u || along <= 0.0) return float3(0.0);
    return block_island_offset(mesh, c, cluster_block(mesh, c), local, along);
}

// The uv of a set (0 or 1) of a vertex of a cluster, alone: what a mask map
// reads. A mesh without a second set gives the first.
float2 block_uv_at(Mesh mesh, Cluster c, Cluster_Block b, uint local, uint set) {
    if (set == 1u && (mesh.flags & MESH_FLAG_UV1) != 0u) {
        uint w = vertex_words[b.uv1s + local];
        return float2(c.uv1 + int2(int(w & 0xffffu), int(w >> 16u))) * mesh.uv1_step;
    }
    return float2(c.uv + int2(block_uv_steps(b, local))) * mesh.uv_step;
}

// The tangent of a vertex of a cluster (Mesh_Point.tangent), alone: what a
// stage that needs it only for some materials reads where it does.
float4 block_tangent_at(Mesh mesh, Cluster c, Cluster_Block b, uint local, uint posed_word, uint first_vertex = 0u) {
    if (posed_word != INVALID) return unpack_tangent(posed_load(posed_word, c.vertex_first + local - first_vertex).tangent);
    return unpack_frame_tangent(block_frame(b, local));
}
// A vertex of a cluster: posed at posed_word (relative to first_vertex), or at rest with INVALID.
Mesh_Point block_point_at(Mesh mesh, Cluster c, Cluster_Block b, uint local, uint posed_word, uint first_vertex = 0u) {
    uint4 w = block_vertex(b, local);
    Mesh_Point p;
    p.uv = float2(c.uv + int2(int(w.y >> 16u), int(w.z & 0xffffu))) * mesh.uv_step;
    p.uv1 = p.uv;
    if ((mesh.flags & MESH_FLAG_UV1) != 0u) {
        uint w = vertex_words[b.uv1s + local];
        p.uv1 = float2(c.uv1 + int2(int(w & 0xffffu), int(w >> 16u))) * mesh.uv1_step;
    }
    p.color = (mesh.flags & MESH_FLAG_COLORS) != 0u ? unpack_rgba8(vertex_words[b.colors + local]) : float4(1.0);
    p.surface = uint2(0u, 0u);
    if ((mesh.flags & MESH_FLAG_SURFACE) != 0u) {
        uint at_surface = b.surfaces + local * 2u;
        p.surface = uint2(vertex_words[at_surface] | MESH_SURFACE_SET, vertex_words[at_surface + 1u]);
    }
    if (posed_word != INVALID) {
        Posed_Vertex posed = posed_load(posed_word, c.vertex_first + local - first_vertex);
        p.position = posed.position;
        p.normal = unpack_normal(posed.normal);
    } else {
        p.position = float3(c.position + int3(int(w.x & 0xffffu), int(w.x >> 16u), int(w.y & 0xffffu))) * mesh.position_step;
        p.normal = unpack_frame_normal(vertex_frame(w));
    }
    p.tangent = posed_word != INVALID ? block_tangent_at(mesh, c, b, local, posed_word, first_vertex) : unpack_frame_tangent(vertex_frame(w));
    return p;
}
Mesh_Point cluster_point_at(Mesh mesh, Cluster c, uint local, uint posed_word, uint first_vertex = 0u) { return block_point_at(mesh, c, cluster_block(mesh, c), local, posed_word, first_vertex); }
// A vertex of a cluster at rest.
Mesh_Point cluster_point(Mesh mesh, Cluster c, uint local) { return cluster_point_at(mesh, c, local, INVALID, 0u); }
// Where it was in the frame before: a mesh that is not posed does not move.
float3 cluster_position_previous(Mesh mesh, Cluster c, uint local, uint previous_word, uint first_vertex = 0u) {
    return previous_word != INVALID ? posed_position(previous_word, c.vertex_first + local - first_vertex) : cluster_rest_position(mesh, c, local);
}
float3 block_position_previous(Mesh mesh, Cluster c, Cluster_Block b, uint local, uint previous_word, uint first_vertex = 0u) {
    return previous_word != INVALID ? posed_position(previous_word, c.vertex_first + local - first_vertex) : block_rest_position(mesh, c, b, local);
}

// The cluster of a mesh and the triangle of it a primitive a ray met names.
uint primitive_cluster(uint primitive) { return primitive >> PRIMITIVE_TRIANGLE_BITS; }
uint primitive_triangle(uint primitive) { return primitive & ((1u << PRIMITIVE_TRIANGLE_BITS) - 1u); }

// A triangle of the mesh of an instance where it is now: its corners, with
// the colors of the instance, and the material word of its slot.
struct Mesh_Triangle {
    Mesh_Point a;
    Mesh_Point b;
    Mesh_Point c;
    uint material;
};
Mesh_Triangle mesh_triangle(Instance inst, Mesh mesh, uint primitive) {
    Cluster c = mesh_cluster(mesh, primitive_cluster(primitive));
    Cluster_Block block = cluster_block(mesh, c);
    uint3 corners = block_triangle(block, primitive_triangle(primitive));
    uint posed_word = INVALID;
    uint first_vertex = 0u;
    if (inst.pose_slot != INVALID) {
        Pose_Slot p = pose_at(inst.pose_slot);
        posed_word = p.posed_word;
        first_vertex = p.first_vertex;
    }
    Mesh_Triangle t;
    t.a = block_point_at(mesh, c, block, corners.x, posed_word, first_vertex);
    t.b = block_point_at(mesh, c, block, corners.y, posed_word, first_vertex);
    t.c = block_point_at(mesh, c, block, corners.z, posed_word, first_vertex);
    t.a.color = instance_vertex_color(inst, c.vertex_first + corners.x, t.a.color);
    t.b.color = instance_vertex_color(inst, c.vertex_first + corners.y, t.b.color);
    t.c.color = instance_vertex_color(inst, c.vertex_first + corners.z, t.c.color);
    t.material = cluster_material(mesh, c);
    return t;
}
// Its corners alone, and the material word, at pose_slot (INVALID: at rest).
void mesh_triangle_positions_posed(Mesh mesh, uint pose_slot, uint primitive, out float3 a, out float3 b, out float3 d, out uint material) {
    Cluster c = mesh_cluster(mesh, primitive_cluster(primitive));
    Cluster_Block block = cluster_block(mesh, c);
    uint3 corners = block_triangle(block, primitive_triangle(primitive));
    uint posed_word = INVALID;
    uint first_vertex = 0u;
    if (pose_slot != INVALID) {
        Pose_Slot p = pose_at(pose_slot);
        if (pose_holds(p, c)) {
            posed_word = p.posed_word;
            first_vertex = p.first_vertex;
        }
    }
    if (posed_word != INVALID) {
        a = posed_position(posed_word, c.vertex_first + corners.x - first_vertex);
        b = posed_position(posed_word, c.vertex_first + corners.y - first_vertex);
        d = posed_position(posed_word, c.vertex_first + corners.z - first_vertex);
    } else {
        a = block_rest_position(mesh, c, block, corners.x);
        b = block_rest_position(mesh, c, block, corners.y);
        d = block_rest_position(mesh, c, block, corners.z);
    }
    material = cluster_material(mesh, c);
}
void mesh_triangle_positions(Instance inst, Mesh mesh, uint primitive, out float3 a, out float3 b, out float3 d, out uint material) {
    mesh_triangle_positions_posed(mesh, inst.pose_slot, primitive, a, b, d, material);
}
// The material word of the triangle a primitive names, without its corners.
uint mesh_primitive_material(Mesh mesh, uint primitive) {
    return cluster_material(mesh, mesh_cluster(mesh, primitive_cluster(primitive)));
}
#endif
