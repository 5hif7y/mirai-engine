package streaming

import "core:slice"
import "mirai:asset"
import "mirai:core"
import render "mirai:engine/render"
import scene "mirai:engine/scene"
import "mirai:host"
import "mirai:std/base"

// The far form of a section (its HLOD): while a section is not loaded and
// on, a proxy beside its reference shows the far mesh of its scene, which
// the render draws by the cut of its DAG and rays trace by its coarse cuts:
// what is not loaded is seen from afar and keeps shading what is below it.
// The far mesh is a derived asset of the scene (cook/far), an asset as any:
// a shipped game finds the one its cook wrote beside the scene, and a project
// that is not cooked, in the editor or a game, the one of the far cache of the
// project (project.FAR_CACHE) made of what the scene is now (asset.far_key),
// which the editor part of this plugin makes once. A game makes none.
//
// Only what changed is looked at: a reference, where it is or what it hangs
// from, its proxy, what the editor shows of it, and the far mesh of its scene,
// which finds the references of that scene without going through the others.
// A frame in which nothing changed looks at none.

// The far meshes of the scenes the references of the worlds of the
// application name, found again when the registry changes. A far mesh is read
// in jobs, those of loaded sections first, and shows once it is read: a
// loaded section stays as it is until its far mesh is there to take its
// place (scene.section_stay), and no frame reads it.
@(storage,life="host")
Streaming_Far :: struct {
    scenes:[dynamic]Far_Mesh,
    index:map[base.Asset_Id]i32,  // by scene: its place in scenes
    meshes:map[base.Asset_Id]i32, // by far mesh found: the place in scenes of its scene
    revision:u64,  // of the registry when they were found
    structure:u64, // host.Assets.structure when it last looked at which are loaded
    changed:core.Log(i32), // the places of the scenes whose far mesh, or whether it is to read, became another: each World looks again at its references of them
    queued:u64,    // grows when a far mesh is to read and no job reads it: each World looks for it from its first reference
    waiting:int,   // far meshes to read that no job reads
    reads:[FAR_WARMS]int, // the place in scenes, plus one, of each far mesh a job reads; 0: none
}

FAR_WARMS :: 2 // far meshes read in jobs at once, by application
FAR_CHANGES :: 1024 // scenes whose far mesh changed that Streaming_Far names; a World that falls behind looks at every reference

Far_Mesh :: struct {
    warm:^scene.Load_Job,     // reading the mesh in jobs
    scene,mesh:base.Asset_Id, // mesh: none until there is one; the last one found while the cache has none of what the scene is now
    key:u64,                  // of the cache (asset.far_key) of what the scene is now; 0: cooked
    missing:bool,             // a read of it ended without it: it shows nothing and keeps no section as it is until the registry changes
    ready:bool,               // as far_look last found it: read, and what far_mesh gives
    reading:bool,             // as far_look last found it: to read or being read, and the loaded sections of its scene stay as they are
    waiting:bool,             // reading, and no job reads it
    last:base.Asset_Id,       // the far mesh last read, which its proxies may still show, while it is loaded
}

// What streaming_far keeps of the sections of a World: each reference among
// those of its scene, with its proxy. It is not copied with the World: a copy
// (Play, rollback) finds its proxies in its tables.
@(storage,life="world_host")
Streaming_Far_Shown :: struct {
    sections:core.Entity_Map(Far_Section), // by reference
    owners:core.Entity_Map(core.Entity),   // by proxy: its reference
    staying:core.Entity_Map(bool),         // the loaded references whose far mesh is to read or being read
    first:[dynamic]core.Entity,            // by place in Streaming_Far.scenes: the first reference of the scene
    dirty:[dynamic]i32,                    // the rows of the references to look at again, while a frame does
    views:[dynamic]scene.Section_View,     // scene.Section_Views as it last was
    references,proxies,transforms,parents,renderers:core.Seen,
    changed:u64,  // how far it read Streaming_Far.changed
    queued:u64,   // Streaming_Far.queued when it last looked for far meshes to read
    next:[2]int,  // loaded references, then the others: no row below has a far mesh to read that no job reads
    looked:int,   // references it looked at, ever: a frame in which nothing changed adds none
}

@(private)
Far_Section :: struct {
    scene:i32,                // its place in Streaming_Far.scenes; -1: it names none
    before,after:core.Entity, // the references of the same scene around it
    proxy:core.Entity,        // what shows its far mesh
}

