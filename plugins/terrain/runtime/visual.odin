package terrain

import "mirai:core"
import "mirai:host"
import camera "mirai:engine/camera"
import render "mirai:engine/render"
import scene "mirai:engine/scene"
import phys "plugins:physics/runtime"
import "mirai:std/base"

// Only a displayed game owns this cut. Its jobs read a copy-on-write view
// of the source, never the simulation's page directory or edit scratch.
@(storage,life="world_host")
Terrain_Visual :: struct {
    data:Terrain_Data,
    resident:Terrain_Resident,
    change:u64,
    epoch:u32,
    draws:[dynamic]Terrain_Draw,
    instances:[dynamic]render.Instance_Desc,
    stamp:[7]u64,
    first:int,
    revision:u64,
}
Terrain_Draw :: struct {
    chunk:Terrain_Chunk,
    mesh:render.Generated_Mesh,
    index:int,
}

terrain_visual_free :: proc(v:^Terrain_Visual) {
    terrain_data_free(&v.data)
    terrain_resident_free(&v.resident)
    delete(v.draws);delete(v.instances)
    v^={}
}

@(step="render",loops="game editor",before="terrain_displace")
terrain_visual :: proc(
    v:^Terrain_Visual,input:core.Ref(Terrain_Data),app:^host.App,settings:Terrain_Settings,time:core.Time,
    terrains:^core.Table(Terrain,.Read),looks:^core.Table(render.Material_Values,.Read),
    ids:^core.Table(core.Id,.Read),locals:^core.Table(core.Transform,.Read),worlds:^core.Table(core.World_Transform,.Read),
    parents:^core.Table(core.Parent,.Read),hidden:^core.Table(render.Hidden,.Read),kept:^core.Table(scene.Far_Kept,.Read),
    offsets:^core.Table(render.Draw_Offset,.Read),cameras:^core.Table(render.Camera,.Read),draws:core.Ref(render.Draw_Transforms),
    sources:core.Ref(scene.Streaming_Sources),simulation:core.Ref(scene.Simulation_Sources),view:core.View,
    camera_views:core.Ref(camera.Camera_Views),frame:core.Frame_Time,physics:phys.Physics_Settings,problems:^core.Problems,
) {
    if app.renderer==nil || v==nil || input.ptr==nil {return}
    context.allocator=app.allocator
    if !time.playing {clear(&v.draws);v.stamp={};return}
    data,resident:=&v.data,&v.resident
    if len(input.entries)==0 && len(data.entries)==0 {return}
    zone:=host.profile_part(app,"terrain visual")
    defer base.profile_end(zone)
    if !visual_prepare(v,input,app,settings,terrains,ids,locals,worlds,kept,sources,simulation,view,camera_views,physics,problems) {
        clear(&v.draws);v.stamp={}
        return
    }
    a:=app.assets
    stamp:=[7]u64{v.change,resident.marks,u64(resident.lod_pass),resident.stats.built,a.revision,a.structure,a.appearance}
    dirty:=stamp!=v.stamp
    for &owner in resident.owners {
        e:=owner.entity
        world,placed:=core.get(worlds,e)
        visible:=placed && !render.is_hidden(hidden,parents,e)
        dirty||=owner.drawing!=visible || len(owner.changed)>0
        owner.drawing=visible
        if !visible {continue}
        eye,shown:=render.instance_place(world,frame,offsets,parents,worlds,locals,cameras,e,draws)
        tint:=render.MATERIAL_VALUES_DEFAULT
        if value,ok:=core.get(looks,e);ok {tint.color,tint.emission=value.color,value.emission}
        dirty||=eye!=owner.anchor || shown!=owner.draw_at || tint!=owner.tint
        owner.anchor,owner.draw_at,owner.tint=eye,shown,tint
    }
    // Keep the material rows and placements of a stable cut. Displacement
    // writes the frame copy, so the next submission starts unposed.
    if dirty {
        v.stamp=stamp
        clear(&v.draws);clear(&v.instances)
        for &owner in resident.owners {
            if !owner.drawing {continue}
            e:=owner.entity
            world,_:=core.get(worlds,e)
            entry:=data_find(data,owner.source)
            source:=resident_source_find(resident,owner.source,e)
            if source==nil || entry==nil {continue}
            s:=&entry.source
            tint:=owner.tint
            if s.layers_material=={} {over:=resident_layers_override(resident,source,s);render.material_values_over(&tint,&over)}
            for index in owner.visit {
                if !owner.nodes[index].visible {continue}
                chunk:=&source.chunks[index]
                if !chunk.shown || chunk.mesh=={} {continue}
                coord:=quad_place(s,&owner.quad,int(index))
                depth:=u8(quad_depth(&owner.quad,int(index)))
                row:=Terrain_Chunk{e,coord,chunk.revision,chunk.built.lod,depth,depth==0 && chunk.built.join!=0}
                mesh:=render.Generated_Mesh{renderer={mesh=chunk.mesh,shape=.None,material=piece_material(s,chunk.shape.holed),shadows=true},values=tint,origin=chunk_origin(s,coord)}
                piece_values(&mesh.values,chunk.maps,chunk.shape)
                anchor,place:=render.instance_place(world,frame,offsets,parents,worlds,locals,cameras,e,draws,mesh.origin)
                instance,ok:=render.mesh_instance(app.assets,mesh.renderer,place,mesh.values)
                if !ok {v.stamp={};continue}
                instance.anchor,instance.object_id=anchor,u64(e)
                instance.copy_owner,instance.copy_variant=u64(e),u64(index)+1
                if append(&v.instances,instance)!=1 {v.stamp={};clear(&v.draws);return}
                if append(&v.draws,Terrain_Draw{row,mesh,0})!=1 {pop(&v.instances);v.stamp={};clear(&v.draws);return}
            }
        }
    }
    first:=len(app.extras.instances)
    if !host.extras_instance_add(&app.extras,..v.instances[:]) {clear(&v.draws);v.stamp={};return}
    if dirty || v.first!=first {
        v.first=first
        for &draw,i in v.draws {draw.index=first+i}
        v.revision+=1
    }
}

