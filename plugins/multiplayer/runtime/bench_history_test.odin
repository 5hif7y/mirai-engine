package multiplayer

import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"
import "mirai:core"
import phys "plugins:physics/runtime"
import "mirai:engine/render"
import "mirai:host"
import "mirai:std/base"

// What the history of a client costs on a world the size of the demo: 139
// tables, 2.000 entities with some twenty thousand rows, 300 bodies of which
// 50 move, a level mesh of 20.000 triangles and 32 hulls. Every tick the
// history saves one of 32 slots. Every half second a
// correction goes back 15 ticks and runs them again, copying each.

@(private) NET_HISTORY_BENCH :: #config(NET_HISTORY_BENCH,false)
@(private) HISTORY_BENCH_ENTITIES :: 2000
@(private) HISTORY_BENCH_EXTRA :: 98
@(private) HISTORY_BENCH_SLOTS :: 32

@(private)
History_Bench_Row :: struct {a,b,c:[3]f32,d:u64,e:[2]f32}

@(private)
History_Bench_Table :: core.Table(History_Bench_Row)

// HISTORY_BENCH_EXTRA tables of one row: a world holds each table as a field with its own name.
@(private)
History_Bench_Extra :: struct {
    r00:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_00"`,
    r01:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_01"`,
    r02:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_02"`,
    r03:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_03"`,
    r04:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_04"`,
    r05:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_05"`,
    r06:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_06"`,
    r07:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_07"`,
    r08:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_08"`,
    r09:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_09"`,
    r10:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_10"`,
    r11:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_11"`,
    r12:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_12"`,
    r13:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_13"`,
    r14:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_14"`,
    r15:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_15"`,
    r16:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_16"`,
    r17:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_17"`,
    r18:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_18"`,
    r19:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_19"`,
    r20:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_20"`,
    r21:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_21"`,
    r22:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_22"`,
    r23:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_23"`,
    r24:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_24"`,
    r25:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_25"`,
    r26:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_26"`,
    r27:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_27"`,
    r28:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_28"`,
    r29:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_29"`,
    r30:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_30"`,
    r31:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_31"`,
    r32:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_32"`,
    r33:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_33"`,
    r34:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_34"`,
    r35:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_35"`,
    r36:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_36"`,
    r37:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_37"`,
    r38:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_38"`,
    r39:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_39"`,
    r40:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_40"`,
    r41:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_41"`,
    r42:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_42"`,
    r43:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_43"`,
    r44:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_44"`,
    r45:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_45"`,
    r46:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_46"`,
    r47:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_47"`,
    r48:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_48"`,
    r49:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_49"`,
    r50:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_50"`,
    r51:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_51"`,
    r52:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_52"`,
    r53:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_53"`,
    r54:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_54"`,
    r55:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_55"`,
    r56:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_56"`,
    r57:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_57"`,
    r58:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_58"`,
    r59:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_59"`,
    r60:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_60"`,
    r61:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_61"`,
    r62:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_62"`,
    r63:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_63"`,
    r64:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_64"`,
    r65:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_65"`,
    r66:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_66"`,
    r67:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_67"`,
    r68:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_68"`,
    r69:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_69"`,
    r70:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_70"`,
    r71:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_71"`,
    r72:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_72"`,
    r73:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_73"`,
    r74:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_74"`,
    r75:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_75"`,
    r76:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_76"`,
    r77:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_77"`,
    r78:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_78"`,
    r79:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_79"`,
    r80:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_80"`,
    r81:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_81"`,
    r82:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_82"`,
    r83:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_83"`,
    r84:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_84"`,
    r85:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_85"`,
    r86:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_86"`,
    r87:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_87"`,
    r88:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_88"`,
    r89:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_89"`,
    r90:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_90"`,
    r91:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_91"`,
    r92:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_92"`,
    r93:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_93"`,
    r94:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_94"`,
    r95:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_95"`,
    r96:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_96"`,
    r97:core.Table(History_Bench_Row) `mirai:"name=History_Bench_Row_97"`,
}

#assert(size_of(History_Bench_Extra)==HISTORY_BENCH_EXTRA*size_of(History_Bench_Table))

// Storages of plain data.
@(private)
History_Bench_Flat :: struct {words:[60][32]u64}

@(private)
@(test_world)
History_Bench_World :: struct {
    using world:Test_World,
    using net:Net_Test_Tables,
    using extra:History_Bench_Extra,
    flat:History_Bench_Flat,
}

@(private)
history_bench_init :: proc(w:^History_Bench_World,info:^core.World_Info) -> bool {
    if !net_test_init(w,info) {return false}
    w.settings={bodies=512,shapes=512,contacts=4096,joints=8,characters=4,hulls=64,meshes=4,heightfields=1}
    return true
}