streaming_far_free :: proc(far:^Streaming_Far) {
    for s in far.scenes {scene.load_free(s.warm)}
    delete(far.scenes)
    delete(far.index)
    delete(far.meshes)
    delete(far.changed.items)
    far^={}
}

streaming_far_shown_free :: proc(shown:^Streaming_Far_Shown) {
    core.entity_map_destroy(&shown.sections)
    core.entity_map_destroy(&shown.owners)
    core.entity_map_destroy(&shown.staying)
    delete(shown.first)
    delete(shown.dirty)
    delete(shown.views)
    shown^={}
}

// The far mesh of the scene at a place of scenes once it is read; none for one
// without static meshes, one whose far mesh was not made, or one still being read.
far_mesh :: proc(far:^Streaming_Far,a:^host.Assets,at:int) -> base.Asset_Id {
    if at<0 {return {}}
    s:=&far.scenes[at]
    return s.mesh if s.warm==nil && s.mesh!={} && host.assets_loaded(a,s.mesh) else {}
}

// The place of a scene in scenes, which holds it from here on; -1 for none.
// False without memory to hold it.
@(private)
far_scene :: proc(far:^Streaming_Far,a:^host.Assets,id:base.Asset_Id) -> (at:int,ok:bool) {
    if id=={} {return -1,true}
    if known,found:=far.index[id];found {return int(known),true}
    at=len(far.scenes)
    // Room to know it by its far mesh too: finding it asks for none.
    if reserve(&far.index,at+1)!=nil || reserve(&far.meshes,len(far.meshes)+1)!=nil {return -1,false}
    if _,no_room:=append(&far.scenes,Far_Mesh{scene=id});no_room!=nil {return -1,false}
    far.index[id]=i32(at)
    far_find(far,a,at)
    return at,true
}

// Finds the far mesh of a scene: when it is first named, and again when the
// registry changed. False without memory to know it by its mesh: it keeps the one it had.
@(private)
far_find :: proc(far:^Streaming_Far,a:^host.Assets,at:int) -> (held:bool) {
    s:=&far.scenes[at]
    id:=asset.far_mesh_id(s.scene)
    if !a.indexed {
        s.key=asset.far_key(&a.registry,s.scene)
        id=asset.far_cache_id(s.key)
    }
    _,found:=asset.registry_find(&a.registry,id)
    held=!found || reserve(&far.meshes,len(far.meshes)+1)==nil
    other:=found && held && s.mesh!=id
    if found && held {
        s.mesh,s.missing=id,false
        far.meshes[id]=i32(at)
    }
    far_look(far,a,at,other)
    return
}

// Looks at whether the far mesh of a scene is read, to read or missing, and
// tells the Worlds when that, or the mesh (other), became another.
@(private)
far_look :: proc(far:^Streaming_Far,a:^host.Assets,at:int,other:=false) {
    s:=&far.scenes[at]
    other:=other
    ready:=far_mesh(far,a,at)!={}
    reading:=s.mesh!={} && !s.missing && !ready
    waiting:=reading && s.warm==nil
    far.waiting+=int(waiting)-int(s.waiting)
    if waiting && !s.waiting {far.queued+=1}
    if ready {
        s.last=s.mesh
    } else if s.last!={} && !host.assets_loaded(a,s.last) {
        s.last,other={},true
    }
    if other || ready!=s.ready || reading!=s.reading {core.log_push(&far.changed,i32(at),FAR_CHANGES)}
    s.ready,s.reading,s.waiting=ready,reading,waiting
}

// Finds every far mesh again when the registry changed, looks again at those
// the assets say changed (one that was unloaded is to read again), and ends
// the reads whose jobs ended.
@(private)
far_settle :: proc(far:^Streaming_Far,a:^host.Assets,problems:^core.Problems) {
    if a.registry.revision!=far.revision {
        far.revision=a.registry.revision
        held:=true
        for at in 0..<len(far.scenes) {if !far_find(far,a,at) {held=false}}
        if !held {core.report(problems,core.NONE,"streaming.memory","out of memory to follow the far meshes of the sections; some keep the one they had until the assets change: free memory")}
    }
    if a.structure!=far.structure {
        changes,told:=host.assets_structure_changes(a,far.structure)
        far.structure=a.structure
        for change in changes {
            if at,found:=far.meshes[change.id];found {far_look(far,a,int(at))} else if change.id=={} {told=false}
        }
        if !told {for at in 0..<len(far.scenes) {far_look(far,a,at)}}
    }
    for &read in far.reads {
        if read==0 {continue}
        s:=&far.scenes[read-1]
        if !scene.load_step(s.warm) {continue}
        scene.load_free(s.warm)
        s.warm=nil
        s.missing=!host.assets_loaded(a,s.mesh)
        far_look(far,a,read-1)
        read=0
    }
}

