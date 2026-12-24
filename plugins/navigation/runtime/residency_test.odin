package navigation

import "base:runtime"
import "core:math/linalg"
import "core:testing"
import "mirai:asset"
import "mirai:core"
import volume "mirai:engine/volume"
import scene "mirai:engine/scene"
import "mirai:host"
import "mirai:std/ai"
import "mirai:std/base"
import mm "mirai:std/math"

// In a run, the tiles build only within the reach of the sources of the
// navigation: the simulation sources with Navigation_Settings.resident, and
// each Nav_Source with its own distance or, without one, resident. With no
// reach, a Nav_Source that reaches everywhere, or in the editor, every tile
// builds.
@(test)
tiles_build_in_a_run_only_within_the_reach_of_the_sources_of_the_navigation :: proc(t:^testing.T) {
    Mark :: struct {position:[3]f32,distance:f32}
    Case :: struct {
        name:string,
        resident:f32,
        simulation:[]Mark,
        marks:[]Mark,
        playing:bool,
        reaches:[]Mark, // where tiles build and how far; none: everywhere
    }
    corner:=[]Mark{{{-26,0,-26},0}}
    other:=[]Mark{{{26,0,26},10}}
    other_resident:=[]Mark{{{26,0,26},0}}
    radius:=NAVIGATION_SETTINGS_DEFAULT.resident
    testing.expect(t,radius==128)
    edge:=[]Mark{{{-radius,0,0},0}}
    cases:=[]Case{
        {"bounded by default",radius,edge,nil,true,{{{-radius,0,0},radius}}},
        {"default without a source",radius,nil,nil,true,nil},
        {"no reach: everywhere",0,corner,nil,true,nil},
        {"resident around the simulation source",10,corner,nil,true,{{{-26,0,-26},10}}},
        {"a Nav_Source with a distance of its own",0,corner,other,true,{{{26,0,26},10}}},
        {"a Nav_Source without one takes resident",10,corner,other_resident,true,{{{-26,0,-26},10},{{26,0,26},10}}},
        {"a Nav_Source that reaches everywhere",0,corner,other_resident,true,nil},
        {"the editor builds everything",10,corner,nil,false,nil},
    }
    for c in cases {
        f:=nav_fixture(t)
        nav_test_box(f,{0,-0.5,0},{30,0.5,30})
        f.nav_settings.resident=c.resident
        f.time.playing=c.playing
        for source,i in c.simulation {f.sources.items[i]={position=source.position}}
        f.sources.count=len(c.simulation)
        for mark in c.marks {
            e:=core.create(&f.entities)
            core.add(&f.nav_sources,e,Nav_Source{mark.distance})
            core.add(&f.worlds,e,core.World_Transform{transform={position=mark.position,rotation=1,scale=1}})
        }
        nav_test_step(f,200)
        if !testing.expectf(t,f.nav.count>0,"%s: no meshes",c.name) {continue}
        cl:=&f.nav.classes[0]
        built:=0
        near:=make([]int,len(c.reaches),context.temp_allocator)
        for &tile in cl.mesh.tiles {
            if !tile.used {continue}
            built+=1
            if len(c.reaches)==0 {continue}
            rect:=ai.nav_tile_rect(cl.config,tile.data.coord)
            within:=false
            for reach,i in c.reaches {
                away:=scene.box_distance(rect.min,rect.max,reach.position)
                if away<=reach.distance+1e-3 {within=true;near[i]+=1}
            }
            testing.expectf(t,within,"%s: tile %v built beyond every reach",c.name,tile.data.coord)
        }
        if len(c.reaches)==0 {
            testing.expectf(t,cl.pending==0 && built>=64,"%s: %d tiles built, %d left",c.name,built,cl.pending)
        } else {
            testing.expectf(t,cl.pending>0,"%s: tiles beyond the reaches wait",c.name)
            for count,i in near {testing.expectf(t,count>0,"%s: no tile built near %v",c.name,c.reaches[i].position)}
            // Still, the marks out of reach are not looked at again; a source that moves builds where it goes.
            looked:=f.builds.looked
            for _ in 0..<8 {
                if len(c.simulation)>0 {f.sources.items[0].position.x+=0.001}
                nav_test_step(f)
            }
            testing.expectf(t,f.builds.looked==looked,"%s: %d marks looked at within the movement deadband",c.name,f.builds.looked-looked)
            if len(c.simulation)>0 && c.resident>0 {
                f.sources.items[0].position={0,0,0}
                nav_test_step(f,100)
                _,_,found:=ai.nav_find_nearest_any(&cl.mesh,{0,0,0},{1,2,1})
                testing.expectf(t,found,"%s: the mesh builds where the source went",c.name)
            }
        }
        testing.expectf(t,f.problems.count==0,"%s: %v",c.name,core.problems_list(&f.problems))
    }
}

