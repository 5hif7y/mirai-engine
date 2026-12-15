package vfx

import "core:math/linalg"
import "core:testing"
import "mirai:core"
import volume "mirai:engine/volume"
import mm "mirai:std/math"
import "plugins:vfx/runtime/effect"

// What particle_fields of particles.slang finds of the gravity at p, a place
// relative to the origin of the frame.
@(private="file")
fields_gravity :: proc(f:Gpu_Fields,p:[3]f32) -> [3]f32 {
    weight :: proc(v:volume.Gpu_Volume,p:[3]f32,outlines:^volume.Gpu_Outlines) -> f32 {
        if v.kind.x==0 {return 1}
        if v.kind.x==5 {return 0}
        local:[3]f32
        for row,i in v.to_local {local[i]=row.x*p.x+row.y*p.y+row.z*p.z+row.w}
        boxed:=v.kind.x==1 || v.kind.x==4
        depth:=boxed?min(v.shape.x-abs(local.x),v.shape.y-abs(local.y),v.shape.z-abs(local.z)):v.shape.x-linalg.length(local)
        if depth<0 {return 0}
        if v.kind.x==4 {
            loop:[volume.VOLUME_OUTLINE_POINTS]mm.Path_Point
            for &q,k in loop[:v.kind.w] {
                at:=v.kind.z+u32(k)
                row:=outlines.rows[at>>1]
                q.position.xz=at&1!=0?row.zw:row.xy
            }
            depth=min(mm.loop_depth(loop[:v.kind.w],local.x,local.z),v.shape.y-abs(local.y))
            if depth<0 {return 0}
        }
        return v.shape.w>0?min(depth/v.shape.w,1):1
    }
    value:=f.fallback.xyz
    g:=f.gravity
    for i in 0..<g.count.x {
        w:=weight(g.volumes[i],p,&g.outlines)
        if w<=0 {continue}
        by:=g.pulls[i].xyz
        if g.centers[i].x!=0 {
            to:=g.pulls[i].xyz-p
            distance:=linalg.length(to)
            strength:=g.centers[i].y
            if surface:=g.centers[i].z;surface>0 {strength*=distance>surface?surface*surface/(distance*distance):distance/surface}
            by=distance>1e-4?to/distance*strength:{}
        }
        if g.volumes[i].kind.y!=0 {value+=by*w} else {value+=(by-value)*w}
    }
    return value
}

@(private)
@(test_world)
Fields_World :: struct {
    using world:Test_World,
    gravities:core.Table(volume.Gravity),
    winds:core.Table(volume.Wind),
    volumes:core.Table(volume.Volume),
    worlds:core.Table(core.World_Transform),
    splines:core.Table(volume.Spline),
}

// The particles fall with the gravity the bodies fall with, from the same
// fields, far from the centre of the world too: the level, a planet in its
// sphere, a room that adds a push and an L-shaped room whose notch takes none.
@(test)
particles_take_the_gravity_of_their_place_as_the_bodies :: proc(t:^testing.T) {
    w:Fields_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    place :: proc(w:^Fields_World,g:volume.Gravity,v:Maybe(volume.Volume),position:[3]f32,rotation:=mm.QUAT_IDENTITY,outline:=volume.Spline{}) {
        e:=core.create(&w.entities)
        if outline.count>0 {core.add(&w.splines,e,outline)}
        core.add(&w.gravities,e,g)
        if v,ok:=v.?;ok {core.add(&w.volumes,e,v)}
        core.add(&w.worlds,e,core.World_Transform{transform={position=position,rotation=rotation,scale=1}})
        test_world_settle(w)
    }
    place(&w,volume.GRAVITY_DEFAULT,nil,{})
    place(&w,{pull=.Center,acceleration=5,radius=2,zone={blend=2,priority=1}},volume.sphere(10),{10040,0,0})
    place(&w,{acceleration=3,zone={priority=2,mode=.Add}},volume.box({4,4,4}),{10020,0,0},mm.quat_axis_angle({0,0,1},mm.PI/2))
    l:=volume.Spline{count=6,points={0={position={-4,0,-4}},1={position={4,0,-4}},2={position={4,0,0}},3={position={0,0,0}},4={position={0,0,4}},5={position={-4,0,4}}}}
    place(&w,{acceleration=2,zone={blend=1,priority=3,mode=.Add}},volume.outline(4),{10000,0,0},mm.quat_axis_angle({0,1,0},mm.PI/2),l)
    origin:=[3]f32{10032,0,0}
    zones:=volume.Where{volumes=core.read(&w.volumes),worlds=core.read(&w.worlds),splines=core.read(&w.splines)}
    fields:=fields_relative(fields_of(core.read(&w.gravities),{},zones),origin)
    testing.expect(t,fields.gravity.outlines.count.x==6,"the L writes its points")
    Of :: struct {gravities:^core.Table(volume.Gravity,.Read),worlds:^core.Table(core.World_Transform,.Read),point:[3]f32}
    of :: proc(o:Of,row:i32) -> [3]f32 {
        world,_:=core.get(o.worlds,core.entity_at(o.gravities,int(row)))
        return volume.gravity_of(core.at(o.gravities,int(row)),world.transform,o.point)
    }
    // In the L, at its border, in its notch (inside its box), out of it.
    for p in ([?][3]f32{{0,0,0},{10040,4,0},{10048,0,0},{10031,0,0},{10020,1,0},{10060,0,0},{9998,0,-2},{9999.5,0,-2},{10002,0,2},{10002,0,-2}}) {
        want:=volume.combine(volume.gather(zones,core.read(&w.gravities),p),volume.GRAVITY_WORLD,Of{core.read(&w.gravities),core.read(&w.worlds),p},of,volume.mix_linear)
        got:=fields_gravity(fields,p-origin)
        testing.expectf(t,linalg.length(got-want)<1e-3,"at %v: %v on the GPU, %v for a body",p,got,want)
    }
}

