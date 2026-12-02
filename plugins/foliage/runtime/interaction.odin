package foliage

import "base:runtime"
import "core:math/linalg"
import "mirai:asset"
import "mirai:core"
import scene "mirai:engine/scene"
import "mirai:host"
import "mirai:std/base"
import mm "mirai:std/math"
import pcg "plugins:pcg/runtime"

// Spatial interaction index for Foliage instances: registers a neutral
// scene.Interaction_Provider so interactable foliage layers share the exact
// same focus/use/hold/prompt pipeline (scene.Interaction_State and
// scene.Interaction_Events) as scene.Interactable entities. A layer is
// interactable when its prefab root carries scene.Interactable, or when a
// game registers an explicit layer rule via foliage_interactable_set (e.g.
// for bare mesh layers or runtime overrides).

Foliage_Layer_Interactable :: struct {
    entity:core.Entity,      // the Foliage entity
    layer:u32,               // layer id in its Pcg_Source; 0 matches any layer without a specific override
    item:scene.Interactable,
}

Interaction_Entry :: struct {
    key:u64,                 // deterministic non-zero key emitted as Interaction_State/Event.instance
    id:u64,                  // pcg.Placed.id within its cell
    layer:u32,
    asset:base.Asset_Id,
    transform:mm.Transform,  // in the world
    item:scene.Interactable,
}

Interaction_Cell :: struct {
    coord:[2]i32,
    first,count:u32, // range in Interaction_Owner.entries
}

Interaction_Owner :: struct {
    entity:core.Entity,
    source:base.Asset_Id,
    epoch:u64,
    loads:u32,
    revision,wants:u32,
    count:int,
    overrides_revision:u64,
    transform:mm.Transform,
    inverse:mm.Transform,
    cell_size:f32,
    max_reach:f32,
    cells:[dynamic]Interaction_Cell, // sorted by coord_before
    entries:[dynamic]Interaction_Entry,
}

@(storage,shared)
Foliage_Interactions :: struct {
    owners:[dynamic]Interaction_Owner,
    overrides:[dynamic]Foliage_Layer_Interactable,
    overrides_revision:u64,
    structure:u64, // of host.Assets.structure when prefab Interactables were read
}

foliage_interactions_destroy :: proc(fi:^Foliage_Interactions) {
    for &owner in fi.owners {
        delete(owner.cells)
        delete(owner.entries)
    }
    delete(fi.owners)
    delete(fi.overrides)
    fi^={}
}

// Deterministic non-zero instance key for (coord, placed.id). Authored points
// already carry a source-unique id with AUTHORED_POINT_BIT set; generated
// points mix coord and id with AUTHORED_POINT_BIT cleared so different cells
// and authored/generated ids never collide.
foliage_interaction_key :: proc "contextless" (coord:[2]i32,id:u64) -> u64 {
    if pcg.point_authored(id) {return id}
    c:=u64(u32(coord.x))|u64(u32(coord.y))<<32
    k:=base.hash_mix(c,id)&~u64(pcg.AUTHORED_POINT_BIT)
    return k!=0?k:1
}

// Registers or updates an explicit Interactable rule for a layer of a Foliage
// entity (layer == 0 applies to all layers of that Foliage without a specific
// entry). Overrides any prefab root Interactable on that layer.
foliage_interactable_set :: proc(fi:^Foliage_Interactions,entity:core.Entity,layer:u32,item:scene.Interactable) {
    if fi==nil || entity==core.NONE {return}
    for &ov in fi.overrides {
        if ov.entity==entity && ov.layer==layer {
            if ov.item!=item {
                ov.item=item
                fi.overrides_revision+=1
            }
            return
        }
    }
    append(&fi.overrides,Foliage_Layer_Interactable{entity=entity,layer=layer,item=item})
    fi.overrides_revision+=1
}

// Removes an explicit Interactable override previously registered for (entity, layer).
foliage_interactable_remove :: proc(fi:^Foliage_Interactions,entity:core.Entity,layer:u32) {
    if fi==nil {return}
    for ov,i in fi.overrides {
        if ov.entity==entity && ov.layer==layer {
            unordered_remove(&fi.overrides,i)
            fi.overrides_revision+=1
            return
        }
    }
}

