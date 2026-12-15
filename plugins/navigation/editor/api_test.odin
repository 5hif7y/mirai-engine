package navigation_editor

import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:core"
import "mirai:editor"
import "mirai:editor/api"
import "mirai:editor/history"
import scene "mirai:engine/scene"
import erender "mirai:engine/render"
import "mirai:host"
import "mirai:project"
import "mirai:std/ai"
import "mirai:std/base"
import mm "mirai:std/math"
import nav "plugins:navigation/runtime"

@(private)
@(test_world,shared="Agent_Shared")
Agent_World :: struct {
    using world:Test_World,
    ids:core.Table(core.Id),
    references:core.Table(scene.Scene_Reference),
    worlds:core.Table(core.World_Transform),
    agents:core.Table(nav.Nav_Agent),
    paths:core.Table(nav.Nav_Path),
    fars:core.Table(nav.Nav_Far),
    navigation:nav.Navigation,
}

@(private)
Agent_Shared :: struct {run:core.By_World(nav.Navigation_Agents),problems:core.By_World(core.Problems),builds:core.By_World(nav.Navigation_Builds)}

// What the application keeps for the world of a test: its agents' routes and its problems.
@(private)
Agent_App :: struct {app:host.App,shared:Agent_Shared,run:nav.Navigation_Agents,problems:core.Problems,builds:nav.Navigation_Builds}

@(private)
agent_app_open :: proc(a:^Agent_App,world:^Agent_World) {
    a.app={info=test_world_info(world),shared=&a.shared,allocator=context.allocator}
    append(&a.app.worlds,host.World_Slot{data=world,generation=1})
    append(&a.shared.run.entries,core.By_World_Entry(nav.Navigation_Agents){world={0,1},value=&a.run})
    append(&a.shared.problems.entries,core.By_World_Entry(core.Problems){world={0,1},value=&a.problems})
    append(&a.shared.builds.entries,core.By_World_Entry(nav.Navigation_Builds){world={0,1},value=&a.builds})
}

@(private)
agent_app_close :: proc(a:^Agent_App) {
    core.entity_map_destroy(&a.run.routes)
    delete(a.shared.run.entries)
    delete(a.shared.problems.entries)
    delete(a.shared.builds.entries)
    delete(a.app.worlds)
}

// nav.status tells who asks for the meshes of each class and asks for nothing itself; a method
// that reads the meshes asks for them, which the builds take in their next tick.
@(test)
nav_status_lists_who_asks_and_reading_the_meshes_asks_for_them :: proc(t:^testing.T) {
    world:Agent_World
    if !test_world_init(t,&world) {return}
    defer test_world_destroy(&world)
    a:=new(Agent_App);defer free(a)
    agent_app_open(a,&world)
    defer agent_app_close(a)
    session:=editor.Session{info=test_world_info(&world),edit_world=&world,app=&a.app}
    world.navigation.ready,world.navigation.count=true,2
    world.navigation.classes[0].class=nav.NAVIGATION_SETTINGS_DEFAULT.classes[0]
    world.navigation.classes[1].class=nav.NAVIGATION_SETTINGS_DEFAULT.classes[1]
    a.builds.demand[.Surface]={.Agents,.Tools}
    asked :: proc(t:^testing.T,session:^editor.Session) -> Nav_Status_Result {
        result:Nav_Status_Result
        method:=api.Method{result_id=Nav_Status_Result}
        call:=api.Call{method=&method,result=&result,allocator=context.temp_allocator}
        status(session,&call)
        testing.expect(t,!call.failed,call.error.message)
        return result
    }
    result:=asked(t,&session)
    if !testing.expect_value(t,len(result.classes),2) {return}
    testing.expectf(t,len(result.classes[0].demand)==2 && result.classes[0].demand[0]=="Agents" && result.classes[0].demand[1]=="Tools","%v",result.classes[0].demand)
    testing.expect_value(t,len(result.classes[1].demand),0)
    testing.expect(t,!a.builds.tools)
    params:=Inspect_Params{limit=16}
    inspected:Nav_Inspect_Result
    method:=api.Method{params_id=Inspect_Params,result_id=Nav_Inspect_Result}
    call:=api.Call{method=&method,params=&params,result=&inspected,allocator=context.temp_allocator}
    inspect(&session,&call)
    testing.expect(t,!call.failed,call.error.message)
    testing.expect(t,a.builds.tools)
}