// What the helpers of streaming_far share of a frame of a World.
@(private)
Far_Pass :: struct {
    world:core.World_Ref,app:^host.App,far:^Streaming_Far,shown:^Streaming_Far_Shown,
    references:^core.Table(scene.Scene_Reference,.Read),views:^scene.Section_Views,
    transforms:^core.Table(core.Transform),parents:^core.Table(core.Parent,.Read),proxies:^core.Table(scene.Section_Proxy,.Read),renderers:^core.Table(render.Mesh_Renderer,.Read),
    problems:^core.Problems,
    all:bool, // every reference is looked at again
}

@(private)
far_starved :: proc(c:^Far_Pass,e:core.Entity) {
    core.report(c.problems,e,"streaming.memory","out of memory to follow the far form of this section; it shows none until it changes: free memory")
}

// Reads in jobs the far meshes that are not read, those of loaded sections
// first and each in the order of the table, from where it last found none.
@(private)
far_warm :: proc(c:^Far_Pass,moved:bool) {
    far,shown:=c.far,c.shown
    if moved || shown.queued!=far.queued {shown.next,shown.queued={},far.queued}
    if far.waiting==0 {return}
    for pass in 0..<2 {
        row:=shown.next[pass]
        for ;row<core.count(c.references);row+=1 {
            shown.looked+=1
            if (core.at(c.references,row).loaded!={})!=(pass==0) {continue}
            section:=core.entity_map_get(&shown.sections,core.entity_at(c.references,row))
            if section==nil || section.scene<0 || !far.scenes[section.scene].waiting {continue}
            s:=&far.scenes[section.scene]
            if host.assets_loaded(c.app.assets,s.mesh) {
                // Only streaming reads a far mesh: what loaded this one told nobody, and its sections showed it late.
                core.report(c.problems,core.entity_at(c.references,row),"streaming.far","the far mesh of the scene of this section was loaded outside streaming, which shows it from here on; name the scene in a Scene_Reference, not its far mesh in a Mesh_Renderer or a load")
            } else {
                free:=-1
                for read,i in far.reads {if read==0 {free=i}}
                if free<0 {break}
                job,error:=scene.assets_warm_begin(c.app,{s.mesh})
                s.warm,s.missing=job,error!=.None
                if job!=nil {far.reads[free]=int(section.scene)+1}
            }
            far_look(far,c.app.assets,int(section.scene))
        }
        shown.next[pass]=row
    }
}

// Takes a reference out of those of its scene.
@(private)
far_unlink :: proc(shown:^Streaming_Far_Shown,section:Far_Section) {
    if before:=core.entity_map_get(&shown.sections,section.before);before!=nil {
        before.after=section.after
    } else if section.scene>=0 {
        shown.first[section.scene]=section.after
    }
    if after:=core.entity_map_get(&shown.sections,section.after);after!=nil {after.before=section.before}
}

// A reference came or changed: it is among those of the scene it names, and looked at.
@(private)
far_reference_seen :: proc(c:^Far_Pass,row:int) {
    shown:=c.shown
    e:=core.entity_at(c.references,row)
    at,held:=far_scene(c.far,c.app.assets,core.at(c.references,row).scene)
    section:=core.entity_map_get(&shown.sections,e)
    if section==nil {
        section,_=core.entity_map_put(&shown.sections,e,Far_Section{scene=-1})
    }
    if held && at>=len(shown.first) {held=resize(&shown.first,len(c.far.scenes))==nil}
    if section==nil || !held {
        far_starved(c,e)
        if section==nil {return}
        at=-1
    }
    if int(section.scene)!=at {
        far_unlink(shown,section^)
        section.scene,section.before,section.after=i32(at),core.NONE,core.NONE
        if at>=0 {
            section.after=shown.first[at]
            if after:=core.entity_map_get(&shown.sections,section.after);after!=nil {after.before=e}
            shown.first[at]=e
        }
    }
    far_mark(c,e)
}

