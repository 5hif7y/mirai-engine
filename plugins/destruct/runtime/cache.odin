package destruct

import "base:runtime"
import "core:math/linalg"
import "mirai:asset"
import "mirai:core"
import "mirai:host"
import physics "plugins:physics/runtime"
import render "mirai:engine/render"
import "mirai:std/base"
import "mirai:std/geom"
import "mirai:std/jobs"

// What the application derives from the destructibles of a world: the cut of
// each mesh into pieces, the geometry and the mesh of every piece,
// and the bodies each broken one is drawn on. None of it is the state of the
// world, so none is copied: it is rebuilt from the components and from the
// simulation, and each world keeps its own. Fracture replay needs the prepared
// pieces and scratch to apply the journal again and remirror a restored body.
@(storage,life="world_host",replay_driver)
Destruct_Cache :: struct {
    epoch:u32,                // of the simulation the entries were made for
    ready:bool,
    pass:u32,
    cuts:map[Prepared_Key]^Prepared,
    entries:core.Entity_Map(Entry), // by destructible
    seen:[Watched]core.Seen,  // of what a destructible is made of, and of the groups: what changed is looked at again
    role:core.Network_Role,
    registry:u64, // recheck the two file stamps when this changes
    infos:[]physics.Piece_Info,   // the pieces of the destructible being looked at
    visual_of:[]i32,          // by piece id: its visual in the entry of its destructible, -1 none
    marks:[]u32,              // by body slot: equal to mark for the bodies already taken in the pass under way
    body_of:[]i32,            // by body slot: index of its body in the entry being mirrored
    firsts:[]i32,             // one piece of each body of a destructible
    mark:u32,
    bodies:[dynamic]Body_Draw, // the bodies a mirror makes, before they replace those of the entry
    places:[]i32,             // by piece id: its place in infos, for the events of a destructible being noted
    asked:[dynamic]Asked,     // the requests of the tick, by destructible
    strains:[dynamic]physics.Break_Event, // the events of one of them applied at once
    slicer:geom.Slicer,
}

// A request that found its destructible, and the body it is about; zero: all.
@(private)
Asked :: struct {
    using request:Destruct_Request, // its entity is the destructible
    body:physics.Body_Handle,
}

@(private)
Watched :: enum u8 {Destructible,Rigid_Body,Collider,Mesh_Renderer,Groups}

// A body of a broken destructible and the pieces drawn on it.
@(private)
Body_Draw :: struct {
    body:physics.Body_Handle,
    entity:core.Entity,   // the destructible for group 0, the Destructible_Group of one that came off, NONE for debris
    group:u32,
    first,count:i32,      // its pieces in Entry.drawn
    debris:bool,
    center:[3]f32,        // of mass of its pieces, in the frame of the body: where its entity stands
    volume:f32,           // m3 of its pieces
    previous,current:physics.Body_Pose, // at the tick before posed, and at posed: what a frame between them draws
    posed:u64,            // tick of current; max: none yet
    expire:u64,           // tick at which debris disappears; max: never
    fade:[2]f32,          // 1 shown, 0 gone, at the ticks of previous and current
}

DEBRIS_FADE_SECONDS :: 0.5 // debris fades out over the last of its lifetime
CUT_KEEP_SECONDS :: f32(10) // the meshes of a cut nobody uses stay for as long as a world can go back

// The pieces a mesh is cut into, and the mesh of each for the renderer. A job
// writes it while counter is pending; its adoption publishes the meshes, which
// every destructible of the cut draws once it breaks. After that it is kept, so
// making the destructible again costs no new cut.
@(private)
Prepared :: struct {
    key:Prepared_Key,
    source:geom.Mesh_Buffer, // the mesh in the frame of the entity, at its size; empty once cut
    sites:[dynamic][3]f32,
    fracture:geom.Fracture,
    desc:geom.Site_Desc,
    error:geom.Fracture_Error,
    interior:u32,
    anchors:[dynamic]bool,
    connection_strength:[dynamic]f32,
    tangents:[dynamic][4]f32,           // of the vertices of an authored fracture; empty: MikkTSpace's
    limits:host.Assets_Limits,
    made:[]host.Mesh_Render_Geometry,   // of each piece, from the job to the adoption; none without a renderer
    meshes:[]base.Asset_Id,             // of each piece; zero for one the renderer had no room for
    users:int,                          // entries that use it
    left:u64,                           // tick at which the last one left it
    load:host.Content_Job,
    file,authored:host.Assets_Source,
    slots:host.Assets_Slots,
    allocator:runtime.Allocator,
}