// An agent far from the players is off, with its rows: nav.agent finds it,
// says it is far and lists what is left of its route.
@(test)
nav_agent_tells_what_a_far_agent_does :: proc(t:^testing.T) {
    world:Agent_World
    if !test_world_init(t,&world) {return}
    defer test_world_destroy(&world)
    session:=editor.Session{info=test_world_info(&world),edit_world=&world}
    e:=core.create(&world.entities)
    core.add(&world.ids,e,core.Id{7})
    core.add(&world.agents,e,nav.NAV_AGENT_DEFAULT)
    path:=nav.NAV_PATH_DEFAULT
    path.state,path.goal=.Moving,{30,0,0}
    core.add(&world.paths,e,path)
    far:=nav.Nav_Far{count=2,next=1,speed=3,complete=true}
    far.route[0],far.route[1]={10,0,0},{30,0,0}
    core.add(&world.fars,e,far)
    test_world_settle(&world)
    core.disable(&world.agents,e);core.disable(&world.paths,e);core.disable(&world.fars,e)
    test_world_settle(&world)
    testing.expect(t,!core.has(&world.agents,e))
    params:Agent_Params;copy(params.entity[:],"0000000000000007")
    result:Nav_Agent_Result
    method:=api.Method{params_id=Agent_Params,result_id=Nav_Agent_Result}
    call:=api.Call{method=&method,params=&params,result=&result,allocator=context.temp_allocator}
    agent(&session,&call)
    testing.expect(t,!call.failed,call.error.message)
    testing.expectf(t,result.state=="Moving" && result.far,"%v",result)
    testing.expectf(t,len(result.corners)==1 && result.corners[0].position=={30,0,0},"%v",result.corners)
}

// The way a drive takes is the first corner past where the body stands, with
// what is left of it; little left, the drive goes on by itself.
@(test)
a_route_is_the_next_corner_and_what_is_left :: proc(t:^testing.T) {
    corners:=[3]ai.Nav_Corner{{position={0.1,0,0}},{position={4,0,0}},{position={4,0,3}}}
    route:=route_of(corners[:],{})
    testing.expect_value(t,route.state,editor.Route_State.Found)
    testing.expect_value(t,route.next,[3]f32{4,0,0})
    testing.expectf(t,abs(route.left-7)<1e-3,"%v",route.left)
    near:=[1]ai.Nav_Corner{{position={0.1,0,0}}}
    testing.expect_value(t,route_of(near[:],{}).state,editor.Route_State.None)
    testing.expect_value(t,route_of(nil,{}).state,editor.Route_State.None)
}

// An agent that failed, or stops short, says why: the problems navigation reported on it, and
// not those of others; one that walks a whole path has no note.
@(test)
nav_agent_notes_the_problems_of_a_failed_agent :: proc(t:^testing.T) {
    world:Agent_World
    if !test_world_init(t,&world) {return}
    defer test_world_destroy(&world)
    a:=new(Agent_App);defer free(a)
    agent_app_open(a,&world)
    defer agent_app_close(a)
    session:=editor.Session{info=test_world_info(&world),edit_world=&world,app=&a.app}
    failed,walking,other,short:=core.create(&world.entities),core.create(&world.entities),core.create(&world.entities),core.create(&world.entities)
    for e,i in ([]core.Entity{failed,walking,other,short}) {
        core.add(&world.ids,e,core.Id{base.Entity_Id(i+1)})
        core.add(&world.agents,e,nav.NAV_AGENT_DEFAULT)
        path:=nav.NAV_PATH_DEFAULT
        path.state=.Failed if e==failed else .Moving
        path.partial=e==short
        core.add(&world.paths,e,path)
    }
    test_world_settle(&world)
    core.report(&a.problems,failed,"navigation.goal_off_mesh","The goal is not near the mesh")
    core.report(&a.problems,failed,"physics.other","Not of navigation")
    core.report(&a.problems,other,"navigation.off_mesh","Not this agent")
    core.report(&a.problems,walking,"navigation.blocked","Blocked once, walks now")
    note :: proc(t:^testing.T,session:^editor.Session,id:string) -> string {
        params:Agent_Params;copy(params.entity[:],id)
        result:Nav_Agent_Result
        method:=api.Method{params_id=Agent_Params,result_id=Nav_Agent_Result}
        call:=api.Call{method=&method,params=&params,result=&result,allocator=context.temp_allocator}
        agent(session,&call)
        testing.expect(t,!call.failed,call.error.message)
        return result.note
    }
    text:=note(t,&session,"0000000000000001")
    testing.expectf(t,strings.has_prefix(text,"no path toward the goal") && strings.has_suffix(text,"; navigation.goal_off_mesh: The goal is not near the mesh"),"failed: %q",text)
    testing.expect_value(t,note(t,&session,"0000000000000002"),"")
    short_note:=note(t,&session,"0000000000000004")
    testing.expectf(t,strings.has_prefix(short_note,"its path ends short of the goal") && !strings.contains(short_note,"navigation."),"partial: %q",short_note)
}

