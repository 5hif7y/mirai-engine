package importer

import "core:math"
import "core:mem"
import "core:slice"
import "mirai:asset"
import "mirai:std/base"
import "mirai:std/geom"

// What the import of a mesh gives its asset besides level 0. A mesh has no
// levels of its own: its clusters are the DAG of level 0
// (asset.mesh_build_dag), whose cut takes each part of it as fine as its
// distance needs, static or skinned.
//
// Aggregate detail (leaves, cards, clumps of grass) is pruned instead
// (geom.islands_reduce). An island is a piece of a submesh that shares no
// position with the rest; a submesh is of islands when at least ISLANDS_MIN
// of its islands are small: leaves and cards, of at most
// ISLAND_MAX_TRIANGLES and 1/ISLAND_MAX_SHARE of its triangles. Clumps of
// hundreds of triangles are not: quadrics simplify them with less error than
// dropping them. The loose pieces of a skinned mesh (plates, rivets, buckles)
// are of islands only as cards: one that grows for those dropped stands out of
// a body, and may hang from another bone. The small islands of a submesh are split in classes by their
// radius, an octave each, so a few large ones (a liana, a panel) do not hold
// back the leaves, in a fixed order spread over the submesh; the rest of the
// submesh (a trunk, a body) is simplified as any other. In the DAG a group of
// islands is reduced.
//
// A card cut to the outline of its mask (cutout.odin) is one island whatever
// its outline holds, and its outlines are its rungs: the one level 0 draws,
// then the coarser ones of Mesh_Outlines. The survivors of a pruned class of
// outlines grow to the area all of them drew in level 0, the area of what
// their masks keep, so the crown of a tree stays as dense as it was at every
// level.

// A range of the indices of a mesh with the triangles of one material slot.
Submesh :: struct {
    first_index,index_count:u32,
    slot:u32, // row of slots
    bounds_min,bounds_max:[3]f32,
}

ISLAND_MAX_TRIANGLES :: 64 // a small island has at most this many triangles
ISLAND_MAX_SHARE :: 16     // and at most 1/16 of the triangles of its submesh
ISLANDS_MIN :: 16          // small islands a submesh of islands has at least
ISLAND_CLASSES :: 8        // octaves of radius the small islands of a submesh are split in; smaller ones join the last

// A mesh as its asset is built from: level 0 and what its DAG prunes.
Mesh_Levels :: struct {
    vertices: []asset.Vertex, // those of level 0 followed by those of the outlines of its islands
    indices:  []u32,               // of level 0
    skin:     []asset.Skin_Vertex, // empty, or one per vertex
    morphs:   []asset.Morph_Target,
    morph_deltas:[]asset.Morph_Delta,
    pruned:bool, // some submesh is of islands, which its DAG prunes
    rest:[]u32,  // the triangles of level 0 its DAG simplifies: all but those of islands; none, with no islands either: level 0 alone
    failed:bool, // there was not the memory for its islands: it is not to be built
    islands:asset.Mesh_Islands, // those its DAG prunes
}

@(private="file")
NONE :: max(u32)

