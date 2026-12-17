package scene

import "mirai:asset"
import "mirai:core"
import "mirai:host"
import "mirai:std/base"

// What a prefab placed, as the entities of a world hold it: the components
// asset declares. An instance a document keeps linked has Prefab_Member on
// every entity it placed; a copy spawned while the world runs, only
// Prefab_Instance on its root.

Prefab_Instance :: asset.Prefab_Instance
Prefab_Member :: asset.Prefab_Member

// What a prefab placed with this entity as its root, also while the entity is off.
prefab_instance :: proc(w:core.World_Ref,root:core.Entity) -> (instance:Prefab_Instance,found:bool) {
    table:=core.world_table_of(w,Prefab_Instance)
    if table==nil {return}
    value:=(^Prefab_Instance)(core.raw_find(core.raw(table),type_info_of(Prefab_Instance),root))
    if value==nil {return}
    return value^,true
}

// What an entity is a member of, also while the entity is off.
prefab_member :: proc(w:core.World_Ref,e:core.Entity) -> (member:Prefab_Member,found:bool) {
    table:=core.world_table_of(w,Prefab_Member)
    if table==nil {return}
    value:=(^Prefab_Member)(core.raw_find(core.raw(table),type_info_of(Prefab_Member),e))
    if value==nil {return}
    return value^,true
}

// The root of the instance that placed an entity, with its component; NONE
// for an entity no instance placed, or whose root is no longer one.
prefab_instance_of :: proc(w:core.World_Ref,e:core.Entity) -> (root:core.Entity,instance:Prefab_Instance,member:Prefab_Member) {
    found:bool
    if member,found=prefab_member(w,e);!found {return core.NONE,{},{}}
    if instance,found=prefab_instance(w,member.instance);!found {return core.NONE,{},{}}
    return member.instance,instance,member
}

// True for an instantiated prefab root, including rows staged by this call.
// Rendering and the simulation prepare their own resources independently.
ready :: proc(s:Spawner,entity:core.Entity) -> bool {
    c:=s.commands
    if c.entities==nil || c.info==nil || !core.alive(c.entities,entity) {return false}
    w:=core.world_ref(c.data,c.info)
    present :: proc(w:core.World_Ref,e:core.Entity,$T:typeid) -> bool {
        table:=core.world_table_of(w,T)
        if table==nil {return false}
        t:=core.raw(table)
        return core.raw_row(t,e)>=0 || core.raw_added(t,type_info_of(T),e)!=nil
    }
    return present(w,entity,Prefab_Instance) && !present(w,entity,Prefab_Pending)
}

Spawn_Ready :: struct {entity:core.Entity,prefab:base.Asset_Id}
Spawn_Failed :: struct {
    entity:core.Entity,
    prefab:base.Asset_Id,
    error:Error,
    cancelled:bool,
}

// A pending root's outcome is external input. The live world's transient forms keep
// it across restores, even when replay goes back before the call to spawn.
@(private)
Spawn_Completion :: struct {
    tick:u64,
    root:core.Entity,
    prefab:base.Asset_Id,
    error:Error,
    cancelled:bool,
}

spawns_history :: proc(w:core.World_Ref,ticks:int) {
    if forms:=core.world_storage_of(w,Prefab_Forms);forms!=nil {
        forms.history=u64(max(0,ticks))
    }
}

@(private)
spawn_completion :: proc(forms:^Prefab_Forms,e:core.Entity,
                         prefab:base.Asset_Id) -> ^Spawn_Completion {
    if forms==nil {return nil}
    #reverse for &item in forms.completions.items {
        if item.root==e && item.prefab==prefab {return &item}
    }
    return nil
}

@(private)
spawn_replay_pending :: proc(w:core.World_Ref,forms:^Prefab_Forms,e:core.Entity,
                             prefab:base.Asset_Id) -> bool {
    if forms==nil || len(forms.completions.items)==0 {return false}
    time:=core.world_storage_read_of(core.world_read(w),core.Time)
    if time.ptr==nil || !time.resimulating {return false}
    item:=spawn_completion(forms,e,prefab)
    return item!=nil && time.tick<=item.tick
}