// What a cut depends on.
@(private)
Prepared_Key :: struct {
    pieces:u32,
    seed:u64,
    pattern:Destruct_Pattern,
    mesh:base.Asset_Id,
    fracture:base.Asset_Id,
    shape:host.Shape,
    scale:[3]f32,
    geometry,authored:host.File_Stamp,
}

// The geometry of a piece: a view of the cut it came from, or its own after a cut, and the mesh made
// of it once for the renderer when the cut has none for it.
@(private)
Visual :: struct {
    piece:i32,            // physics.Piece_Info.id; -1 for a half no piece took yet
    center:[3]f32,        // of the piece it was made for: a slot that holds another piece is made again
    volume:f32,
    source:i32,           // piece of the fracture; -1 for a half of a cut
    geometry:geom.Mesh_Buffer,
    mesh:base.Asset_Id,   // of a half, generated the first time it is drawn; zero before, or without geometry
    halves:[2]i32,        // visuals of the halves in front of and behind the plane it was cut by; -1 before
    plane:geom.Plane,     // of that cut, once both halves have their geometry; zero before
}

@(private)
Entry :: struct {
    prepared:^Prepared,
    visuals:[dynamic]Visual,
    bodies:[dynamic]Body_Draw,                      // of the broken destructible, as the last mirror found them
    drawn:[dynamic]i32,                             // the visual of each piece on them, body after body
    interior:base.Asset_Id,                         // Destructible.interior
    slots:u32,                                      // material slots of those meshes; the last is the interior
    event:physics.Break_Event,                       // the strongest applied in event_tick: what Fracture tells
    event_tick:u64,
    pass:u32,                                       // the last tick that looked at it
    mirrored:bool,                                  // its bodies were taken from this entry
    restated:bool,                                  // a state replaced its pieces: its bodies are looked at again
}

// Frees the memory of the cache and the meshes it made.
cache_destroy :: proc(assets:^host.Assets,job_system:^jobs.Job_System,cache:^Destruct_Cache) {
    cache_reset(assets,job_system,cache)
    destruct_cache_free(cache)
}

@(private)
scratch_free :: proc(cache:^Destruct_Cache) {
    delete(cache.infos);delete(cache.visual_of);delete(cache.marks);delete(cache.body_of);delete(cache.firsts);delete(cache.places)
    cache.infos,cache.visual_of,cache.marks,cache.body_of,cache.firsts,cache.places=nil,nil,nil,nil,nil,nil
}

// Frees the memory of the cache when the application ends: its meshes go with the assets.
destruct_cache_free :: proc(cache:^Destruct_Cache) {
    for _,p in cache.cuts {prepared_release(p)}
    delete(cache.cuts)
    for &entry in cache.entries.values {entry_free(&entry)}
    core.entity_map_destroy(&cache.entries);delete(cache.bodies);delete(cache.strains);delete(cache.asked)
    scratch_free(cache)
    geom.slicer_destroy(&cache.slicer)
    cache^={}
}

// What the cache derived for a World that is freed goes with it.
@(step="release")
destruct_release :: proc(cache:^Destruct_Cache,assets:^host.Assets,job_system:^jobs.Job_System) {
    if cache!=nil {cache_reset(assets,job_system,cache)}
}

// Releases what the cache derived, for a world that is freed.
@(private)
cache_reset :: proc(assets:^host.Assets,job_system:^jobs.Job_System,cache:^Destruct_Cache) {
    for &entry in cache.entries.values {entry_release(assets,&entry)}
    for _,p in cache.cuts {
        host.content_cancel(&p.load)
        prepared_unpublish(assets,p)
        prepared_release(p)
    }
    clear(&cache.cuts)
    core.entity_map_clear(&cache.entries)
    cache.seen={}
}