// Level 0 as given and, with `simplify`, what its DAG is built from: the
// triangles it simplifies and the islands it prunes, their outlines after
// the vertices of level 0. indices are valid for vertices, and submeshes are
// ranges of indices: what asset.mesh_check asks. Everything returned is in
// `allocator`.
mesh_levels :: proc(vertices:[]asset.Vertex,indices:[]u32,skin:[]asset.Skin_Vertex,submeshes:[]Submesh,simplify:=true,allocator:=context.allocator,morphs:[]asset.Morph_Target=nil,morph_deltas:[]asset.Morph_Delta=nil,outlines:=Mesh_Outlines{}) -> (levels:Mesh_Levels) {
    out_vertices:=make([dynamic]asset.Vertex,0,len(vertices),allocator)
    out_indices:=make([dynamic]u32,0,len(indices),allocator)
    out_skin:=make([dynamic]asset.Skin_Vertex,0,len(skin),allocator)
    append(&out_vertices,..vertices)
    append(&out_indices,..indices)
    append(&out_skin,..skin)
    outlines:=outlines
    if len(outlines.rungs)!=len(outlines.cards)*(OUTLINE_RUNGS-1) || len(skin)>0 && len(outlines.skin)!=len(outlines.vertices) || len(morphs)>0 && len(outlines.morphs)!=len(morphs) {outlines={}}
    if simplify && len(indices)>0 && len(vertices)<1<<24 {
        levels_dag(vertices,out_indices[:],skin,submeshes,outlines,&out_vertices,&out_skin,&levels,allocator)
    } else {
        outlines={}
    }
    levels.vertices,levels.indices,levels.skin=out_vertices[:],out_indices[:],out_skin[:]
    if len(morphs)>0 {
        // The deltas of the outlines after those of level 0, as their vertices come after.
        targets,no_targets:=make([]asset.Morph_Target,len(morphs),allocator)
        merged,no_merged:=make([dynamic]asset.Morph_Delta,0,len(morph_deltas)+len(outlines.morph_deltas),allocator)
        if no_targets!=nil || no_merged!=nil {levels.failed=true;return}
        // Within its capacity.
        for target,t in morphs {
            targets[t]=target
            targets[t].first=u32(len(merged))
            append(&merged,..morph_deltas[target.first:][:target.count])
            if len(outlines.vertices)>0 {
                for delta in outlines.morph_deltas[outlines.morphs[t].first:][:outlines.morphs[t].count] {
                    moved:=delta
                    moved.vertex+=u32(len(vertices))
                    append(&merged,moved)
                }
            }
            targets[t].count=u32(len(merged))-targets[t].first
        }
        levels.morphs,levels.morph_deltas=targets,merged[:]
    }
    return
}

// The geometry of a mesh (asset.Mesh_Geometry) from its levels: the DAG of
// level 0 and its islands, or level 0 alone where it was not to be
// simplified. flags: the streams it keeps. False where the constructor fails.
levels_geometry :: proc(levels:Mesh_Levels,flags:asset.Mesh_Flags,out:^asset.Mesh_Geometry,allocator:=context.allocator) -> bool {
    source:=asset.Mesh_Source{vertices=levels.vertices,skin=levels.skin,morphs=levels.morphs,morph_deltas=levels.morph_deltas,flags=flags}
    if len(levels.rest)>0 || len(levels.islands.islands)>0 {return asset.mesh_build_dag(source,levels.rest,out,allocator,levels.islands)}
    return asset.mesh_build(source,levels.indices,out,allocator)
}