@(storage)
Spawn_Events :: struct {
    ready:core.Events(Spawn_Ready),
    failed:core.Events(Spawn_Failed),
    waiting:[dynamic]Spawn_Ready, // pending roots survive here even if destroyed before settle
}

@(private) SPAWN_EVENTS_CAPACITY :: 4096

@(private)
spawn_emit :: proc(log:^core.Events($T),event:T) {
    if reserve(&log.items,SPAWN_EVENTS_CAPACITY)!=nil {log.lost+=1;return}
    core.events_push(log,event,SPAWN_EVENTS_CAPACITY)
}

@(private)
spawn_watch :: proc(events:^Spawn_Events,e:core.Entity,prefab:base.Asset_Id) -> bool {
    if events==nil {return true}
    if reserve(&events.waiting,SPAWN_EVENTS_CAPACITY)!=nil {return false}
    _,err:=append(&events.waiting,Spawn_Ready{e,prefab})
    return err==nil
}

// The root of a spawned copy whose prefab, or something it takes, was not
// loaded: it has only what its spawn and its spawner gave it until jobs read
// them, and then takes what its prefab places (scene_spawns).
@(component,description="A spawned copy that waits for its prefab to be read, and then takes what the prefab places.")
Prefab_Pending :: struct {
    prefab:base.Asset_Id `mirai:"readonly"`, // or the scene of a section, with member
    salt:base.Entity_Id `mirai:"readonly"`,   // of a member: the Id of the reference of its section
    member:base.Entity_Id `mirai:"readonly"`, // the Id in the world of the entity of the section it is a copy of (spawn_member); 0: a copy of the prefab
}

PREFAB_WARMS :: 4 // prefabs read for spawns at once, by application

PREFAB_PRELOADS :: 8 // prefabs a Prefab_Preload names

// Prefabs the game spawns while it runs, named by the scene so that it reads
// them, the prefabs they place and what those take while it loads, before its
// first tick: their spawns are whole at once. More than PREFAB_PRELOADS go on
// several entities.
@(component,description="Prefabs the game spawns while it runs, read with the scene, with the prefabs they place, before its first tick: their spawns are whole at once.")
Prefab_Preload :: struct {
    prefabs:[PREFAB_PRELOADS]base.Asset_Id `mirai:"kind=.prefab"`,
}

Prefab_Warm :: struct {
    prefab:base.Asset_Id,
    job:^Load_Job,
}

// The prefabs read in jobs for the spawns that wait for them, of every World
// of the application.
@(storage,life="host")
Prefab_Warms :: struct {
    items:[dynamic]Prefab_Warm,
    ended:u64, // changes when a job finishes its documents or releases its slot
}

prefab_warms_free :: proc(warms:^Prefab_Warms) {
    for w in warms.items {load_free(w.job)}
    delete(warms.items)
    warms^={}
}

// What the spawns that waited in a World leave once a load replaced its scene
// and they went with it: the reads under way stop, and the next spawn that
// waits is reported again. A World of the application whose spawns still
// wait begins its reads again.
spawns_forget :: proc(w:core.World_Ref,warms:^Prefab_Warms) {
    if forms:=core.world_storage_of(w,Prefab_Forms);forms!=nil {
        clear(&forms.reported)
        core.log_reset(&forms.completions)
    }
    if warms==nil || len(warms.items)==0 {return}
    for x in warms.items {load_free(x.job)}
    clear(&warms.items)
    warms.ended+=1
}

// Advance async prefab reads every frame even while paused; outside Play also place them.
@(step="frame",loops="game editor")
scene_spawns_warm :: proc(world:core.World_Ref,app:^host.App,warms:^Prefab_Warms,
                          problems:^core.Problems) {
    if app==nil || app.assets==nil || warms==nil {return}
    time:=core.world_storage_read_of(core.world_read(world),core.Time)
    playing:=time.ptr!=nil && time.ptr.playing
    if !playing {
        spawns_fill(world,app,warms,problems)
        return
    }
    for i:=len(warms.items)-1;i>=0;i-=1 {
        job:=warms.items[i].job
        before:=job.taken
        if !load_step(job,false) {
            if before<job.document_count && job.taken>=job.document_count {warms.ended+=1}
            continue
        }
        load_free(warms.items[i].job)
        unordered_remove(&warms.items,i)
        warms.ended+=1
    }
}

