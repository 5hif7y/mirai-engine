package upgrade

import "core:hash"
import "core:mem"
import vmem "core:mem/virtual"
import "mirai:asset"

// A mesh of version 14 had levels of two kinds: a DAG, or with Levels whole
// meshes a view drew one of, which was what a skinned mesh with levels held.
// Version 15 has the DAG alone, and no flag for it: a mesh of Levels keeps
// its level 0, with its skin and its targets, and takes the DAG made of it.

@(private) Mesh_Flag_14 :: enum u8 {Skinned,Has_Colors,Has_Uv1,Levels,Closed,Has_Surface,Has_Islands}
@(private="file") Mesh_Flags_14 :: struct {flags:bit_set[Mesh_Flag_14;u32]}

@(private)
mesh_14 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    table,found:=asset.document_table(doc,"mesh")
    if !found {return .Corrupt}
    old:=make([dynamic]Mesh_Flags_14,doc.allocator)
    defer delete(old)
    asset.document_rows(doc,c.types,"mesh",&old) or_return
    if len(old)!=1 {return .Corrupt}
    // By the names of its flags: those after Levels take the bits before theirs.
    asset.document_column_convert(doc,c.types,table,0,asset.Mesh_Info) or_return
    if .Levels not_in old[0].flags {return .None}
    return mesh_14_levels(doc,c)
}

// Puts a table of one column in place of the one of its name.
@(private="file")
table_replace :: proc(doc:^asset.Document,types:^asset.Types,name:string,values:[]$T,flags:=asset.Table_Flags{},alignment:=0) -> asset.Error {
    if table,found:=asset.document_table(doc,name);found {asset.document_table_remove(doc,table)}
    _,error:=asset.document_put(doc,types,name,values,flags,alignment)
    return error
}

// Leaves the first count rows of a table that has them.
@(private="file")
table_shrink :: proc(doc:^asset.Document,name:string,count:int) -> asset.Error {
    table,found:=asset.document_table(doc,name)
    if !found || doc.tables[table].rows<count {return .Corrupt}
    return asset.document_resize(doc,table,count)
}