// One of the extra tables, the last ones of the World.
@(private)
history_bench_extra :: proc(w:^History_Bench_World,info:^core.World_Info,k:int) -> ^History_Bench_Table {
    return cast(^History_Bench_Table)core.world_table_at(core.world_ref(w,info),&info.tables[len(info.tables)-HISTORY_BENCH_EXTRA+k])
}

@(private)
history_bench_world :: proc(w:^History_Bench_World,shared:^Net_Test_Shared,app:^host.App) {
    history_bench_init(w,shared.info)
    for i in 0..<HISTORY_BENCH_ENTITIES {
        e:=core.create(&w.entities)
        position:=[3]f32{f32(i%50)*2,0,f32(i/50)*2}
        core.add(&w.identities,e,core.Id{base.Entity_Id(i+1)})
        if i<300 {
            moving:=i>=250
            if moving {position.y=3}
            core.add(&w.transforms,e,core.Transform{position=position,rotation=1,scale={1,1,1}})
            rigid:=moving?phys.RIGID_BODY_DYNAMIC:phys.RIGID_BODY_STATIC
            rigid.mass=1
            core.add(&w.rigids,e,rigid)
            core.add(&w.colliders,e,phys.collider_box({0.5,0.5,0.5}))
            if moving {core.add(&w.values,e,Net_Test_Value{force=f32(i%7)-3})}
        } else {
            core.add(&w.transforms,e,core.Transform{position=position,rotation=1,scale={1,1,1}})
        }
        core.add(&w.worlds,e,core.World_Transform{})
        if i%4!=0 {core.add(&w.statics,e,render.Mesh_Renderer{shape=.Cube})}
        for k in 0..<HISTORY_BENCH_EXTRA {
            if (i+k)%10==0 {core.add(history_bench_extra(w,shared.info,k),e,History_Bench_Row{d=u64(i)})}
        }
    }
    core.settle(shared.info,w,nil)
    // The level and the hulls are colliders of meshes the application generates.
    if app.assets!=nil {
        vertices:=make([][3]f32,101*101)
        defer delete(vertices)
        indices:=make([]u32,100*100*6)
        defer delete(indices)
        for z in 0..<101 {for x in 0..<101 {vertices[z*101+x]={f32(x)-50,-1+f32((x*7+z*13)%5)*0.01,f32(z)-50}}}
        for z in 0..<100 {
            for x in 0..<100 {
                at:=(z*100+x)*6
                a:=u32(z*101+x)
                indices[at+0],indices[at+1],indices[at+2]=a,a+101,a+1
                indices[at+3],indices[at+4],indices[at+5]=a+1,a+101,a+102
            }
        }
        if level,made:=host.assets_mesh_generate(app.assets,{positions=vertices,indices=indices},options={no_lods=true,collision=true});made {
            e:=core.create(&w.entities)
            core.add(&w.transforms,e,core.TRANSFORM_IDENTITY)
            core.add(&w.statics,e,render.Mesh_Renderer{mesh=level})
            core.add(&w.colliders,e,phys.collider_mesh())
        }
        corners:=[4][3]f32{{0,0,0},{1,0,0},{0,1,0},{0,0,1}}
        faces:=[12]u32{0,2,1,0,1,3,0,3,2,1,2,3}
        for k in 0..<32 {
            tetra:=corners
            for &v in tetra {v*=1+f32(k)*0.01}
            hull,made:=host.assets_mesh_generate(app.assets,{positions=tetra[:],indices=faces[:]},options={no_lods=true,collision=true})
            if !made {continue}
            e:=core.create(&w.entities)
            core.add(&w.transforms,e,core.Transform{position={-60-2*f32(k),0,0},rotation=1,scale={1,1,1}})
            core.add(&w.statics,e,render.Mesh_Renderer{mesh=hull})
            core.add(&w.colliders,e,phys.collider_hull())
        }
    }
    core.settle(shared.info,w,nil)
    net_test_physics(w,shared,app)
}

@(private)
History_Bench_Cost :: struct {copies:int,seconds:f64}

@(private)
history_bench_add :: proc(cost:^History_Bench_Cost,started:time.Tick) {
    cost.copies+=1
    cost.seconds+=time.duration_seconds(time.tick_since(started))
}

@(private)
history_bench_micro :: proc(cost:History_Bench_Cost) -> f64 {return cost.copies>0?cost.seconds/f64(cost.copies)*1e6:0}