// Take completions after the begin-stage snapshot and before game logic and physics.
@(step="fixed",stage="input",loops="game editor")
scene_spawns :: proc(world:core.World_Ref,app:^host.App,warms:^Prefab_Warms,
                     problems:^core.Problems,time:core.Time) {
    if time.resimulating {
        spawns_place(world,app,nil,problems,false,nil,time)
    } else {
        spawns_fill(world,app,warms,problems)
    }
}

// A full batch leaves the root pending. The next completion frees a slot.
@(private)
spawn_warm :: proc(app:^host.App,warms:^Prefab_Warms,prefab:base.Asset_Id,member:bool) -> Error {
    if len(warms.items)>=PREFAB_WARMS {return .None}
    for x in warms.items {if x.prefab==prefab {return .None}}
    job,begun:=assets_warm_begin(app,{prefab},member)
    if begun!=.None {return begun}
    if _,err:=append(&warms.items,Prefab_Warm{prefab,job});err!=nil {
        load_free(job)
        return .Out_Of_Memory
    }
    return .None
}

// Moves the reads of prefabs on and gives each spawn that waits its prefab
// once it is read: the root takes what the prefab places but what it has. A
// prefab that does not place takes its root away, which a problem says. With
// all, it waits for every read: what the editor and agents spawn is whole
// when they answer.
spawns_fill :: proc(w:core.World_Ref,app:^host.App,warms:^Prefab_Warms,problems:^core.Problems,all:=false) {
    if app==nil || app.assets==nil || warms==nil {return}
    completed:[PREFAB_WARMS]base.Asset_Id
    count:=0
    for i:=len(warms.items)-1;i>=0;i-=1 {
        job:=warms.items[i].job
        before:=job.taken
        if !load_step(job,all) {
            if before<job.document_count && job.taken>=job.document_count {warms.ended+=1}
            continue
        }
        completed[count]=warms.items[i].prefab
        count+=1
        load_free(warms.items[i].job)
        unordered_remove(&warms.items,i)
        warms.ended+=1
    }
    time:=core.world_storage_read_of(core.world_read(w),core.Time)
    spawns_place(w,app,warms,problems,all,completed[:count],time.ptr!=nil?time.ptr^:{})
}