@(test)
only_a_loaded_tile_stays_between_the_load_and_removal_radii :: proc(t:^testing.T) {
    for c in ([]struct {setting,outer:f32}{{0,160},{128,160},{192,192}}) {
        f:=nav_fixture(t)
        f.time.playing=true
        f.nav_settings.resident_remove=c.setting
        f.sources.count=1
        nav_test_box(f,{3,-0.5,3},{2,0.5,2})
        inner:=f.nav_settings.resident
        salt:u32
        for point in ([]struct {distance:f32,present:bool}{
            {inner+1,false},{inner,true},{inner+1,true},{inner-1,true},{c.outer,true},
            {c.outer+1,false},{c.outer,false},{inner,true},
        }) {
            f.sources.items[0].position={-point.distance,0,3}
            nav_test_step(f,12)
            tile:=ai.nav_mesh_tile_at(&f.nav.classes[0].mesh,{0,0})
            if !testing.expectf(t,(tile!=nil)==point.present,"remove %g, distance %g",
                                c.setting,point.distance) {return}
            if tile==nil {continue}
            if salt==0 {salt=tile.salt}
            testing.expect(t,(tile.salt==salt)==(f.nav.stats.dropped==0))
        }
        testing.expect(t,f.nav.stats.dropped==1 && f.nav.stats.built==2 && f.problems.count==0)
    }
}

@(test)
trimmed_tiles_return_from_the_bake_on_the_same_tick_in_replay :: proc(t:^testing.T) {
    for by_path in ([2]bool{false,true}) {
        f:=nav_fixture(t)
        nav_test_box(f,{3,-0.5,3},{2,0.5,2})
        nav_test_settled(t,f)
        assets:host.Assets
        if !testing.expect(t,host.assets_init(&assets,{root=base.test_folder(t,"nav-residency"),capacity=8})) {return}
        defer host.assets_destroy(&assets)
        f.root.scene={3,4}
        bytes,err:=bake_bytes(&f.nav,navmesh_id(f.root.scene),&assets.types,allocator=context.temp_allocator)
        if !testing.expect_value(t,err,asset.Error.None) {return}
        if !testing.expect_value(t,asset.registry_memory_set(&assets.registry,"root.navmesh",bytes),asset.Error.None) {return}
        navigation_free(&f.nav)
        f.app.assets=&assets
        f.time.playing=true
        f.sources.count=1
        nav_test_settled(t,f)
        testing.expect(t,nav_test_tiles(&f.nav)==1 && f.nav.stats.built==0)
        f.sources.items[0].position={-161,0,3}
        nav_test_step(f)
        f.sources.items[0].position={-129,0,3}
        nav_test_step(f)
        testing.expect(t,nav_test_tiles(&f.nav)==0 && f.nav.stats.dropped==1)
        if by_path {
            walker:=core.create(&f.entities)
            core.add(&f.worlds,walker,core.World_Transform{transform={position={2,0,3},rotation=1,scale=1}})
            core.add(&f.paths,walker,Nav_Path{goal={4,0,3},state=.Waiting})
        } else {f.sources.items[0].position={-127,0,3}}
        nav_test_settle(f)
        f.sync_check.on=true
        snapshot:=new(Nav_World)
        defer free(snapshot)
        if !test_world_init(t,snapshot) {return}
        defer test_world_destroy(snapshot)
        if !testing.expect(t,test_world_copy(snapshot,&f.w)) {return}
        live:u64
        for replay in ([2]bool{false,true}) {
            if replay && !testing.expect(t,test_world_copy(&f.w,snapshot)) {return}
            f.time.resimulating=replay
            nav_test_step(f)
            testing.expect(t,nav_test_tiles(&f.nav)==1 && f.nav.classes[0].pending==0)
            testing.expect_value(t,f.nav.stats.built,0)
            hash:=core.world_state_hash(&f.w,test_world_info(&f.w))
            if replay {testing.expect_value(t,hash,live)} else {live=hash}
        }
        testing.expect_value(t,f.problems.count,0)
    }
}