// Invalidates only the simulation mirror state when a rollback or restore replaces
// the simulation, keeping immutable prepared cuts and piece visuals across epochs.
@(private)
cache_remirror :: proc(cache:^Destruct_Cache) {
    for &entry in cache.entries.values {
        entry.mirrored=false
        entry.restated=false
        clear(&entry.bodies)
    }
    cache.seen={}
}

// Scratch for the pieces and the bodies a simulation holds, reserved once for each size of it.
@(private)
cache_make :: proc(cache:^Destruct_Cache,room:physics.Breakable_Room) -> bool {
    pieces,bodies:=max(room.pieces,1),max(room.bodies,1)
    if cache.ready && len(cache.infos)==pieces && len(cache.marks)==bodies {return true}
    scratch_free(cache)
    infos,infos_error:=make([]physics.Piece_Info,pieces)
    visual_of,visual_error:=make([]i32,pieces)
    marks,marks_error:=make([]u32,bodies)
    body_of,body_error:=make([]i32,bodies)
    firsts,firsts_error:=make([]i32,pieces)
    places,places_error:=make([]i32,pieces)
    if infos_error!=nil || visual_error!=nil || marks_error!=nil || body_error!=nil || firsts_error!=nil || places_error!=nil || reserve(&cache.bodies,bodies)!=nil || reserve(&cache.strains,max(room.events,1))!=nil {
        delete(infos);delete(visual_of);delete(marks);delete(body_of);delete(firsts);delete(places)
        return false
    }
    for &at in visual_of {at=-1}
    cache.infos,cache.visual_of,cache.marks,cache.body_of,cache.firsts,cache.places=infos,visual_of,marks,body_of,firsts,places
    cache.mark=0
    if !cache.ready {
        geom.slicer_init(&cache.slicer)
        cache.ready=true
    }
    return true
}

@(private)
entry_find :: proc(cache:^Destruct_Cache,e:core.Entity) -> ^Entry {
    return cache==nil?nil:core.entity_map_get(&cache.entries,e)
}

// The entry of a destructible; a new one for one that has none. nil without memory for it.
@(private)
entry_take :: proc(cache:^Destruct_Cache,e:core.Entity) -> ^Entry {
    if entry:=core.entity_map_get(&cache.entries,e);entry!=nil {return entry}
    entry,_:=core.entity_map_put(&cache.entries,e,Entry{})
    return entry
}

// Ends the geometry of the pieces and the meshes made of it.
@(private)
visuals_release :: proc(assets:^host.Assets,entry:^Entry) {
    for &visual in entry.visuals {
        if visual.mesh!={} && assets!=nil {host.assets_mesh_release(assets,visual.mesh)}
        geom.mesh_buffer_destroy(&visual.geometry)
    }
    clear(&entry.visuals);clear(&entry.drawn);clear(&entry.bodies)
}

@(private)
prepared_unpublish :: proc(assets:^host.Assets,p:^Prepared) {
    for mesh in p.meshes {if mesh!={} && assets!=nil {host.assets_mesh_release(assets,mesh)}}
    delete(p.meshes,p.allocator)
    p.meshes=nil
}

// The renderer lets go of the cuts nobody used for CUT_KEEP_SECONDS: those of an edit, a reload or an entity
// that left. The cut itself stays, which a world that goes back finds in the same tick; whoever uses it again
// makes its meshes as it draws them (visual_mesh_of).
@(private)
cuts_unpublish :: proc(cache:^Destruct_Cache,assets:^host.Assets,app:^host.App,time:core.Time) {
    for _,p in cache.cuts {
        if p.users==0 && host.content_available(app,&p.load) && p.meshes!=nil && time.tick>p.left+u64(core.ticks_of(time,CUT_KEEP_SECONDS)) {prepared_unpublish(assets,p)}
    }
}

@(private)
entry_use :: proc(entry:^Entry,p:^Prepared,tick:u64) {
    if entry.prepared!=nil {
        entry.prepared.users-=1
        entry.prepared.left=tick
    }
    if p!=nil {p.users+=1}
    entry.prepared=p
}