@(private)
spawns_place :: proc(w:core.World_Ref,app:^host.App,warms:^Prefab_Warms,problems:^core.Problems,
                    all:bool,completed:[]base.Asset_Id,time:core.Time) {
    if app==nil || app.assets==nil {return}
    a:=app.assets
    pendings:=core.world_table_of(w,Prefab_Pending)
    if pendings==nil {return}
    t:=core.raw(pendings)
    tracked:=core.world_storage_read_of(core.world_read(w),Spawn_Events).ptr
    watched:=tracked!=nil?len(tracked.waiting):0
    if core.raw_count(t)==0 && watched==0 {return}
    ids:=core.world_table_of(w,core.Id)
    forms:=core.world_storage_of(w,Prefab_Forms)
    // A spawn that waits is looked at when a read ended or the spawns that wait changed, not in every frame.
    if forms!=nil && !all && !time.resimulating {
        if !core.raw_reshaped(t,&forms.pending) && forms.ended==warms.ended &&
           watched<=core.raw_count(t) {return}
        forms.ended=warms.ended
    }
    // Reserve the terminal action before adding any rows, including the removal of
    // Prefab_Pending on success and destruction of the root on failure.
    es:=core.world_entities(w)
    count:=core.raw_count(t)
    if reserve(&t.pending,len(t.pending)+count)!=nil ||
       reserve(&es.doomed,len(es.doomed)+count)!=nil {
        core.report(problems,core.NONE,"scene.spawn","out of memory to finish pending prefabs")
        if forms!=nil {forms.pending={}}
        return
    }
    record:=forms!=nil && time.playing && !time.resimulating
    if record {
        log:=&forms.completions
        // Without a network history window, retain a full event buffer for local rewind.
        expired:=max(0,len(log.items)-SPAWN_EVENTS_CAPACITY)
        if forms.history!=0 {
            expired=0
            for item in log.items {
                if item.tick+forms.history>=time.tick {break}
                expired+=1
            }
        }
        if expired>0 {core.log_drop(log,expired)}
        if reserve(&log.items,len(log.items)+watched+count)!=nil {
            core.report(problems,core.NONE,"scene.spawn","out of memory for prefab history")
            forms.pending={}
            return
        }
    }
    events:=core.world_storage_of(w,Spawn_Events)
    if events!=nil {
        kept:=0
        for item in events.waiting {
            if core.alive(es,item.entity) {
                // The row pass below rebuilds only settled watches.
                if core.raw_row(t,item.entity)<0 &&
                   core.raw_added(t,type_info_of(Prefab_Pending),item.entity)!=nil {
                    events.waiting[kept]=item
                    kept+=1
                }
                continue
            }
            if record {
                outcome:=Spawn_Completion{time.tick,item.entity,item.prefab,.None,true}
                core.log_push(&forms.completions,outcome)
            }
            spawn_emit(&events.failed,Spawn_Failed{item.entity,item.prefab,.None,true})
            if forms!=nil {pending_forget(forms,item.prefab)}
        }
        base.truncate(&events.waiting,kept)
    }
    for row in 0..<count {
        root:=t.entities[row]
        pending:=(^Prefab_Pending)(core.raw_value(t,type_info_of(Prefab_Pending),row))^
        if !core.alive(es,root) {continue}
        prefab,member:=pending.prefab,pending.member!=0
        form:^Form
        entities:[]core.Entity
        loaded:bool
        error:Error
        if time.resimulating {
            item:=spawn_completion(forms,root,prefab)
            if item==nil || item.cancelled || item.tick!=time.tick {
                if member || spawn_watch(events,root,prefab) {continue}
                error=.Out_Of_Memory
            } else {error=item.error}
        }
        for warmed:=false;error==.None;warmed=true {
            if member {loaded=prefab_loaded(a,prefab,documents=true)} else {form,entities,loaded,error=prefab_form(forms,w,a,prefab)}
            if loaded || !all || warmed {break}
            warm_now(app,{prefab},member)
        }
        if !loaded && error==.None {
            // A completed read that left a document unavailable cannot make progress by retrying.
            finished:=all || time.resimulating
            for id in completed {finished||=id==prefab}
            error=finished?.Corrupt:spawn_warm(app,warms,prefab,member)
            if error==.None {
                if member || spawn_watch(events,root,prefab) {continue}
                error=.Out_Of_Memory
            }
        }
        if error==.None {
            if member {_,error=member_place(w,a,pending,root)}
            else {_,error=form_place(w,form,&a.types,{transient=ids==nil || core.raw_row(core.raw(ids),root)<0,fresh=true,documents=assets_documents(a),root=root},entities)}
        }
        if record {
            core.log_push(&forms.completions,Spawn_Completion{time.tick,root,prefab,error,false})
        }
        if error!=.None {
            name:[base.ASSET_ID_TEXT]u8
            core.report(problems,core.NONE,"scene.spawn","scene %s did not spawn: %s; open it in the editor and save it again, or spawn another",host.assets_name(a,prefab,&name),error_text(error))
            if !member && events!=nil {
                spawn_emit(&events.failed,Spawn_Failed{root,prefab,error,false})
            }
            core.destroy(es,root)
            if forms!=nil {pending_forget(forms,prefab)}
            continue
        }
        core.remove(pendings,root)
        if !member && events!=nil {spawn_emit(&events.ready,Spawn_Ready{root,prefab})}
        if forms!=nil {pending_forget(forms,prefab)}
    }
}