// Opt-in: mirai test plugins/multiplayer/runtime cost_of_the_history_of_a_client --release -define:NET_HISTORY_BENCH=true
@(test)
cost_of_the_history_of_a_client :: proc(t:^testing.T) {
    when !NET_HISTORY_BENCH {return}
    info,described:=test_info(t,History_Bench_World)
    if !described {return}
    defer test_info_destroy(&info)
    shared:=Net_Test_Shared{info=&info}
    defer phys.collider_meshes_free(&shared.colliders)
    assets:host.Assets
    if !testing.expect(t,host.assets_init(&assets,{root=base.test_folder(t,"history"),capacity=64})) {return}
    defer host.assets_destroy(&assets)
    app:=host.App{info=&info,allocator=context.allocator,tick_dt=1.0/60,shared=&shared,assets=&assets}
    defer {host.app_world_scratch_free(&app);delete(app.worlds)}
    world:=new(History_Bench_World)
    defer free(world)
    history_bench_world(world,&shared,&app)
    defer core.world_destroy(&info,.World,world)
    whole:=make([]History_Bench_World,HISTORY_BENCH_SLOTS)
    defer delete(whole)
    history:core.Prediction_History
    if !testing.expect(t,core.prediction_init(&history,&info,HISTORY_BENCH_SLOTS)) {return}
    defer core.prediction_destroy(&history)
    physics:=make([]phys.Physics_State,HISTORY_BENCH_SLOTS)
    defer delete(physics)
    for i in 0..<HISTORY_BENCH_SLOTS {
        history_bench_init(&whole[i],&info)
    }
    defer for i in 0..<HISTORY_BENCH_SLOTS {core.world_destroy(&info,.World,&whole[i])}
    defer for &state in physics {phys.physics_state_free(&state)}
    // Each tick copies its world whole to one ring and what changed to another, in turns.
    copies :: proc(t:^testing.T,info:^core.World_Info,world:^History_Bench_World,whole:^History_Bench_World,history:^core.Prediction_History,tick:int,measured:bool,full,part:^History_Bench_Cost) {
        for turn in 0..<2 {
            started:=time.tick_now()
            if (turn+tick)%2==0 {
                testing.expect(t,core.world_copy(info,whole,world))
                if measured {history_bench_add(full,started)}
            } else {
                testing.expect(t,core.prediction_save(history,tick%HISTORY_BENCH_SLOTS,core.world_ref(world,info)))
                if measured {history_bench_add(part,started)}
            }
        }
    }
    steady_whole,steady_changed,replay_whole,replay_changed,physics_cost:History_Bench_Cost
    bodies:=0
    for tick in 1..=600 {
        if tick%30==0 && tick>HISTORY_BENCH_SLOTS {
            start:=tick-15
            from:=start%HISTORY_BENCH_SLOTS
            if !testing.expect(t,host.app_prediction_restore(&app,world,&history,from)) {return}
            for again in start..<tick {
                core.world_storage_of(core.world_ref(world,&info),core.Time).tick=u64(again)
                slot:=again%HISTORY_BENCH_SLOTS
                copies(t,&info,world,&whole[slot],&history,again,again>=2*HISTORY_BENCH_SLOTS,&replay_whole,&replay_changed)
                net_test_physics(world,&shared,&app)
            }
        }
        core.world_storage_of(core.world_ref(world,&info),core.Time).tick=u64(tick)
        slot:=tick%HISTORY_BENCH_SLOTS
        copies(t,&info,world,&whole[slot],&history,tick,tick>=2*HISTORY_BENCH_SLOTS,&steady_whole,&steady_changed)
        started:=time.tick_now()
        testing.expect(t,phys.physics_state_copy(&physics[slot],&world.state))
        if tick>=2*HISTORY_BENCH_SLOTS {history_bench_add(&physics_cost,started)}
        net_test_physics(world,&shared,&app)
        bodies=int(world.state.world.state.body_high)
    }
    rows:=0
    for &table in info.tables {rows+=int((cast(^core.Raw_Table)(uintptr(world)+table.offset)).values.len)}
    fmt.printf("history of a client: %d tables, %d rows, %d bodies, ring of %d\n",len(info.tables),rows,bodies,HISTORY_BENCH_SLOTS)
    fmt.printf("| Copy of a tick | %.1f µs | %.1f µs |\n",history_bench_micro(steady_whole),history_bench_micro(steady_changed))
    fmt.printf("| Copy of a replayed tick | %.1f µs | %.1f µs |\n",history_bench_micro(replay_whole),history_bench_micro(replay_changed))
    fmt.printf("| Physics state, in both | %.1f µs | |\n",history_bench_micro(physics_cost))
}

// The bytes a whole copy of a table moves.
@(private)
history_bench_table_bytes :: proc(table:^core.Raw_Table,size:int) -> int {
    return table.values.len*size+len(table.entities)*size_of(core.Entity)+(len(table.stamps)+len(table.page_stamps)+len(table.turns))*size_of(u64)+len(table.off)+len(table.owners)*size_of(core.Row_Owner)+len(table.rows)*core.ROWS_PAGE*size_of(i32)
}