// The overlay navigation of capture draws the mesh and the path of every agent, selected or not.
@(test)
the_navigation_overlay_draws_the_mesh_and_the_paths_of_the_agents :: proc(t:^testing.T) {
    world:Agent_World
    if !test_world_init(t,&world) {return}
    defer test_world_destroy(&world)
    a:=new(Agent_App);defer free(a)
    agent_app_open(a,&world)
    defer agent_app_close(a)
    session:=editor.Session{info=test_world_info(&world),edit_world=&world,app=&a.app}
    testing.expect_value(t,NAVIGATION_CAPTURE_DEFAULT.provider.name,"navigation")
    n:=&world.navigation
    mesh:=&n.classes[0].mesh
    if !testing.expect(t,ai.nav_mesh_init(mesh,{tile_width=8,climb=0.3,max_tiles=4})) {return}
    vertices:=[]mm.Vec3{{0,0,0},{8,0,0},{8,0,8},{0,0,8}}
    indices:=[]u32{0,1,2,0,2,3}
    tile,made:=ai.nav_tile_from_triangles({0,0},{{0,-100,0},{8,100,8}},vertices,indices)
    if !testing.expect(t,made && ai.nav_mesh_add_tile(mesh,tile)) {return}
    n.count,n.ready=1,true
    e:=core.create(&world.entities)
    core.add(&world.agents,e,nav.NAV_AGENT_DEFAULT)
    path:=nav.NAV_PATH_DEFAULT
    path.state,path.class,path.goal=.Moving,0,{7,0,7}
    core.add(&world.paths,e,path)
    test_world_settle(&world)
    ref,start,found:=ai.nav_find_nearest_any(mesh,{1,0,1},{0.5,1,0.5})
    if !testing.expect(t,found) {return}
    route,put:=core.entity_map_put(&a.run.routes,e,nav.Nav_Route{})
    if !testing.expect(t,put) {return}
    ai.nav_corridor_reset(&route.corridor,ref,start)
    route.corridor.target={7,0,7}
    storage:[4096]erender.Debug_Vertex
    lines:=erender.debug_lines_make(storage[:],depth_test=false)
    navigation_capture_draw(&session,core.world_ref(&world,test_world_info(&world)),&lines)
    edges,corridor,agent_path:=0,0,0
    for vertex in storage[:lines.count] {
        switch vertex.color {
        case mm.rgba8_pack(TILE_COLOR),mm.rgba8_pack(PORTAL_COLOR),mm.rgba8_pack(area_color(ai.NAV_AREA_WALKABLE,true)): edges+=1
        case mm.rgba8_pack(CORRIDOR_COLOR): corridor+=1
        case mm.rgba8_pack(AGENT_COLOR): agent_path+=1
        }
    }
    // The tile and the edges of its polygons, the outline of the corridor and the way to the goal.
    testing.expectf(t,edges>0 && corridor>0 && agent_path>0,"mesh %d, corridor %d, path %d",edges,corridor,agent_path)
    viewport:editor.Viewport
    selection:history.Selection
    defer delete(selection.entities)
    session.viewport,session.selection=&viewport,&selection
    view:=Nav_View{paths=true}
    defer nav_view_free(&view)
    extras:host.Frame_Extras
    navigation_view_lines(&session,&view,&extras)
    if !testing.expect(t,extras.debug_count==1) {return}
    count:=extras.debug[0].count
    testing.expect_value(t,count,corridor+agent_path)
    // Selecting a non-agent leaves all paths visible. A mesh contributes only its own lines.
    append(&selection.entities,core.create(&world.entities))
    other:=core.create(&world.entities)
    core.add(&world.paths,other,nav.Nav_Path{state=.Waiting,goal={2,0,4}})
    test_world_settle(&world)
    view.shown.meshes={0}
    extras.debug_count=0
    navigation_view_lines(&session,&view,&extras)
    testing.expect(t,extras.debug_count==2 && extras.debug[1].count==count+4)
    append(&selection.entities,e)
    extras.debug_count=0
    navigation_view_lines(&session,&view,&extras)
    testing.expect(t,extras.debug_count==2 && extras.debug[1].count==count)
}