// A proxy came or changed: its reference has it, and is looked at. One of no
// reference goes, and of two of one reference the later of the table.
@(private)
far_proxy_seen :: proc(c:^Far_Pass,row:int) {
    shown:=c.shown
    e:=core.entity_at(c.proxies,row)
    r:=core.at(c.proxies,row).reference
    if was:=core.entity_map_get(&shown.owners,e);was!=nil && was^!=r {
        if section:=core.entity_map_get(&shown.sections,was^);section!=nil && section.proxy==e {section.proxy=core.NONE}
        far_mark(c,was^)
    }
    section:=core.entity_map_get(&shown.sections,r)
    if section!=nil && section.proxy!=e && section.proxy!=core.NONE {
        if first:=core.row_of(c.proxies,section.proxy);first>=0 && first<row {section=nil} else {far_proxy_drop(c,section)}
    }
    if section==nil {
        core.entity_map_remove(&shown.owners,e)
        if core.destroy(core.world_entities(c.world),e) {core.prediction_fence_section(c.world)}
        return
    }
    section.proxy=e
    if _,held:=core.entity_map_put(&shown.owners,e,r);!held {far_starved(c,r)}
    far_mark(c,r)
}

// The proxy of a reference goes.
@(private)
far_proxy_drop :: proc(c:^Far_Pass,section:^Far_Section) {
    core.entity_map_remove(&c.shown.owners,section.proxy)
    if core.destroy(core.world_entities(c.world),section.proxy) {core.prediction_fence_section(c.world)}
    section.proxy=core.NONE
}

// Takes a reference to look at again in this frame.
@(private)
far_mark :: proc(c:^Far_Pass,e:core.Entity) {
    if c.all || core.entity_map_get(&c.shown.sections,e)==nil {return}
    if _,no_room:=append(&c.shown.dirty,i32(core.row_of(c.references,e)));no_room!=nil {c.all=true}
}

// Takes to look at again the reference e is, when it has a proxy, or is the proxy of.
@(private)
far_touched :: proc(c:^Far_Pass,e:core.Entity) {
    if section:=core.entity_map_get(&c.shown.sections,e);section!=nil && section.proxy!=core.NONE {far_mark(c,e)}
    if r:=core.entity_map_get(&c.shown.owners,e);r!=nil {far_mark(c,r^)}
}

// Takes to look at again the references whose row of a table, or that of their proxy, changed.
@(private)
far_changes :: proc(c:^Far_Pass,table:^core.Table($T,$A),seen:^core.Seen) {
    changes:=core.changes(table,seen)
    if changes.all {c.all=true}
    if c.all {return}
    for e in changes.gone {far_touched(c,e)}
    for row in core.each_changed(table,&changes) {far_touched(c,core.entity_at(table,row))}
}

// A section that is not loaded and on shows the far mesh of its scene, beside
// its reference: under its parent, where it is. Its proxy goes when the
// section is on, when its scene has no far mesh and when it hangs elsewhere,
// and another takes its place in the same frame when the far mesh is another;
// one whose scene has another far mesh still being read keeps showing the one
// it has. Loaded, it stays as it is while its far mesh is to read.
@(private)
far_section_look :: proc(c:^Far_Pass,e:core.Entity) {
    shown:=c.shown
    section:=core.entity_map_get(&shown.sections,e)
    if section==nil {return}
    shown.looked+=1
    a:=c.app.assets
    reference,_:=core.get(c.references,e)
    mesh:=far_mesh(c.far,a,int(section.scene))
    if reference.loaded!={} && section.scene>=0 && c.far.scenes[section.scene].reading {
        if _,held:=core.entity_map_put(&shown.staying,e,true);!held {far_starved(c,e)}
    } else {
        core.entity_map_remove(&shown.staying,e)
    }
    shows:=far_shows(c.views,e,reference)
    pose,posed:=core.get(c.transforms,e)
    if !posed {pose=core.TRANSFORM_IDENTITY}
    above,_:=core.get(c.parents,e)
    if section.proxy!=core.NONE {
        renderer,_:=core.get(c.renderers,section.proxy)
        below,_:=core.get(c.parents,section.proxy)
        if shows && above.entity==below.entity && (renderer.mesh==mesh || mesh=={} && host.assets_loaded(a,renderer.mesh)) {
            // It follows its reference.
            if now,placed:=core.get(c.transforms,section.proxy);placed && now!=pose {core.edit(c.transforms,section.proxy)^=pose}
            return
        }
        far_proxy_drop(c,section)
    }
    if mesh=={} || !shows {return}
    commands:=core.commands_of(c.world)
    proxy:=core.commands_create(commands)
    if proxy!=core.NONE {core.prediction_fence_section(c.world)}
    if above.entity!=core.NONE {core.commands_add(commands,proxy,core.Parent{above.entity,above.order})}
    core.commands_add(commands,proxy,pose)
    core.commands_add(commands,proxy,render.Mesh_Renderer{mesh=mesh,shape=.None,shadows=true})
    core.commands_add(commands,proxy,scene.Section_Proxy{e})
}