// With every other tile built, an agent on ground that is not loaded waits for its tile, and one whose
// goal is there walks to the edge of what is built, with no problem; both arrive once it loads.
@(test)
agents_wait_for_the_mesh_of_ground_that_is_not_loaded :: proc(t:^testing.T) {
    for start in ([2]f32{20,-20}) {
        f:=nav_fixture(t)
        nav_test_box(f,{0,-0.5,0},{30,0.5,6})
        bounds:=core.create(&f.entities)
        core.add(&f.transforms,bounds,core.Transform{{},1,{1,1,1}})
        core.add(&f.bounds,bounds,Nav_Bounds{})
        core.add(&f.volumes,bounds,volume.box({29,4,5}))
        f.time.playing=true
        nav_test_step(f)
        append(&f.unloaded,mm.Aabb{{f.nav.classes[0].mesh.tile_width,-1000,-1000},{1000,1000,1000}})
        core.push(&f.ground.unloaded,mm.Aabb{})
        e:=agents_test_walker(f,{start,0,0})
        for i in 0..<900 {
            if i%60==0 {nav_move_to(&f.nav_requests,e,{22,0,0})}
            if i==420 {
                testing.expect(t,f.nav.classes[0].pending==0 && f.builds.paged[0].count>0)
                clear(&f.unloaded)
                core.push(&f.ground.unloaded,mm.Aabb{})
            }
            agents_test_step(f)
        }
        pose,_:=core.get(&f.worlds,e)
        testing.expectf(t,linalg.distance(pose.position.xz,[2]f32{22,0})<0.5,"from %v it is at %v",start,pose.position)
        testing.expectf(t,f.problems.count==0,"from %v: %v",start,core.problems_list(&f.problems))
    }
}