@(test)
navigation_overlays_compose_and_stay_hidden_during_play :: proc(t:^testing.T) {
    world:Agent_World
    if !test_world_init(t,&world) {return}
    defer test_world_destroy(&world)
    world.navigation.ready,world.navigation.count=true,2
    defaults:=nav.NAVIGATION_SETTINGS_DEFAULT
    for &c,i in world.navigation.classes[:2] {c.class=defaults.classes[i]}
    viewport:editor.Viewport
    modes:editor.View_Modes
    session:=editor.Session{info=test_world_info(&world),edit_world=&world,
                            viewport=&viewport,view_modes=&modes}
    view:Nav_View
    navigation_view_modes(&session,&view)
    names:=[]string{"navigation","navigation.paths","navigation.Flier","navigation.Human.collision"}
    for name in names {testing.expect(t,editor.view_overlay_set(&session,name,true))}
    for play in ([]bool{false,true,false}) {
        session.mode=.Play if play else .Edit
        modes.count=0
        navigation_view_modes(&session,&view)
        for name in names {testing.expect(t,editor.view_overlay_enabled(&session,name)==!play)}
        testing.expect(t,view.paths==!play)
        if play {testing.expect(t,view.shown=={})} else {
            testing.expect(t,view.shown==Nav_Layers{meshes={0,1},collision={0}})
        }
    }
}

@(test)
baking_writes_and_maintains_sidecars_without_adding_entities :: proc(t:^testing.T) {
    world:Agent_World
    if !test_world_init(t,&world) {return}
    defer test_world_destroy(&world)
    root:=base.test_folder(t,"nav-editor")
    assets:host.Assets
    if !testing.expect(t,host.assets_init(&assets,{root=root,capacity=8})) {return}
    defer host.assets_destroy(&assets)
    a:=new(Agent_App)
    defer free(a)
    agent_app_open(a,&world)
    defer agent_app_close(a)
    a.app.assets=&assets
    selection:history.Selection
    defer delete(selection.entities)
    edits:history.Edits
    defer history.edits_free(&edits)
    viewport:editor.Viewport
    gui:=new(editor.Editor_Ui)
    defer free(gui)
    doc:=editor.Document{id={1,2}}
    doc.path_length=copy(doc.path[:],"maps/yard.scene")
    s:=editor.Session{info=test_world_info(&world),edit_world=&world,app=&a.app,document=&doc,
                      selection=&selection,edits=&edits,assets_root=root,headless=true,
                      viewport=&viewport,gui=gui}
    section_id:=base.Asset_Id{2,3}
    section:=core.create(&world.entities)
    core.add(&world.ids,section,core.Id{7})
    core.add(&world.references,section,scene.Scene_Reference{scene=section_id,
             loaded=section_id,state=.Active,extents={5,5,5}})
    core.add(&world.worlds,section,core.World_Transform{transform={rotation=1,scale=1}})
    test_world_settle(&world)
    section_scene:asset.Scene
    asset.scene_init(&section_scene,&assets.types,section_id)
    defer asset.scene_destroy(&section_scene)
    data,err:=asset.scene_bytes(&section_scene,context.temp_allocator)
    if !testing.expect(t,err==.None) {return}
    testing.expect(t,asset.registry_memory_set(&assets.registry,"room.scene",data)==.None)
    n:=&world.navigation
    n.ready,n.count=true,1
    n.classes[0].class=nav.NAVIGATION_SETTINGS_DEFAULT.classes[0]
    count:=len(world.entities.generation)
    history.edits_rebase(&edits,test_world_ref(&world))
    for path,i in ([]string{"maps/yard.navmesh","room.navmesh"}) {
        owner:=doc.id
        if i==1 {doc.sections.edit=section;owner=section_id}
        result:Nav_Bake_Result
        method:=api.Method{result_id=Nav_Bake_Result}
        call:=api.Call{method=&method,result=&result,allocator=context.temp_allocator}
        bake_call(&s,&call)
        if !testing.expect(t,!call.failed,call.error.message) {return}
        testing.expect(t,result.asset==nav.navmesh_id(owner) && result.path==path)
        file,found:=asset.registry_find(&assets.registry,result.asset)
        testing.expect(t,found && file.path==path && file.kind==nav.NAVMESH_KIND)
        testing.expect_value(t,len(world.entities.generation),count)
    }
    kept:Nav_Bake_Kept
    n.classes[0].config.cell_size=0.25
    n.revision+=1
    navigation_bake_keep(&s,&kept)
    for owner in ([]base.Asset_Id{doc.id,section_id}) {
        file:asset.Asset
        id:=nav.navmesh_id(owner)
        if !testing.expect(t,host.assets_file(&assets,id,nav.NAVMESH_KIND,&file)==.None) {return}
        defer asset.asset_close(&file)
        classes,error:=asset.asset_rows(&file,&assets.types,"classes","",nav.Bake_Class)
        testing.expect(t,error==.None && len(classes)==1 && classes[0].config.cell_size==0.25)
    }
    testing.expect_value(t,len(edits.steps),2)
}