// The small islands of the submeshes of islands (see ISLAND_MAX_TRIANGLES),
// by class and, within each, by a hash of their first triangle: a fixed
// order whose prefixes spread over the submesh. Their rungs are their
// triangles of level 0 and, of a card, its coarser outlines (Mesh_Outlines,
// whose vertices come after those of level 0, from `offset`). island is the
// island of each triangle of level 0, NONE outside them. The triangles of
// each card are one small island, and a submesh with a card is of islands.
// False without memory.
@(private="file")
levels_islands :: proc(positions:[]geom.Vec3,indices:[]u32,submeshes:[]Submesh,outlines:Mesh_Outlines,offset:u32,skinned:bool,allocator:=context.allocator) -> (islands:asset.Mesh_Islands,island:[]u32,ok:bool) {
    cards:=outlines.cards
    card_of,no_cards:=make([]u32,len(indices)/3,context.temp_allocator)
    if no_cards!=nil {return}
    for &c in card_of {c=NONE}
    for card,at in cards {
        for t in card.first_triangle..<card.first_triangle+card.triangle_count {
            if int(t)<len(card_of) {card_of[t]=u32(at)}
        }
    }
    // Of each small island: where its triangles are in triangle_list, its card and its order.
    Found :: struct {first,count:u32,card:u32,order:u64,center:geom.Vec3,radius:f32,class:u32}
    found:=make([dynamic]Found,context.temp_allocator)
    triangle_list:=make([dynamic]u32,context.temp_allocator)
    no_island:mem.Allocator_Error
    if island,no_island=make([]u32,len(indices)/3,allocator);no_island!=nil {return}
    for &i in island {i=NONE}
    class_count:u32
    for submesh in submeshes {
        sub:=indices[submesh.first_index:][:submesh.index_count]
        first_triangle:=submesh.first_index/3
        sub_triangles:=u32(len(sub)/3)
        labels,no_labels:=make([]u32,sub_triangles,context.temp_allocator)
        if no_labels!=nil {return}
        count:=geom.mesh_components(positions,sub,labels)
        // A card is the island of its own label, after those of the components.
        given,no_given:=make([dynamic]u32,count,context.temp_allocator)
        if no_given!=nil {return}
        for &g in given {g=NONE}
        first_card:=u32(count)
        for t in 0..<sub_triangles {
            if card:=card_of[first_triangle+t];card!=NONE {first_card=min(first_card,card)}
        }
        for t in 0..<sub_triangles {
            card:=card_of[first_triangle+t]
            if card==NONE {continue}
            label:=u32(count)+card-first_card
            for int(label)>=len(given) {
                if _,error:=append(&given,NONE);error!=nil {return}
            }
            given[label]=card
            labels[t]=label
        }
        count=len(given)
        sizes,no_sizes:=make([]u32,count,context.temp_allocator)
        if no_sizes!=nil {return}
        for l in labels {if l!=NONE {sizes[l]+=1}}
        small,carded:=0,false
        for size,l in sizes {
            if size>0 && (given[l]!=NONE || island_small(size,sub_triangles)) {small+=1}
            carded||=given[l]!=NONE
        }
        island_first:=u32(len(found))
        if (small<ISLANDS_MIN || skinned) && !carded {continue}
        // The small islands in the order of their first triangle, and the triangles of each.
        number,no_number:=make([]u32,count,context.temp_allocator)
        starts,no_starts:=make([dynamic]u32,0,small+1,context.temp_allocator)
        if no_number!=nil || no_starts!=nil {return}
        for &n in number {n=NONE}
        append(&starts,0)
        for l,t in labels {
            if l==NONE || sizes[l]==0 || given[l]==NONE && !island_small(sizes[l],sub_triangles) || number[l]!=NONE {continue}
            number[l]=u32(len(found))-island_first
            order:=u64(first_triangle)+u64(t)
            _,no_found:=append(&found,Found{order=base.splitmix_next(&order),card=given[l]})
            _,no_start:=append(&starts,starts[len(starts)-1]+sizes[l])
            if no_found!=nil || no_start!=nil {return}
        }
        base_triangle:=u32(len(triangle_list))
        fill,no_fill:=make([]u32,len(starts)-1,context.temp_allocator)
        if no_fill!=nil || resize(&triangle_list,int(base_triangle+starts[len(starts)-1]))!=nil {return}
        for l,t in labels {
            if l==NONE || number[l]==NONE {continue}
            k:=number[l]
            triangle_list[base_triangle+starts[k]+fill[k]]=first_triangle+u32(t)
            fill[k]+=1
        }
        at:=found[island_first:]
        for &i,k in at {
            i.first,i.count=base_triangle+starts[k],starts[k+1]-starts[k]
            n:=0
            for triangle in triangle_list[i.first:][:i.count] {
                for corner in indices[triangle*3:][:3] {
                    i.center+=positions[corner]
                    n+=1
                }
            }
            i.center/=f32(n)
            for triangle in triangle_list[i.first:][:i.count] {
                for corner in indices[triangle*3:][:3] {i.radius=max(i.radius,vec_length(positions[corner]-i.center))}
            }
        }
        largest:f32
        for i in at {largest=max(largest,i.radius)}
        for &i in at {
            octave:=i.radius>0?int(math.log2(largest/i.radius)):ISLAND_CLASSES-1
            i.class=class_count+u32(clamp(octave,0,ISLAND_CLASSES-1))
        }
        class_count+=ISLAND_CLASSES
    }
    // By class, then by their hash, ties by their first triangle.
    slice.sort_by(found[:],proc(a,b:Found) -> bool {
        if a.class!=b.class {return a.class<b.class}
        if a.order!=b.order {return a.order<b.order}
        return a.first<b.first
    })
    out:=make([dynamic]geom.Cluster_Island,0,len(found),allocator)
    rungs:=make([dynamic]geom.Cluster_Island_Rung,0,len(found),allocator)
    rung_indices:=make([dynamic]u32,0,len(triangle_list)*3,allocator)
    for i,k in found {
        made:=geom.Cluster_Island{first_rung=u32(len(rungs)),class=i.class,center=i.center,radius=i.radius,order=i.order}
        first:=u32(len(rung_indices))
        for triangle in triangle_list[i.first:][:i.count] {
            island[triangle]=u32(k)
            if _,error:=append(&rung_indices,..indices[triangle*3:][:3]);error!=nil {return}
        }
        if _,error:=append(&rungs,geom.Cluster_Island_Rung{first,u32(len(rung_indices))-first,cards[i.card].error if i.card!=NONE else 0});error!=nil {return}
        if i.card!=NONE && len(outlines.rungs)==len(cards)*(OUTLINE_RUNGS-1) {
            for r in outlines.rungs[int(i.card)*(OUTLINE_RUNGS-1):][:OUTLINE_RUNGS-1] {
                first=u32(len(rung_indices))
                for index in outlines.indices[r.first_index:][:r.index_count] {
                    if _,error:=append(&rung_indices,offset+index);error!=nil {return}
                }
                if _,error:=append(&rungs,geom.Cluster_Island_Rung{first,r.index_count,r.error});error!=nil {return}
            }
        }
        made.rung_count=u32(len(rungs))-made.first_rung
        if _,error:=append(&out,made);error!=nil {return}
    }
    return {out[:],rungs[:],rung_indices[:]},island,true
}