@(private)
prepared_release :: proc(p:^Prepared) {
    host.content_cancel(&p.load)
    host.assets_source_free(&p.file)
    host.assets_source_free(&p.authored)
    geom.mesh_buffer_destroy(&p.source)
    delete(p.sites)
    geom.fracture_destroy(&p.fracture)
    for &made in p.made {host.assets_render_geometry_destroy(&made)}
    delete(p.anchors);delete(p.connection_strength);delete(p.tangents);delete(p.made,p.allocator);delete(p.meshes,p.allocator)
    free(p,p.allocator)
}

@(private)
entry_release :: proc(assets:^host.Assets,entry:^Entry,tick:u64=0) {
    visuals_release(assets,entry)
    entry_use(entry,nil,tick)
    entry_free(entry)
}

// The memory of an entry whose meshes went with the assets and whose cut was released.
@(private)
entry_free :: proc(entry:^Entry) {
    for &visual in entry.visuals {geom.mesh_buffer_destroy(&visual.geometry)}
    delete(entry.visuals);delete(entry.bodies);delete(entry.drawn)
    entry^={}
}

// A prepared cut can outlive its entity. Rewinding past removal can
// request it again at the generation that first saw the result.
@(private)
prepare_start :: proc(c:^Ctx,entry:^Entry,key:Prepared_Key) -> (ok:bool) {
    if p,known:=c.cache.cuts[key];known {entry_use(entry,p,c.time.tick);return true}
    a:=runtime.heap_allocator()
    p,err:=new(Prepared,a)
    if err!=nil {return false}
    p.key,p.allocator=key,a
    defer if !ok {prepared_release(p)}
    geom.mesh_buffer_init(&p.source,a)
    geom.fracture_init(&p.fracture,a)
    p.sites=make([dynamic][3]f32,a)
    p.anchors=make([dynamic]bool,a)
    p.connection_strength=make([dynamic]f32,a)
    p.tangents=make([dynamic][4]f32,a)
    p.limits=host.assets_limits(c.assets)
    mesh:=key.mesh
    if mesh=={} || host.assets_mesh_generated(c.assets,mesh) {
        if key.fracture=={} && !host.assets_geometry(c.assets,mesh,key.shape,&p.source,true,&p.slots) {return false}
        mesh={}
    }
    if _,err=map_insert(&c.cache.cuts,key,p);err!=nil {return false}
    if !host.content_submit(c.app,&p.load,prepare_job,p,prepare_ready,inputs={{mesh,&p.file},{key.fracture,&p.authored}}) {
        delete_key(&c.cache.cuts,key)
        return false
    }
    entry_use(entry,p,c.time.tick)
    return true
}

@(private)
prepare_job :: proc(p:^Prepared,worker:int) {
    context.allocator=p.allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    defer host.assets_source_free(&p.file)
    defer host.assets_source_free(&p.authored)
    p.error=.Invalid_Mesh
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    if p.file.id!={} {
        file:asset.Asset
        if host.assets_source_open(&p.file,&file)!=.None {return}
        defer asset.asset_close(&file)
        view,error:=asset.mesh_view(&file,&types)
        if error!=.None || !asset.mesh_check_indices(view) {return}
        if p.key.fracture=={} {
            if !host.geometry_of_view(view,&p.source,true,&p.slots) {return}
        } else {
            for slot,i in view.slots[:min(len(view.slots),len(p.slots.materials))] {
                p.slots.materials[i]=slot.material
                p.slots.count+=1
            }
        }
    }
    p.interior=clamp(p.slots.count,1,asset.MESH_MAX_SLOTS-1)
    defer if p.error==.None {prepare_meshes(p)}
    if p.key.fracture!={} {
        if prepare_authored(p,&types) {p.error=.None}
        return
    }
    for &position in p.source.positions {position*=p.key.scale}
    for &normal in p.source.normals {normal=linalg.normalize0(normal/p.key.scale)}
    lo,hi:=geom.mesh_bounds(p.source.positions[:])
    if resize(&p.sites,int(p.key.pieces))!=nil {p.error=.Out_Of_Memory;return}
    p.desc={pattern=geom.Site_Pattern(p.key.pattern),seed=p.key.seed,lo=lo,hi=hi,center=0.5*(lo+hi)}
    geom.sites_generate(p.sites[:],p.desc)
    p.error=geom.mesh_fracture(&p.fracture,geom.mesh_buffer_view(&p.source),p.sites[:],{interior_material=p.interior})
    geom.mesh_buffer_clear(&p.source)
}