// Mirrors particle_in_fluid in shaders/particles.slang for CPU verification.
@(private="file")
fields_in_fluid :: proc(f:Gpu_Fields,p:[3]f32) -> bool {
    fl:=f.fluid
    wet:=false
    for i in 0..<min(fl.count.x,FLUID_VOLUMES) {
        v:=fl.volumes[i]
        local:[3]f32
        for row,r in v.to_local {local[r]=row.x*p.x+row.y*p.y+row.z*p.z+row.w}
        depth:f32=-1
        switch v.kind.x {
        case 0: depth=1
        case 1: depth=min(v.shape.x-abs(local.x),v.shape.y-abs(local.y),v.shape.z-abs(local.z))
        case 2: depth=v.shape.x-linalg.length(local)
        case 3: depth=-local.y
        }
        if depth>=0 {wet=fl.flags[i].x==0}
    }
    return wet
}

// Active Fluid planes, boxes and higher-priority dry boxes upload into
// Gpu_Fields in ascending priority order and rebase cleanly with origin shifts.
@(test)
fluid_planes_boxes_and_dry_boxes_upload_to_gpu_fields :: proc(t:^testing.T) {
    regions:=[?]core.World_Fluid_Region{
        // High-priority dry box inside the sea plane (underwater room).
        {priority=2,dry=true,plane=false,position={10000,-5,0},extents={2,2,2},rotation=1},
        // Low-priority sea plane at y = 0.
        {priority=0,dry=false,plane=true,position={10000,0,0},rotation=1},
        // Elevated pool box above y = 0.
        {priority=1,dry=false,plane=false,position={10010,5,0},extents={3,2,3},rotation=1},
    }
    origin:=[3]f32{10000,0,0}
    fields:=fields_relative(fields_of((^core.Table(volume.Gravity,.Read))(nil),(^core.Table(volume.Wind,.Read))(nil),{},regions[:]),origin)
    testing.expect_value(t,fields.fluid.count.x,u32(3))
    // Sorted ascending by priority: plane(0), pool(1), dry(2).
    testing.expect(t,fields.fluid.flags[0].x==0 && fields.fluid.flags[1].x==0 && fields.fluid.flags[2].x==1)
    // Underwater outside dry box -> wet.
    testing.expect(t,fields_in_fluid(fields,{5,-2,0}),"underwater in sea plane")
    // Above sea plane outside pool -> dry.
    testing.expect(t,!fields_in_fluid(fields,{5,2,0}),"above sea plane")
    // Inside underwater dry box -> dry (higher priority overrides sea plane).
    testing.expect(t,!fields_in_fluid(fields,{0,-5,0}),"dry box carves out sea plane")
    // Inside elevated pool box -> wet.
    testing.expect(t,fields_in_fluid(fields,{10,5,0}),"elevated pool box is wet")
    // Above elevated pool box -> dry.
    testing.expect(t,!fields_in_fluid(fields,{10,8,0}),"above pool box is dry")
}

@(test)
entering_and_leaving_the_first_force_volume_requeues_emitters :: proc(t:^testing.T) {
    w:Fields_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    entity:=core.create(&w.entities)
    core.add(&w.worlds,entity,core.World_Transform{transform=mm.TRANSFORM_IDENTITY})
    core.add(&w.volumes,entity,volume.box({1,1,1}))
    sync:Particle_Sync
    defer particle_sync_free(&sync)
    shown_of(&sync,entity)
    zones:=volume.Where{volumes=core.read(&w.volumes),worlds=core.read(&w.worlds)}
    info:=effect.Particle_Info{gravity=1,drag=1}
    for index in 0..<5 {
        switch index {
        case 1: core.add(&w.gravities,entity,volume.Gravity{acceleration=4})
        case 2: core.remove(&w.gravities,entity)
        case 3: core.add(&w.winds,entity,volume.WIND_DEFAULT)
        case 4: core.remove(&w.winds,entity)
        }
        test_world_settle(&w)
        clear(&sync.again)
        fields_sync(&sync,core.read(&w.gravities),core.read(&w.winds),zones)
        spec:=Emitter_Info{info=info}
        d:=Emitter_Desc{spec=&spec,transform=1}
        mode,reason:=emitter_layer_mode(&d,&sync.fields,false,false,false)
        d.transform[0,3]=500
        distant,_:=emitter_layer_mode(&d,&sync.fields,false,false,false)
        testing.expect_value(t,distant,.Stateless)
        testing.expect_value(t,mode==.Stateful,index%2==1)
        testing.expect_value(t,reason==.World_Forces,index%2==1)
        testing.expect_value(t,len(sync.again),int(index!=0))
        clear(&sync.again)
        fields_sync(&sync,core.read(&w.gravities),core.read(&w.winds),zones)
        testing.expect_value(t,len(sync.again),0)
    }
}