// What a correction costs on the same world, counted: the rows a reader of
// every table goes through after it, and the bytes it copies into the World
// (a table its readers read whole was copied whole; otherwise its rows read
// were copied) and into storages.
// Opt-in: mirai test plugins/multiplayer/runtime rows_and_bytes_of_a_rollback -define:NET_HISTORY_BENCH=true
@(test)
rows_and_bytes_of_a_rollback :: proc(t:^testing.T) {
    when !NET_HISTORY_BENCH {return}
    info,described:=test_info(t,History_Bench_World)
    if !described {return}
    defer test_info_destroy(&info)
    shared:=Net_Test_Shared{info=&info}
    defer phys.collider_meshes_free(&shared.colliders)
    assets:host.Assets
    if !testing.expect(t,host.assets_init(&assets,{root=base.test_folder(t,"rollback"),capacity=64})) {return}
    defer host.assets_destroy(&assets)
    app:=host.App{info=&info,allocator=context.allocator,tick_dt=1.0/60,shared=&shared,assets=&assets}
    defer {host.app_world_scratch_free(&app);delete(app.worlds)}
    world:=new(History_Bench_World)
    defer free(world)
    history_bench_world(world,&shared,&app)
    defer core.world_destroy(&info,.World,world)
    ref:=core.world_ref(world,&info)
    history:core.Prediction_History
    if !testing.expect(t,core.prediction_init(&history,&info,HISTORY_BENCH_SLOTS)) {return}
    defer core.prediction_destroy(&history)
    seen:=make([]core.Seen,len(info.tables))
    defer delete(seen)
    before:=make([]u8,size_of(History_Bench_World))
    defer delete(before)
    corrections,rows,whole_tables,table_bytes,storage_bytes,storage_differ,storage_pages:=0,0,0,0,0,0,0
    for tick in 1..=600 {
        if tick%30==0 && tick>HISTORY_BENCH_SLOTS {
            start:=tick-15
            from:=start%HISTORY_BENCH_SLOTS
            for &table,k in info.tables {_=core.raw_changes(core.world_table_at(ref,&table),&seen[k])}
            revisions:=world.storage_revisions
            copy(before,mem.ptr_to_bytes(world))
            if !testing.expect(t,host.app_prediction_restore(&app,world,&history,from)) {return}
            corrections+=1
            for &table,k in info.tables {
                raw:=core.world_table_at(ref,&table)
                c:=core.raw_changes(raw,&seen[k],true)
                read:=0
                for _ in core.raw_each_changed(raw,&c) {read+=1}
                rows+=read
                if c.all {
                    whole_tables+=1
                    table_bytes+=history_bench_table_bytes(raw,table.info.size)
                } else {table_bytes+=read*(table.info.size+size_of(u64))}
            }
            page:=-1
            for &storage,k in info.storages {
                if storage.place!=.World || world.storage_revisions[k]==revisions[k] {continue}
                storage_bytes+=storage.info.size
                // What a World copied by dirty pages of 4 KiB would copy of its inline bytes.
                after:=mem.ptr_to_bytes(world)
                for at in int(storage.offset)..<int(storage.offset)+storage.info.size {
                    if after[at]==before[at] {continue}
                    storage_differ+=1
                    if at>>12!=page {page=at>>12;storage_pages+=1}
                }
            }
            for again in start..<tick {
                core.world_storage_of(core.world_ref(world,&info),core.Time).tick=u64(again)
                slot:=again%HISTORY_BENCH_SLOTS
                testing.expect(t,core.prediction_save(&history,slot,ref))
                net_test_physics(world,&shared,&app)
            }
        }
        core.world_storage_of(core.world_ref(world,&info),core.Time).tick=u64(tick)
        slot:=tick%HISTORY_BENCH_SLOTS
        testing.expect(t,core.prediction_save(&history,slot,ref))
        net_test_physics(world,&shared,&app)
    }
    total:=0
    for &table in info.tables {total+=int(core.world_table_at(ref,&table).values.len)}
    fmt.printf("rollback of 15 ticks: %d tables, %d rows, %d corrections\n",len(info.tables),total,corrections)
    fmt.printf("| Rows read again | %d |\n| Tables read whole | %d |\n| Bytes into tables | %d |\n| Bytes into storages | %d |\n| Their bytes that differ | %d |\n| Their dirty pages of 4 KiB | %d |\n",rows/corrections,whole_tables/corrections,table_bytes/corrections,storage_bytes/corrections,storage_differ/corrections,storage_pages/corrections)
}