// What the renderer takes of each piece, so that a break makes no mesh. A piece it cannot make is left
// without: visual_mesh_of tries again when the piece is drawn.
@(private)
prepare_meshes :: proc(p:^Prepared) {
    if !p.limits.renderer {return}
    count:=len(p.fracture.pieces)
    failed:[2]runtime.Allocator_Error
    p.meshes,failed[0]=make([]base.Asset_Id,count)
    if failed[0]==nil {p.made,failed[1]=make([]host.Mesh_Render_Geometry,count)}
    if failed!={} {return}
    for &made,i in p.made {
        runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
        piece:=p.fracture.pieces[i]
        tangents:=len(p.tangents)>0?p.tangents[piece.first_vertex:][:piece.vertex_count]:nil
        host.assets_render_geometry_init(&made)
        host.assets_render_geometry_make(geom.fracture_piece_mesh(&p.fracture,i),nil,int(p.interior)+1,&made,p.limits,tangents)
    }
}

// Between frames, with the materials of the mesh: a destructible that shows others gives them to its
// instances (destruct_draw).
@(private)
prepare_ready :: proc(app:^host.App,p:^Prepared) {
    p.slots.materials[p.interior]=p.slots.materials[0]
    for &made,i in p.made {
        p.meshes[i],_=host.assets_mesh_publish(app.assets,&made,"fractured piece",p.slots.materials[:p.interior+1],on_show=true)
        host.assets_render_geometry_destroy(&made)
    }
    delete(p.made,p.allocator)
    p.made=nil
}

// The visual of a piece of a destructible, by its id, and its index; nil when it has none.
@(private)
visual_find :: proc(cache:^Destruct_Cache,entry:^Entry,piece:i32) -> (^Visual,i32) {
    if piece<0 || int(piece)>=len(cache.visual_of) {return nil,-1}
    at:=cache.visual_of[piece]
    if at<0 || int(at)>=len(entry.visuals) || entry.visuals[at].piece!=piece {return nil,-1}
    return &entry.visuals[at],at
}

@(private)
visual_mesh :: proc(entry:^Entry,visual:^Visual) -> (result:geom.Mesh) {
    if visual.source>=0 && entry.prepared!=nil {
        if int(visual.source)>=len(entry.prepared.fracture.pieces) {return}
        return geom.fracture_piece_mesh(&entry.prepared.fracture,int(visual.source))
    }
    return geom.mesh_buffer_view(&visual.geometry)
}

// A new visual, -1 without memory for it.
@(private)
visual_add :: proc(entry:^Entry) -> i32 {
    if _,err:=append(&entry.visuals,Visual{piece=-1,source=-1,halves={-1,-1}});err!=nil {return -1}
    geom.mesh_buffer_init(&entry.visuals[len(entry.visuals)-1].geometry)
    return i32(len(entry.visuals)-1)
}

// Gives a visual to a piece: its id finds it from then on.
@(private)
visual_take :: proc(cache:^Destruct_Cache,assets:^host.Assets,entry:^Entry,at:i32,piece:physics.Piece_Info) {
    visual:=&entry.visuals[at]
    if visual.center!=piece.center || visual.volume!=piece.volume {
        // The slot holds another piece than the one its mesh was made for.
        if mesh:=visual_mesh_drop(visual);mesh!={} && assets!=nil {host.assets_mesh_release(assets,mesh)}
    }
    visual.piece,visual.center,visual.volume=piece.id,piece.center,piece.volume
    cache.visual_of[piece.id]=at
}

// The mesh a visual drops when its geometry changes: the caller releases it.
@(private)
visual_mesh_drop :: proc(visual:^Visual) -> base.Asset_Id {
    dropped:=visual.mesh
    visual.mesh={}
    return dropped
}