// An agent whose goal is on tiles not built yet walks to the edge of what is
// built toward it, with a partial path, waits there without arriving, and
// goes on to its goal once they are built. Tiles on its way build beyond the
// reach of every source of the navigation; those off its way do not.
@(test)
an_agent_walks_to_the_edge_of_what_is_built_and_on_as_the_rest_arrives :: proc(t:^testing.T) {
    Case :: struct {
        name:string,
        floor:[3]f32,    // half its size, with its near side at z 0
        unloaded:bool,   // the collision around the goal is not loaded until the agent waits at the edge
        reach:f32,       // of a Nav_Source where the agent starts; 0: none
    }
    cases:=[]Case{
        {"its goal on tiles that wait for their collision",{30,0.5,1.5},true,0},
        {"its goal beyond the reach of every source",{30,0.5,12},false,8},
    }
    from,to:=mm.Vec3{-26,0,1.5},mm.Vec3{26,0,1.5}
    for c in cases {
        f:=nav_fixture(t)
        nav_test_box(f,{0,-0.5,c.floor.z},c.floor)
        if c.unloaded {
            append(&f.unloaded,mm.Aabb{{4,-1,-1},{31,3,4}})
            core.push(&f.ground.unloaded,mm.Aabb{})
        }
        if c.reach>0 {
            mark:=core.create(&f.entities)
            core.add(&f.nav_sources,mark,Nav_Source{c.reach})
            core.add(&f.transforms,mark,core.Transform{from,1,{1,1,1}})
        }
        e:=agents_test_walker(f,from)
        nav_test_settle(f)
        nav_move_to(&f.nav_requests,e,to)
        arrived,stopped_short:=false,false
        edge:=false // it walked a partial path while its goal was not on the mesh
        for _ in 0..<900 {
            agents_test_step(f)
            clear(&f.ground.unloaded.items)
            for event in f.nav_events.items {
                arrived|=event.entity==e && event.kind==.Arrived
                stopped_short|=event.entity==e && event.kind==.Arrived_Partial
            }
            p,_:=core.get(&f.paths,e)
            pose,_:=core.get(&f.worlds,e)
            if f.nav.count>0 && p.state==.Moving && p.partial && pose.position.x>from.x+2 {
                _,_,on:=ai.nav_find_nearest_any(&f.nav.classes[0].mesh,to,{1,2,1})
                edge||=!on
            }
            if arrived {break}
        }
        p,_:=core.get(&f.paths,e)
        pose,_:=core.get(&f.worlds,e)
        if c.unloaded {
            testing.expectf(t,edge && !arrived && p.state==.Moving && p.partial && p.goal==to && pose.position.x>-10,
                "%s: it is %v at %v, partial %v",c.name,p.state,pose.position,p.partial)
            clear(&f.unloaded)
            core.push(&f.ground.unloaded,mm.Aabb{})
            for _ in 0..<900 {
                agents_test_step(f)
                clear(&f.ground.unloaded.items)
                if p,_=core.get(&f.paths,e);p.state==.Arrived {arrived=true;break}
            }
            pose,_=core.get(&f.worlds,e)
        }
        testing.expectf(t,arrived && p.state==.Arrived && !p.partial && linalg.distance(pose.position.xz,to.xz)<0.5,
            "%s: it is %v at %v",c.name,p.state,pose.position)
        testing.expectf(t,!stopped_short,"%s: it arrived short of its goal while tiles built",c.name)
        if c.reach>0 {
            cl:=&f.nav.classes[0]
            for &tile in cl.mesh.tiles {
                if !tile.used {continue}
                rect:=ai.nav_tile_rect(cl.config,tile.data.coord)
                testing.expectf(t,rect.min.z<from.z+c.reach,"%s: tile %v off its way and beyond the reach built",c.name,tile.data.coord)
            }
        }
        testing.expectf(t,f.problems.count==0,"%s: %v",c.name,core.problems_list(&f.problems))
    }
}

@(test)
a_rebaked_sidecar_waits_for_its_own_adoption :: proc(t:^testing.T) {
    f:=nav_fixture(t)
    nav_test_box(f,{3,-0.5,3},{2,0.5,2})
    nav_test_settled(t,f)
    assets:host.Assets
    if !host.assets_init(&assets,{root=base.test_folder(t,"rebake"),capacity=8}) {testing.fail(t);return}
    defer host.assets_destroy(&assets)
    f.app.assets=&assets
    id:=navmesh_id({4,5})
    bytes,err:=bake_bytes(&f.nav,id,&assets.types,allocator=context.temp_allocator)
    if !testing.expect_value(t,err,asset.Error.None) {return}
    f.root.scene={4,5}
    first:^Bake_File
    for i in 0..<2 {
        testing.expect_value(t,asset.registry_memory_set(&assets.registry,"source.navmesh",bytes),asset.Error.None)
        if i==1 {for &file in assets.registry.files {if file.id==id {file.time+=1;assets.registry.revision+=1}}}
        testing.expect(t,bake_file(&f.builds,id,&f.app)==nil)
        bake_load(&f.nav,&f.builds,id,&f.app,&f.problems,false)
        testing.expect_value(t,f.problems.count,0)
        host.app_content_adopt(&f.app)
        held:=bake_file(&f.builds,id,&f.app)
        testing.expect(t,held!=nil && held!=first && held.open)
        if held!=nil {testing.expect_value(t,held.asset.allocator.procedure,runtime.heap_allocator().procedure)}
        first=held
        made:=f.nav.made
        nav_test_step(f)
        if i==1 {testing.expect(t,f.nav.made>made,"active tiles from the earlier bake were retired")}
    }
}
