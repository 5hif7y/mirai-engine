package foliage

import "core:math/linalg"
import "core:mem"
import "core:testing"
import "mirai:asset"
import "mirai:core"
import input "mirai:engine/input"
import scene "mirai:engine/scene"
import "mirai:std/base"
import mm "mirai:std/math"
import pcg "plugins:pcg/runtime"

// End-to-end proving test: a first-class Pcg_Layer_Kind.Authored layer feeds
// the foliage sink AND registers interactable instances through the unified
// scene.Interaction_Providers hook so entities and foliage instances share one
// focus/use/hold/event pipeline with zero steady-state allocations.
@(test)
authored_foliage_layer_emits_and_interacts_through_unified_scene_pipeline :: proc(t:^testing.T) {
    // 1. Prefab root scene.Interactable round-trip via prefab_interactable.
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    prefab:asset.Scene
    if !testing.expect_value(t,asset.scene_init(&prefab,&types,{0xab,0xcd}),asset.Error.None) {return}
    defer asset.scene_destroy(&prefab)
    prefab.doc.kind=asset.KIND_PREFAB
    asset.scene_entity_add(&prefab,1,0,"Mushroom")
    asset.scene_entity_add(&prefab,2,1,"Cap")
    root_item:=scene.Interactable{reach=3,mode=.Proximity,look_angle=30,hold_seconds=0.5,priority=1,sight=false,enabled=true}
    root_item.offset={0,0.5,0}
    asset.scene_set(&prefab,1,"Interactable",&root_item)
    prefab_bytes,perr:=asset.scene_bytes(&prefab);defer delete(prefab_bytes)
    if !testing.expect_value(t,perr,asset.Error.None) {return}
    pfile:asset.Asset
    if !testing.expect_value(t,asset.asset_open(&pfile,prefab_bytes),asset.Error.None) {return}
    defer asset.asset_close(&pfile)
    read_item,has_item:=prefab_interactable(&pfile,&types)
    testing.expect(t,has_item && read_item==root_item,"prefab_interactable reads root scene.Interactable")
    // Turned-off Interactable on root is ignored.
    asset.scene_component_turn(&prefab,1,base.name_hash("Interactable"),true)
    off_bytes,_:=asset.scene_bytes(&prefab);defer delete(off_bytes)
    off_file:asset.Asset
    if testing.expect_value(t,asset.asset_open(&off_file,off_bytes),asset.Error.None) {
        defer asset.asset_close(&off_file)
        _,off_has:=prefab_interactable(&off_file,&types)
        testing.expect(t,!off_has,"turned-off Interactable is ignored")
    }

    // 2. Unified entity + authored foliage interaction through scene.interaction_step.
    USE :: input.Action(2)
    DT :: f32(0.25)
    World :: struct {
        entities:core.Entities,
        foliages:core.Table(Foliage),
        graphs:core.Table(pcg.Pcg_Graph),
        worlds:core.Table(core.World_Transform),
        kept:core.Table(scene.Far_Kept),
        interactables:core.Table(scene.Interactable),
        actors:core.Table(scene.Interactor),
        states:core.Table(scene.Interaction_State),
        parents:core.Table(core.Parent),
        seats:core.Table(input.Seat),
        seat_state:input.Seats,
        runtime:input.Seat_States,
        events:scene.Interaction_Events,
        interactions:Foliage_Interactions,
        data:pcg.Pcg_Data,
        generated:pcg.Pcg_Generated,
    }
    w:=new(World);defer free(w)
    core.entities_init(&w.entities);defer core.entities_destroy(&w.entities)
    core.table_init(&w.foliages,"Foliage");defer core.table_destroy(&w.foliages)
    core.table_init(&w.graphs,"Pcg_Graph");defer core.table_destroy(&w.graphs)
    core.table_init(&w.worlds,"World_Transform");defer core.table_destroy(&w.worlds)
    core.table_init(&w.kept,"Far_Kept");defer core.table_destroy(&w.kept)
    core.table_init(&w.interactables,"Interactable");defer core.table_destroy(&w.interactables)
    core.table_init(&w.actors,"Interactor");defer core.table_destroy(&w.actors)
    core.table_init(&w.states,"Interaction_State");defer core.table_destroy(&w.states)
    core.table_init(&w.parents,"Parent");defer core.table_destroy(&w.parents)
    core.table_init(&w.seats,"Seat");defer core.table_destroy(&w.seats)
    defer core.value_free(&w.seat_state,type_info_of(input.Seats))
    defer core.value_free(&w.runtime,type_info_of(input.Seat_States))
    defer delete(w.events.items)
    defer foliage_interactions_destroy(&w.interactions)
    defer pcg.pcg_data_free(&w.data)
    defer pcg.pcg_generated_free(&w.generated)

    // Minimal World_Info exposing Foliage_Interactions so world_storage_read_of finds it.
    storage_info:=[1]core.Storage_Info{{
        name="Foliage_Interactions",
        type=typeid_of(Foliage_Interactions),
        info=type_info_of(Foliage_Interactions),
        offset=offset_of(World,interactions),
        place=.World,
    }}
    info:=core.World_Info{storages=storage_info[:]}

    // Authored plants in cells (0,0) and (2,0).
    MUSHROOM :: base.Asset_Id{0x11,0x22}
    SOURCE_ID :: base.Asset_Id{0x33,0x44}
    src:pcg.Pcg_Source
    pcg.source_init(&src)
    layer:=pcg.source_layer_add(&src,.Authored,.Macro)
    layer.asset=MUSHROOM
    c0,id_near,ok0:=pcg.source_point_add(&src,layer.id,{1.0,0,0},1,{1,1,1})
    turn:=mm.Quat(quaternion(x=0,y=1,z=0,w=0))
    _,id_far,ok1:=pcg.source_point_add(&src,layer.id,{70,0,0},turn,{3,1,1})
    testing.expect(t,ok0 && ok1 && pcg.source_compile(&src).kind==.None)
    append(&w.data.entries,pcg.Pcg_Data_Entry{id=SOURCE_ID,epoch=1,loads=1,source=src})

    // Foliage + Pcg_Graph entity, generated directly from cell_generate (no ground needed!).
    foliage_e:=core.create(&w.entities)
    core.add(&w.foliages,foliage_e,FOLIAGE_DEFAULT)
    core.add(&w.graphs,foliage_e,pcg.Pcg_Graph{source=SOURCE_ID})
    core.add(&w.worlds,foliage_e,core.World_Transform{transform={rotation=1,scale=1}})

    append(&w.generated.graphs,pcg.Generated_Graph{entity=foliage_e,cells=make([dynamic]pcg.Generated_Cell)})
    gen:=&w.generated.graphs[0]
    scratch:pcg.Pcg_Scratch
    testing.expect(t,pcg.scratch_init(&scratch))
    defer pcg.scratch_destroy(&scratch)
    placed0,placed2:[dynamic]pcg.Placed
    defer {delete(placed0);delete(placed2)}
    cin0:=pcg.Pcg_Cell_Input{source=&w.data.entries[0].source,coord=c0,ground={absent=true},paint=pcg.source_cell(&w.data.entries[0].source,c0),frame=1}
    cin2:=pcg.Pcg_Cell_Input{source=&w.data.entries[0].source,coord={2,0},ground={absent=true},paint=pcg.source_cell(&w.data.entries[0].source,{2,0}),frame=1}
    testing.expect(t,pcg.cell_generate(&cin0,&scratch,&placed0) && len(placed0)==1)
    testing.expect(t,pcg.cell_generate(&cin2,&scratch,&placed2) && len(placed2)==1)
    gcell0:=pcg.Generated_Cell{coord=c0,built=true,revision=1,placed=make([dynamic]pcg.Placed)}
    append(&gcell0.placed,..placed0[:])
    gcell2:=pcg.Generated_Cell{coord={2,0},built=true,revision=1,placed=make([dynamic]pcg.Placed)}
    append(&gcell2.placed,..placed2[:])
    append(&gen.cells,gcell0,gcell2)
    gen.revision+=1

    // Verify authored layer feeds foliage sink (looks_make + foliage_in_sphere).
    looks:[dynamic]Look;defer delete(looks)
    testing.expect(t,looks_make(&looks,&w.data.entries[0].source,FOLIAGE_DEFAULT,nil) && len(looks)==1)
    in_sphere:[dynamic]Foliage_Found;defer delete(in_sphere)
    core.entities_settle(&w.entities)
    core.table_settle(&w.foliages,&w.entities);core.table_settle(&w.graphs,&w.entities);core.table_settle(&w.worlds,&w.entities)
    testing.expect(t,foliage_in_sphere(&in_sphere,{0,0,0},5,core.ref(&w.data),core.ref(&w.generated),core.read(&w.foliages),core.read(&w.graphs),core.read(&w.worlds)))
    testing.expect(t,len(in_sphere)==1 && in_sphere[0].plant.id==id_near && in_sphere[0].asset==MUSHROOM)

    // Register interactable rule on the authored layer, plus a slightly farther scene.Interactable entity.
    plant_item:=scene.Interactable{reach=3,mode=.Proximity,look_angle=30,hold_seconds=0.5,priority=0,sight=false,enabled=true}
    foliage_interactable_set(&w.interactions,foliage_e,layer.id,plant_item)

    crate_e:=core.create(&w.entities)
    core.add(&w.worlds,crate_e,core.World_Transform{transform={position={2.0,0,0},rotation=1,scale=1}})
    core.add(&w.interactables,crate_e,scene.Interactable{reach=3,mode=.Proximity,sight=false,enabled=true})

    actor:=core.create(&w.entities)
    seat:=core.create(&w.entities)
    core.add(&w.actors,actor,scene.Interactor{action=USE})
    core.add(&w.seats,seat,input.Seat{body=actor})
    core.add(&w.worlds,actor,core.World_Transform{transform={rotation=1,scale=1}})
    core.entities_settle(&w.entities)
    core.table_settle(&w.foliages,&w.entities);core.table_settle(&w.graphs,&w.entities);core.table_settle(&w.worlds,&w.entities)
    core.table_settle(&w.interactables,&w.entities);core.table_settle(&w.actors,&w.entities);core.table_settle(&w.seats,&w.entities)
    input.input_seat_index(core.ref(&w.entities),core.read(&w.seats),&w.seat_state,nil)

    providers:scene.Interaction_Providers
    step :: proc(w:^World,info:^core.World_Info,providers:^scene.Interaction_Providers,seat:core.Entity,tick:u64,use:input.Action_State={},resimulating:=false) {
        st:=input.seat_runtime_edit(&w.runtime,seat)
        st.actions.count=u32(USE)+1
        st.actions.states[USE]=use
        foliage_interactions_update(
            &w.interactions,providers,core.ref(&w.data),core.ref(&w.generated),
            core.read(&w.foliages),core.read(&w.graphs),core.read(&w.worlds),core.read(&w.kept),
            nil,context.allocator,{tick=tick,resimulating=resimulating},
        )
        view:=scene.Interaction_View{
            aims={core.ref(&w.seat_state),core.ref(&w.runtime),core.read(&w.worlds),nil},
            parents=core.read(&w.parents),
            world={data=w,info=info,place=.World},
            providers=core.ref(providers),
        }
        scene.interaction_step(core.read(&w.interactables),core.read(&w.actors),&w.states,&w.events,view,{tick=tick,dt=DT,playing=true},nil)
        core.table_settle(&w.states,&w.entities)
    }

    // Tick 0: closer authored foliage plant (1m) beats crate entity (2m).
    step(w,&info,&providers,seat,0)
    st,focused:=core.get(&w.states,actor)
    testing.expect(t,focused && st.target==foliage_e && st.instance==id_near,"closer authored plant focused")
    resolved,res_ok:=foliage_interaction_find(core.ref(&w.interactions),st.target,st.instance)
    testing.expect(t,res_ok && resolved.plant=={foliage_e,c0,id_near} && resolved.layer==layer.id && resolved.asset==MUSHROOM)

    // Steady-state hold ticks allocate ZERO bytes and complete interaction!
    tracker:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker,context.allocator)
    defer mem.tracking_allocator_destroy(&tracker)
    {
        context.allocator=mem.tracking_allocator(&tracker)
        step(w,&info,&providers,seat,1,{down=true,pressed=true})
        step(w,&info,&providers,seat,2,{down=true},resimulating=true)
        step(w,&info,&providers,seat,3,{down=true})
    }
    testing.expect_value(t,tracker.total_allocation_count,i64(0))
    testing.expect_value(t,len(w.events.items),3)
    testing.expect(t,w.events.items[2]=={actor,foliage_e,id_near,.Completed})

    // Picking up (removing) the plant from cell (0,0) shifts focus seamlessly to crate entity (instance == 0).
    clear(&gen.cells[0].placed)
    gen.cells[0].revision+=1
    gen.revision+=1
    step(w,&info,&providers,seat,4)
    st,focused=core.get(&w.states,actor)
    testing.expect(t,focused && st.target==crate_e && st.instance==0,"after plant removal, focus shifts to crate entity")
    _,gone:=foliage_interaction_find(core.ref(&w.interactions),foliage_e,id_near)
    testing.expect(t,!gone,"removed plant no longer resolves")

    // The far plant's pivot stays in cell (2,0) while its interaction point is in (0,0).
    frame:=mm.Transform{rotation=mm.quat_axis_angle({0,1,0},90*mm.RAD_PER_DEG),scale={2,1,0.5}}
    core.edit(&w.worlds,foliage_e).transform=frame
    core.edit(&w.worlds,actor).position={0,0,-1.5}
    plant_item.offset,plant_item.mode,plant_item.reach={23,0,0},.Look,1
    foliage_interactable_set(&w.interactions,foliage_e,layer.id,plant_item)
    step(w,&info,&providers,seat,5)
    st,focused=core.get(&w.states,actor)
    testing.expect(t,focused && st.target==foliage_e && st.instance==id_far)
    resolved,res_ok=foliage_interaction_find(core.ref(&w.interactions),st.target,st.instance)
    testing.expect(t,res_ok && resolved.plant.coord=={2,0} && resolved.transform.scale=={6,1,0.5})
    pivot:=[3]f32{0,0,-140}
    testing.expect(t,linalg.length(resolved.transform.position-pivot)<1e-4)
    clear(&in_sphere)
    testing.expect(t,foliage_in_sphere(&in_sphere,pivot,1,core.ref(&w.data),core.ref(&w.generated),
        core.read(&w.foliages),core.read(&w.graphs),core.read(&w.worlds)))
    testing.expect(t,len(in_sphere)==1 && in_sphere[0]==resolved)
    {
        context.allocator=mem.tracking_allocator(&tracker)
        step(w,&info,&providers,seat,6)
    }
    testing.expect_value(t,tracker.total_allocation_count,i64(0))
}