// Notes the geometry of a piece of the cut: kept when the slot still holds the piece it was made for.
// False without memory to note it.
@(private)
visual_source :: proc(cache:^Destruct_Cache,assets:^host.Assets,entry:^Entry,piece:physics.Piece_Info) -> bool {
    visual,at:=visual_find(cache,entry,piece.id)
    if visual!=nil && visual.center==piece.center && visual.volume==piece.volume && visual.source==piece.source {return true}
    if visual==nil {
        at=visual_add(entry)
        if at<0 {return false}
        visual=&entry.visuals[at]
    }
    if mesh:=visual_mesh_drop(visual);mesh!={} && assets!=nil {host.assets_mesh_release(assets,mesh)}
    geom.mesh_buffer_clear(&visual.geometry)
    // Its halves keep their slots for the next cut of it.
    visual.source,visual.plane=piece.source,{}
    visual_take(cache,assets,entry,at,piece)
    return true
}

// visual_source for the pieces of the cut of an entity, which is told when one found no memory.
@(private)
visuals_source :: proc(cache:^Destruct_Cache,assets:^host.Assets,problems:^core.Problems,e:core.Entity,entry:^Entry,pieces:[]physics.Piece_Info) {
    noted:=true
    for piece in pieces {
        if piece.source>=0 && !visual_source(cache,assets,entry,piece) {noted=false}
    }
    if !noted {core.report(problems,e,"destruct.memory","out of memory for the geometry of the pieces of its Destructible: they collide, and are not drawn; free memory")}
}

// The geometry of a half: the piece it was cut from is cut once by that plane, and both halves are kept,
// so the other half finds its geometry made. False when the piece it came from has none, or without memory.
@(private)
visual_cut :: proc(cache:^Destruct_Cache,assets:^host.Assets,entry:^Entry,piece:physics.Piece_Info) -> bool {
    if visual,_:=visual_find(cache,entry,piece.id);visual!=nil && visual.center==piece.center && visual.volume==piece.volume {return true}
    _,parent:=visual_find(cache,entry,piece.parent)
    if parent<0 {return false}
    plane:=geom.Plane{piece.cut_normal,piece.cut_offset}
    // The plane a parent was cut by is zero until a cut of it made both halves.
    if entry.visuals[parent].plane!=plane {
        for side in 0..<2 {
            if entry.visuals[parent].halves[side]>=0 {continue}
            half:=visual_add(entry)
            if half<0 {return false}
            entry.visuals[parent].halves[side]=half
        }
        halves:=entry.visuals[parent].halves
        source:=visual_mesh(entry,&entry.visuals[parent])
        _,error:=geom.mesh_slice(&cache.slicer,source,plane,
            &entry.visuals[halves[0]].geometry,&entry.visuals[halves[1]].geometry,
            {cap_material=entry.slots-1})
        cut:=error==.None
        for half in halves {
            v:=&entry.visuals[half]
            if mesh:=visual_mesh_drop(v);mesh!={} && assets!=nil {host.assets_mesh_release(assets,mesh)}
            v.piece,v.source,v.plane=-1,-1,{}
            cut &&= len(v.geometry.indices)>0
        }
        entry.visuals[parent].plane=cut?plane:{}
    }
    at:=entry.visuals[parent].halves[piece.front?0:1]
    if len(entry.visuals[at].geometry.indices)==0 {return false}
    visual_take(cache,assets,entry,at,piece)
    return true
}

// The mesh of a piece for the renderer: that of its cut, or one made the first time it is asked, without
// levels of detail. Zero when the piece has no geometry or the mesh could not be made.
@(private)
visual_mesh_of :: proc(assets:^host.Assets,entry:^Entry,visual:^Visual) -> base.Asset_Id {
    if p:=entry.prepared;p!=nil && visual.source>=0 && int(visual.source)<len(p.meshes) && p.meshes[visual.source]!={} {return p.meshes[visual.source]}
    if visual.mesh!={} || assets==nil {return visual.mesh}
    mesh:=visual_mesh(entry,visual)
    if len(mesh.indices)==0 {return {}}
    visual.mesh,_=host.assets_mesh_generate(assets,mesh,entry.prepared.slots.materials[:entry.slots],options={no_lods=true,label="fractured piece"})
    return visual.mesh
}