@(private)
visual_prepare :: proc(
    v:^Terrain_Visual,input:core.Ref(Terrain_Data),app:^host.App,settings:Terrain_Settings,
    terrains:^core.Table(Terrain,.Read),ids:^core.Table(core.Id,.Read),locals:^core.Table(core.Transform,.Read),
    worlds:^core.Table(core.World_Transform,.Read),kept:^core.Table(scene.Far_Kept,.Read),
    sources:core.Ref(scene.Streaming_Sources),simulation:core.Ref(scene.Simulation_Sources),view:core.View,
    camera_views:core.Ref(camera.Camera_Views),physics:phys.Physics_Settings,problems:^core.Problems,
) -> bool {
    data,resident:=&v.data,&v.resident
    if !input.ready {return false}
    for &owner in resident.owners {clear(&owner.changed)}
    for &source in resident.sources {clear(&source.changed)}
    c:=Chunk_Tables{ids=ids}
    key:=terrain_data_change(input)
    for &entry in input.entries {key=base.hash_mix(base.hash_mix(base.hash_mix(key,entry.id[0]),entry.id[1]),entry.source.origin)}
    changed:=v.change!=key || !resident.ready
    if changed {
        // Retire pending reads before replacing their source. Keep the last
        // complete cut on screen while the new pieces are built.
        version:=u32(1)
        for &entry in data.entries {version=max(version,entry.change+1)}
        // A correction can change the samples without changing their edit count.
        // Within the same timeline keep the version of each untouched piece.
        previous:=make([][]u32,len(input.entries),context.temp_allocator)
        if v.epoch==input.epoch {
            for &entry,row in input.entries {
                old:=data_find(data,entry.id)
                if old==nil || old.quad!=entry.quad || old.source.origin!=entry.source.origin {continue}
                previous[row]=make([]u32,len(entry.edits),context.temp_allocator)
                for edit,i in entry.edits {
                    if edit==old.edits[i] {previous[row][i]=data_version(old,i)}
                }
            }
        }
        if !terrain_data_copy(data,input.ptr) {return false}
        data_link_set(data,nil)
        if !work_ready(data,&app.jobs,app.allocator) {return false}
        if !resident.ready && !resident_sync(resident,data,app.assets,app.allocator,problems) {return false}
        for &source in resident.sources {
            for &chunk in source.chunks {chunk.working=false}
        }
        for &entry,row in data.entries {
            entry.change=version
            for &dirty,i in entry.dirty {
                prior:=i<len(previous[row])?previous[row][i]:0
                mark:=prior!=0?prior:version
                if i<len(entry.versions) {entry.versions[i]=mark} else {entry.nodes[i-len(entry.versions)]=mark}
                if prior==0 && !dirty {dirty=true;append(&entry.pending,u32(i))}
            }
        }
        v.change,v.epoch=key,input.epoch
    }
    resident.pass+=1
    data.counts,data.phase=&resident.stats,&resident.stats.visual
    defer data.counts,data.phase=nil,nil
    data.phase.calls+=1
    works_take(&c,data,resident,.Render,physics,problems,terrains)
    for i:=len(resident.owners)-1;i>=0;i-=1 {
        owner:=&resident.owners[i]
        marker,has:=core.get(terrains,owner.entity)
        entry:=data_find(data,owner.source)
        if has && marker.source==owner.source && entry!=nil && entry.quad==owner.quad {continue}
        for j:=len(resident.sources)-1;j>=0;j-=1 {
            if resident.sources[j].owner!=owner.entity {continue}
            resident_source_free(resident,&resident.sources[j])
            unordered_remove(&resident.sources,j)
        }
        resident_owner_free(owner)
        unordered_remove(&resident.owners,i)
        resident.marks+=1
    }
    for row in 0..<core.count(terrains) {
        e:=core.entity_at(terrains,row)
        entry:=data_find(data,core.at(terrains,row).source)
        if entry==nil || resident_source(resident,entry,e,problems)==nil {continue}
        if owner:=resident_owner(resident,e,entry,problems);owner!=nil {owner.far=kept!=nil && core.has(kept,e)}
    }
    data_pending_spread(data,resident)
    resident_joins(resident,data,terrains,ids,worlds,locals,problems)
    resident_lod(resident,data,worlds,lod_views_of(view,camera_views,app),sources,simulation,settings,terrains,&c,problems,changed)
    resident_cut(resident,data)
    for &entry in data.entries {pages_leave(data,resident,&entry)}
    schedule_pieces(&c,data,resident,app,.Render,settings,physics,problems,terrains)
    host.assets_commit(app.assets)
    return true
}