// Resolves a unified Interaction_State or Interaction_Event (target, instance)
// back to its Foliage_Found (Pcg_Instance, layer, asset, world transform).
// Returns false for entity targets (instance == 0) or instances no longer present.
foliage_interaction_find :: proc(fi:core.Ref(Foliage_Interactions),target:core.Entity,instance:u64) -> (found:Foliage_Found,ok:bool) {
    if fi.ptr==nil || target==core.NONE || instance==0 {return}
    for &owner in fi.owners {
        if owner.entity!=target {continue}
        for cell in owner.cells {
            for entry in owner.entries[cell.first:][:cell.count] {
                if entry.key!=instance {continue}
                return Foliage_Found{
                    plant={target,cell.coord,entry.id},
                    layer=entry.layer,
                    asset=entry.asset,
                    transform=entry.transform,
                },true
            }
        }
        return
    }
    return
}

@(private="file")
override_find :: proc "contextless" (overrides:[]Foliage_Layer_Interactable,entity:core.Entity,layer:u32) -> (item:scene.Interactable,found:bool) {
    wildcard:scene.Interactable
    has_wildcard:=false
    for ov in overrides {
        if ov.entity!=entity {continue}
        if ov.layer==layer {return ov.item,true}
        if ov.layer==0 {wildcard,has_wildcard=ov.item,true}
    }
    return wildcard,has_wildcard
}

@(private="file")
owner_cell_lower :: proc "contextless" (cells:[]Interaction_Cell,coord:[2]i32) -> int {
    low,high:=0,len(cells)
    for low<high {
        mid:=(low+high)/2
        if coord_before(cells[mid].coord,coord) {low=mid+1} else {high=mid}
    }
    return low
}

// Spatial provider callback invoked inside scene.interaction_step. Zero allocations.
foliage_interaction_query :: proc(
    w:core.World_Read,
    actor:core.Entity,
    body_position:[3]f32,
    visit:proc(user:rawptr,candidate:scene.Interaction_Candidate),
    user:rawptr,
) {
    fi:=core.world_storage_read_of(w,Foliage_Interactions).ptr
    if fi==nil || len(fi.owners)==0 {return}
    for &owner in fi.owners {
        if len(owner.cells)==0 || !(owner.max_reach>0) || !(owner.cell_size>0) {continue}
        low,high:=body_position-owner.max_reach,body_position+owner.max_reach
        local_low,local_high:=[3]f32{max(f32),max(f32),max(f32)},[3]f32{min(f32),min(f32),min(f32)}
        for corner in 0..<8 {
            p:=mm.transform_point(owner.inverse,{corner&1!=0?high.x:low.x,corner&2!=0?high.y:low.y,corner&4!=0?high.z:low.z})
            local_low,local_high=linalg.min(local_low,p),linalg.max(local_high,p)
        }
        reach:=pcg.POSITION_MAX
        if !(local_high.x>=-reach && local_low.x<=reach && local_high.z>=-reach && local_low.z<=reach) {continue}
        first,_:=pcg.cell_of(owner.cell_size,{max(local_low.x,-reach),max(local_low.z,-reach)})
        last,_:=pcg.cell_of(owner.cell_size,{min(local_high.x,reach),min(local_high.z,reach)})
        for z in first.y..=last.y {
            at:=owner_cell_lower(owner.cells[:],{first.x,z})
            for at<len(owner.cells) {
                cell:=owner.cells[at]
                if cell.coord.y!=z || cell.coord.x>last.x {break}
                for entry in owner.entries[cell.first:][:cell.count] {
                    if linalg.length2(entry.transform.position-body_position)>entry.item.reach*entry.item.reach {continue}
                    visit(user,scene.Interaction_Candidate{
                        entity=owner.entity,
                        instance=entry.key,
                        position=entry.transform.position,
                        item=entry.item,
                    })
                }
                at+=1
            }
        }
    }
}