@(private)
island_small :: #force_inline proc "contextless" (triangles,of:u32) -> bool {
    return triangles<=ISLAND_MAX_TRIANGLES && triangles*ISLAND_MAX_SHARE<=of
}

@(private="file")
vec_length :: #force_inline proc "contextless" (a:geom.Vec3) -> f32 {return math.sqrt(a.x*a.x+a.y*a.y+a.z*a.z)}

// Level 0 and its islands as a cluster DAG takes them: the triangles it
// simplifies, and the outlines of its cards after the vertices of level 0.
@(private="file")
levels_dag :: proc(vertices:[]asset.Vertex,indices:[]u32,skin:[]asset.Skin_Vertex,submeshes:[]Submesh,outlines:Mesh_Outlines,out_vertices:^[dynamic]asset.Vertex,out_skin:^[dynamic]asset.Skin_Vertex,levels:^Mesh_Levels,allocator:=context.allocator) {
    temp:=context.temp_allocator
    positions,no_positions:=make([]geom.Vec3,len(vertices),temp)
    if no_positions!=nil {levels.failed=true;return}
    for v,i in vertices {positions[i]=v.position}
    offset:=u32(len(vertices))
    islands,island_of,found:=levels_islands(positions,indices,submeshes,outlines,offset,len(skin)>0,allocator)
    if !found {levels.failed=true;return}
    rest:=indices
    if len(islands.islands)>0 {
        levels.pruned=true
        others,no_others:=make([dynamic]u32,0,len(indices),allocator)
        if no_others!=nil {levels.failed=true;return}
        for i,t in island_of {
            if i==NONE {append(&others,..indices[t*3:][:3])}
        }
        rest=others[:]
    }
    levels.rest=rest
    levels.islands=islands
    if len(outlines.vertices)>0 {
        if _,error:=append(out_vertices,..outlines.vertices);error!=nil {levels.failed=true}
        if len(skin)>0 {
            if _,error:=append(out_skin,..outlines.skin);error!=nil {levels.failed=true}
        }
    }
}
