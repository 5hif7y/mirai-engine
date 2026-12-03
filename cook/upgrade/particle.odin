package upgrade

import "mirai:asset"
import "mirai:std/base"
import "mirai:std/serial"

PARTICLE_KIND :: asset.Fourcc(u32('P')|u32('A')<<8|u32('R')<<16|u32('T')<<24)

@(private) Particle_Shape_15 :: enum u32 {Point,Sphere,Hemisphere,Cone,Box,Circle,Line,Surface}
@(private) Particle_Render_15 :: enum u32 {Billboard,Velocity,Horizontal,Ribbon,Mesh,Beam,Light}
@(private) Particle_Blend_15 :: enum u32 {Additive,Alpha,Multiply,Distort}
@(private) Particle_Collision_15 :: enum u32 {None,World}
@(private) Particle_Medium_15 :: enum u32 {Any,Air,Fluid}
@(private) Particle_Facing_15 :: enum u32 {Tumble,Velocity,Emitter}
@(private) Particle_Ribbon_Axis_15 :: enum u32 {Camera,Emitter_Up}
@(private) Particle_Event_15 :: enum u32 {None,Death,Collision,Trail}

@(private)
Particle_Burst_15 :: struct {
    time:f32 `mirai:"min=0,unit=s"`,
    count:u32,
    cycles:u32,
    interval:f32 `mirai:"min=0,unit=s"`,
}

@(private)
Particle_Curve_15 :: struct {
    values:[8]f32,
    times:[8]f32 `mirai:"min=0,max=1"`,
}

@(private)
Particle_Gradient_15 :: struct {
    colors:[8][4]f32 `mirai:"color"`,
    times:[8]f32 `mirai:"min=0,max=1"`,
}

@(private)
Particle_Light_15 :: struct {
    color:[3]f32 `mirai:"color"`,
    intensity:f32 `mirai:"min=0,unit=cd"`,
    range:f32 `mirai:"min=0,unit=m"`,
    radius:f32 `mirai:"min=0,unit=m"`,
    fraction:f32 `mirai:"min=0,max=1"`,
    max_lights:u16,
    indirect:f32 `mirai:"min=0"`,
    scattering:f32 `mirai:"min=0"`,
}

// Particle_Info as v15 stores it: adds `medium: Particle_Medium` (defaults to .Any).
@(private)
Particle_Info_15 :: struct {
    duration:f32 `mirai:"section=Spawn,min=0,unit=s"`,
    prewarm:bool,
    max_instances:u16,
    max_particles:u32,
    cull_distance:f32 `mirai:"min=0,unit=m"`,
    rate:f32 `mirai:"min=0,unit=1/s"`,
    rate_over_distance:f32 `mirai:"min=0,unit=1/m"`,
    bursts:[4]Particle_Burst_15,
    shape:Particle_Shape_15 `mirai:"section=Shape"`,
    shape_size:[3]f32 `mirai:"min=0,unit=m"`,
    shape_angle:f32 `mirai:"angle,min=0"`,
    shell:f32 `mirai:"min=0,max=1"`,
    lifetime:[2]f32 `mirai:"section=Motion,min=0,unit=s"`,
    speed:[2]f32 `mirai:"unit=m/s"`,
    velocity:[2][3]f32 `mirai:"unit=m/s"`,
    size:[2]f32 `mirai:"section=Look,min=0,unit=m"`,
    rotation:[2]f32 `mirai:"angle"`,
    spin:[2]f32 `mirai:"angle"`,
    colors:[2][4]f32 `mirai:"color"`,
    intensity:f32 `mirai:"min=0"`,
    emission_mode:asset.Emission_Mode,
    inherit_velocity:f32 `mirai:"section=Motion"`,
    local_space:bool,
    gravity:f32,
    acceleration:[3]f32 `mirai:"unit=m/s²"`,
    drag:f32 `mirai:"min=0,unit=1/s"`,
    noise:f32 `mirai:"unit=m/s²"`,
    noise_frequency:f32 `mirai:"min=0,unit=1/m"`,
    noise_speed:f32 `mirai:"unit=1/s"`,
    attractor:[3]f32 `mirai:"unit=m"`,
    attractor_strength:f32 `mirai:"unit=m/s²"`,
    collision:Particle_Collision_15 `mirai:"section=Collision"`,
    bounce:f32 `mirai:"min=0,max=1"`,
    friction:f32 `mirai:"min=0,max=1"`,
    collision_life:f32 `mirai:"min=0,max=1"`,
    medium:Particle_Medium_15,
    render:Particle_Render_15 `mirai:"section=Look"`,
    blend:Particle_Blend_15,
    distortion:f32 `mirai:"min=0,unit=m"`,
    lit:bool,
    sort:bool,
    material:base.Asset_Id,
    meshes:[4]base.Asset_Id,
    mesh_weights:[4]f32 `mirai:"min=0"`,
    facing:Particle_Facing_15,
    scale:[3]f32 `mirai:"min=0"`,
    ribbon_axis:Particle_Ribbon_Axis_15,
    ribbon_tile:f32 `mirai:"min=0,unit=m"`,
    stretch:f32 `mirai:"min=0,unit=s"`,
    soft:f32 `mirai:"min=0,unit=m"`,
    flipbook:[2]u32,
    flipbook_speed:f32 `mirai:"min=0"`,
    flipbook_motion:base.Asset_Id `mirai:"kind=.tex"`,
    flipbook_motion_scale:f32 `mirai:"min=0"`,
    size_over_life:Particle_Curve_15,
    color_over_life:Particle_Gradient_15,
    trigger:Particle_Event_15 `mirai:"section=Collision"`,
    sub_particle:base.Asset_Id,
    sub_count:u32,
    beam_end:[3]f32 `mirai:"section=Look,unit=m"`,
    beam_arc:f32 `mirai:"unit=m"`,
    cutout:[8][2]f32 `mirai:"section=Look,min=0,max=1"`,
    cutout_count:u32 `mirai:"min=0,max=8"`,
    light:Particle_Light_15 `mirai:"section=Light"`,
    program:[64]u8 `mirai:"section=Program,text"`,
}

// .particle 14 to 15: adds Particle_Info.medium (Particle_Medium.Any by default).
@(private)
particle_14 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    LAYERS_MAX :: 32
    idx,found:=asset.document_table(doc,"particle")
    if !found {return .Invalid}
    tbl:=&doc.tables[idx]
    if len(tbl.columns)!=1 || tbl.rows<1 || tbl.rows>LAYERS_MAX {return .Invalid}
    stored:=tbl.columns[0].type
    if int(stored)>=len(doc.schema.types) || doc.schema.types[stored].kind!=.Struct {return .Invalid}
    target,known:=asset.types_index(c.types,Particle_Info_15)
    if !known {return .Out_Of_Memory}
    allocator:=doc.allocator
    rows,alloc_err:=make([]Particle_Info_15,tbl.rows,allocator)
    if alloc_err!=nil {return .Out_Of_Memory}
    defer delete(rows,allocator)
    migration:serial.Migration
    m_err:=serial.migration_init(&migration,&doc.schema,stored,&c.types.schema,target,allocator)
    defer serial.migration_destroy(&migration)
    if m_err!=.None {return m_err==.Out_Of_Memory?.Out_Of_Memory:.Invalid}
    serial.value_read(&migration,raw_data(rows),tbl.columns[0].data,tbl.rows)
    asset.document_table_remove(doc,idx)
    _,put_err:=asset.document_put(doc,c.types,"particle",rows)
    return put_err
}