@(step="frame",loops="game editor",after="scene_sections")
streaming_far :: proc(
    world:core.World_Ref,app:^host.App,references:^core.Table(scene.Scene_Reference,.Read),views:core.Ref(scene.Section_Views),
    transforms:^core.Table(core.Transform),parents:^core.Table(core.Parent,.Read),proxies:^core.Table(scene.Section_Proxy,.Read),renderers:^core.Table(render.Mesh_Renderer,.Read),
    far:^Streaming_Far,shown:^Streaming_Far_Shown,stays:^scene.Section_Stays,problems:^core.Problems,
) {
    if far==nil || shown==nil || app==nil || app.assets==nil {return}
    c:=Far_Pass{world=world,app=app,far=far,shown=shown,references=references,views=views.ptr,transforms=transforms,parents=parents,proxies=proxies,renderers=renderers,problems=problems}
    far_settle(far,app.assets,problems)
    came:=core.changes(references,&shown.references)
    shows:=core.changes(proxies,&shown.proxies)
    clear(&shown.dirty)
    if came.all || shows.all {
        // The rows are others: what it kept is of none of them.
        core.entity_map_clear(&shown.sections)
        core.entity_map_clear(&shown.owners)
        core.entity_map_clear(&shown.staying)
        slice.fill(shown.first[:],core.NONE)
        c.all=true
        for row in 0..<core.count(references) {far_reference_seen(&c,row)}
        for row in 0..<core.count(proxies) {far_proxy_seen(&c,row)}
    } else {
        at,left,r:=0,Far_Section{},core.NONE
        for e in core.entity_map_left(&shown.sections,references,came,&at,&left) {
            far_unlink(shown,left)
            core.entity_map_remove(&shown.staying,e)
            if left.proxy!=core.NONE {far_proxy_drop(&c,&left)}
        }
        for row in core.each_changed(references,&came) {far_reference_seen(&c,row)}
        at=0
        for e in core.entity_map_left(&shown.owners,proxies,shows,&at,&r) {
            if section:=core.entity_map_get(&shown.sections,r);section!=nil && section.proxy==e {
                section.proxy=core.NONE
                far_mark(&c,r)
            }
        }
        for row in core.each_changed(proxies,&shows) {far_proxy_seen(&c,row)}
    }
    far_warm(&c,came.written || len(came.gone)>0)
    // The references of the scenes whose far mesh, or whether it is to read, is another.
    scenes,behind:=core.log_since(far.changed,&shown.changed)
    c.all||=behind
    for at in scenes {
        if c.all || int(at)>=len(shown.first) {continue}
        for e:=shown.first[at];e!=core.NONE; {
            section:=core.entity_map_get(&shown.sections,e)
            if section==nil {break}
            after:=section.after
            far_mark(&c,e)
            e=after
        }
    }
    // What the editor shows of a section in its view.
    now:=views.ptr!=nil?views.ptr.items[:]:nil
    if !slice.equal(shown.views[:],now) {
        for v in shown.views {far_mark(&c,v.entity)}
        for v in now {far_mark(&c,v.entity)}
        clear(&shown.views)
        if _,no_room:=append(&shown.views,..now);no_room!=nil {clear(&shown.views)}
    }
    far_changes(&c,parents,&shown.parents)
    far_changes(&c,transforms,&shown.transforms)
    far_changes(&c,renderers,&shown.renderers)
    if c.all {
        for row in 0..<core.count(references) {far_section_look(&c,core.entity_at(references,row))}
    } else {
        slice.sort(shown.dirty[:])
        for row,i in shown.dirty {if i==0 || row!=shown.dirty[i-1] {far_section_look(&c,core.entity_at(references,int(row)))}}
    }
    for e in shown.staying.entities {scene.section_stay(stays,e)}
}

// Whether the section of reference e shows its far form: it is not loaded
// and on.
far_shows :: proc "contextless" (views:^scene.Section_Views,e:core.Entity,reference:scene.Scene_Reference) -> bool {
    return reference.scene!={} && (reference.loaded=={} || scene.section_wanted(views,e,reference)!=.Active)
}