@(private="file")
mesh_14_levels :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    arena:vmem.Arena
    defer vmem.arena_destroy(&arena)
    scratch:=vmem.arena_allocator(&arena)
    context.temp_allocator=scratch

    // Level 0 comes first in everything: its clusters, its pages and the
    // vertices of both. Cut to it the document is a mesh the build reads.
    info:=make([dynamic]asset.Mesh_Info,scratch)
    levels:=make([dynamic]asset.Mesh_Level,scratch)
    pages:=make([dynamic]asset.Mesh_Page,scratch)
    asset.document_rows(doc,c.types,"mesh",&info) or_return
    asset.document_rows(doc,c.types,"levels",&levels) or_return
    asset.document_rows(doc,c.types,"pages",&pages) or_return
    if len(info)!=1 || len(levels)==0 || levels[0].first_cluster!=0 || .Has_Islands in info[0].flags {return .Corrupt}
    page_count:=0
    vertex_count:u64
    for page in pages {
        if page.level!=0 {break}
        page_count+=1
        vertex_count+=u64(page.vertex_count)
    }
    if vertex_count>u64(max(u32)) {return .Corrupt}
    table_shrink(doc,"clusters",int(levels[0].cluster_count)) or_return
    table_shrink(doc,"levels",1) or_return
    table_shrink(doc,"pages",page_count) or_return
    if _,skinned:=asset.document_table(doc,"vertices");skinned {table_shrink(doc,"vertices",int(vertex_count)) or_return}
    info[0].vertex_count,info[0].cluster_count,info[0].triangle_count=u32(vertex_count),levels[0].cluster_count,levels[0].triangle_count
    info[0].root_page=0
    table_replace(doc,c.types,"mesh",info[:],{.Single}) or_return
    if _,morphed:=asset.document_table(doc,"morphs");morphed {
        morphs:=make([dynamic]asset.Morph_Target,scratch)
        moved:=make([dynamic]asset.Morph_Cluster_Delta,scratch)
        asset.document_rows(doc,c.types,"morphs",&morphs) or_return
        asset.document_rows(doc,c.types,"morph_deltas",&moved) or_return
        kept,no_kept:=make([dynamic]asset.Morph_Cluster_Delta,0,len(moved),scratch)
        if no_kept!=nil {return .Out_Of_Memory}
        for &target in morphs {
            if u64(target.first)+u64(target.count)>u64(len(moved)) {return .Corrupt}
            first:=u32(len(kept))
            for delta in moved[target.first:][:target.count] {
                if u64(delta.vertex)<vertex_count {append(&kept,delta)}
            }
            target.first,target.count=first,u32(len(kept))-first
        }
        table_replace(doc,c.types,"morphs",morphs[:]) or_return
        table_replace(doc,c.types,"morph_deltas",kept[:],{.Bulk},asset.MESH_BULK_ALIGNMENT) or_return
    }
    doc.kind_version=asset.MESH_VERSION
    file,written:=asset.document_bytes(doc,scratch)
    doc.kind_version=14
    if written!=.None {return written}
    a:asset.Asset
    asset.asset_open(&a,file,scratch) or_return
    defer asset.asset_close(&a)
    view:=asset.mesh_view(&a,c.types) or_return
    if !asset.mesh_check_indices(view) {return .Corrupt}

    decoded:=make([dynamic]asset.Vertex,scratch)
    indices:=make([dynamic]u32,scratch)
    if !asset.mesh_level_decode(view.geometry,0,&decoded,&indices) {return .Out_Of_Memory}
    // What its targets do to each vertex, as one number.
    morphed,no_morphed:=make([]u64,len(decoded),scratch)
    if no_morphed!=nil {return .Out_Of_Memory}
    for target,t in view.morphs {
        for delta in view.morph_deltas[target.first:][:target.count] {
            part:=struct {target:u32,position,normal:[3]i16,tangent:u32}{u32(t),delta.position,delta.normal,delta.tangent}
            morphed[delta.vertex]=hash.fnv64a(mem.ptr_to_bytes(&part),morphed[delta.vertex])
        }
    }
    // A vertex its clusters share decodes alike in each of them, with its
    // skin and what its targets do to it: it is one again, as the DAG is made of.
    Weld :: struct {vertex:asset.Vertex,skin:asset.Skin_Vertex,surface:asset.Surface_Vertex,morphed:u64}
    welded:=make(map[Weld]u32,scratch)
    remap,no_remap:=make([]u32,len(decoded),scratch)
    vertices,no_vertices:=make([dynamic]asset.Vertex,0,len(decoded),scratch)
    skin,no_skin:=make([dynamic]asset.Skin_Vertex,0,len(view.skin),scratch)
    surfaces,no_surfaces:=make([dynamic]asset.Surface_Vertex,0,len(view.surfaces),scratch)
    if no_remap!=nil || no_vertices!=nil || no_skin!=nil || no_surfaces!=nil {return .Out_Of_Memory}
    for vertex,at in decoded {
        key:=Weld{vertex=vertex,morphed=morphed[at]}
        if len(view.skin)>0 {key.skin=view.skin[at]}
        if len(view.surfaces)>0 {key.surface=view.surfaces[at]}
        if found,seen:=welded[key];seen {
            remap[at]=found
            continue
        }
        remap[at]=u32(len(vertices))
        welded[key]=remap[at]
        append(&vertices,vertex)
        if len(view.skin)>0 {append(&skin,key.skin)}
        if len(view.surfaces)>0 {append(&surfaces,key.surface)}
    }
    for &index in indices {index=remap[index]}
    targets,no_targets:=make([]asset.Morph_Target,len(view.morphs),scratch)
    deltas,no_deltas:=make([dynamic]asset.Morph_Delta,0,len(view.morph_deltas),scratch)
    given,no_given:=make([]u32,len(vertices),scratch) // the target that last moved each vertex, from 1
    if no_targets!=nil || no_deltas!=nil || no_given!=nil {return .Out_Of_Memory}
    for target,t in view.morphs {
        targets[t]=target
        targets[t].first=u32(len(deltas))
        for delta in view.morph_deltas[target.first:][:target.count] {
            vertex:=remap[delta.vertex]
            if given[vertex]==u32(t)+1 {continue}
            given[vertex]=u32(t)+1
            whole:=asset.morph_decode(delta,view.morph_step)
            whole.vertex=vertex
            append(&deltas,whole)
        }
        targets[t].count=u32(len(deltas))-targets[t].first
    }

    source:=asset.Mesh_Source{
        vertices=vertices[:],skin=skin[:],surfaces=surfaces[:],morphs=targets,morph_deltas=deltas[:],
        flags=view.flags&{.Has_Colors,.Has_Uv1},
    }
    desc:=asset.Mesh_Desc{
        id=doc.id,owner=doc.owner,slots=view.slots,joints=view.joints,skeleton=view.info.skeleton,
        colliders=view.colliders,collision_points=view.collision_points,collision_indices=view.collision_indices,
        piece_points=view.piece_points,piece_sizes=view.piece_sizes,source=view.source,
    }
    if !asset.mesh_build_dag(source,indices[:],&desc.geometry,scratch) {return .Invalid}
    rebuilt:asset.Document
    asset.mesh_document(&rebuilt,c.types,desc,doc.allocator) or_return
    rebuilt.kind_version=14 // what the step read: who ran it counts it
    rebuilt.flags+=doc.flags
    asset.document_destroy(doc)
    doc^=rebuilt
    return .None
}