// Keeps the spatial interaction index in sync with generated Foliage cells and
// registers foliage_interaction_query on scene.Interaction_Providers before
// interaction_step runs. Stable frames do no work and allocate nothing.
@(step="fixed",stage="apply",before="interaction_step",loops="game")
foliage_interactions_update :: proc(
    fi:^Foliage_Interactions,
    providers:^scene.Interaction_Providers,
    data:core.Ref(pcg.Pcg_Data),
    generated:core.Ref(pcg.Pcg_Generated),
    foliages:^core.Table(Foliage,.Read),
    graphs:^core.Table(pcg.Pcg_Graph,.Read),
    worlds:^core.Table(core.World_Transform,.Read),
    kept:^core.Table(scene.Far_Kept,.Read),
    assets:^host.Assets,
    allocator:runtime.Allocator,
) {
    if fi==nil {return}
    scene.interaction_provider_register(providers,{query=foliage_interaction_query})
    if data.ptr==nil || generated.ptr==nil {return}
    context.allocator=allocator
    if assets!=nil && fi.structure!=assets.structure {
        fi.structure=assets.structure
        for &owner in fi.owners {owner.loads=0}
    }
    for i:=len(fi.owners)-1;i>=0;i-=1 {
        owner:=&fi.owners[i]
        graph,graphed:=core.get(graphs,owner.entity)
        if core.has(foliages,owner.entity) && graphed && graph.source==owner.source && !(kept!=nil && core.has(kept,owner.entity)) {continue}
        delete(owner.cells)
        delete(owner.entries)
        unordered_remove(&fi.owners,i)
    }
    Layer_Rule :: struct {id:u32,item:scene.Interactable,active:bool}
    for row in 0..<core.count(foliages) {
        e:=core.entity_at(foliages,row)
        graph,graphed:=core.get(graphs,e)
        world,placed:=core.get(worlds,e)
        if !graphed || !placed || (kept!=nil && core.has(kept,e)) {continue}
        entry:=pcg.data_find(data.ptr,graph.source)
        gen:=pcg.generated_graph(generated.ptr,e)
        if entry==nil || gen==nil || len(entry.source.compiled)!=len(entry.source.layers) {continue}
        frame:=pcg.graph_frame(graph,world.transform)
        owner:^Interaction_Owner
        for &held in fi.owners {if held.entity==e {owner=&held;break}}
        if owner==nil {
            if _,err:=append(&fi.owners,Interaction_Owner{entity=e,source=graph.source});err!=nil {continue}
            owner=&fi.owners[len(fi.owners)-1]
        } else if owner.epoch==entry.epoch && owner.loads==entry.loads &&
            owner.revision==gen.revision && owner.wants==gen.wants &&
            owner.count==len(gen.cells) && owner.transform==frame &&
            owner.overrides_revision==fi.overrides_revision {
            continue
        }
        owner.source=graph.source
        owner.epoch,owner.loads=entry.epoch,entry.loads
        owner.revision,owner.wants,owner.count=gen.revision,gen.wants,len(gen.cells)
        owner.overrides_revision=fi.overrides_revision
        owner.transform=frame
        owner.cell_size=entry.source.info.cell_size
        clear(&owner.cells)
        clear(&owner.entries)
        owner.max_reach=0
        inverse,invertible:=mm.transform_inverse(frame)
        if !invertible {continue}
        owner.inverse=inverse
        s:=&entry.source
        rules:=make([]Layer_Rule,len(s.layers),context.temp_allocator)
        any_layer:=false
        for &l,i in s.layers {
            rule:=Layer_Rule{id=l.id}
            if item,overridden:=override_find(fi.overrides[:],e,l.id);overridden {
                rule.item,rule.active=item,item.enabled && item.reach>0
            } else if assets!=nil && l.asset!={} {
                if file,found:=asset.registry_find(&assets.registry,l.asset);found && file.kind==asset.KIND_SCENE {
                    if doc:=host.assets_scene(assets,l.asset);doc!=nil {
                        if item,has:=prefab_interactable(doc,&assets.types);has {
                            rule.item,rule.active=item,item.enabled && item.reach>0
                        }
                    }
                }
            }
            if rule.active {
                any_layer=true
                owner.max_reach=max(owner.max_reach,rule.item.reach)
            }
            rules[i]=rule
        }
        if !any_layer {continue}
        for &cell in gen.cells {
            if !cell.built || len(cell.placed)==0 {continue}
            first:=u32(len(owner.entries))
            for p in cell.placed {
                rule:Layer_Rule
                for r in rules {if r.id==p.layer {rule=r;break}}
                if !rule.active {continue}
                tr:=mm.Transform{mm.transform_point(frame,p.position),frame.rotation*p.rotation,p.scale*frame.scale}
                append(&owner.entries,Interaction_Entry{
                    key=foliage_interaction_key(cell.coord,p.id),
                    id=p.id,
                    layer=p.layer,
                    asset=p.asset,
                    transform=tr,
                    item=rule.item,
                })
            }
            if u32(len(owner.entries))>first {
                append(&owner.cells,Interaction_Cell{
                    coord=cell.coord,
                    first=first,
                    count=u32(len(owner.entries))-first,
                })
            }
        }
    }
}
