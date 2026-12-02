package upgrade

import "core:fmt"
import "mirai:asset"
import "mirai:std/base"
import mm "mirai:std/math"

@(private)
Character_Bone_12 :: struct {path:[asset.NODE_PATH_CAPACITY]u8 `mirai:"text"`}
@(private)
Character_Spring_12 :: struct {
    name:[64]u8 `mirai:"text"`,
    root,end:Character_Bone_12,
    settings:struct {gravity,force:mm.Vec3,stiffness,damping,radius,max_step,reset_distance:f32,iterations:int},
    weight:f32,
    enabled:bool,
    collision_count:u8,
    collisions:[16]struct {position:mm.Vec3,radius:f32},
}
@(private)
Character_Grade_13 :: struct {stiffness,damping,radius,gravity_scale,wind_scale:f32}
@(private)
Character_Dynamics_Settings_13 :: struct {
    root,tip:Character_Grade_13,
    gravity,force:mm.Vec3,
    world_damping_location,world_damping_rotation,teleport_distance,dummy_bone_length,max_step:f32,
}
@(private)
Character_Dynamics_13 :: struct {
    definition:struct {
        name:[64]u8 `mirai:"text"`,
        settings:Character_Dynamics_Settings_13,
        weight:f32,
        enabled:bool,
    },
    roots,tips,excluded:u8,
}
@(private)
Character_Collider_13 :: struct {
    name:[64]u8 `mirai:"text"`,
    bone:Character_Bone_12,
    kind:enum u8 {Sphere,Capsule,Plane,Inside_Sphere},
    offset:mm.Vec3,
    rotation:mm.Quat,
    radius,half_length:f32,
}

@(private)
character_12 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    rows:=make([dynamic]Character_Dynamics_13,doc.allocator)
    bones:=make([dynamic]Character_Bone_12,doc.allocator)
    colliders:=make([dynamic]Character_Collider_13,doc.allocator)
    defer {delete(rows);delete(bones);delete(colliders)}
    if table,found:=asset.document_table(doc,"springs");found {
        old:=make([dynamic]Character_Spring_12,doc.allocator)
        defer delete(old)
        asset.document_rows(doc,c.types,"springs",&old) or_return
        for &spring,i in old {
            if int(spring.collision_count)>len(spring.collisions) {return .Invalid}
            s:=spring.settings
            grade:=Character_Grade_13{
                stiffness=s.stiffness,damping=s.damping,radius=s.radius,gravity_scale=1,
            }
            row:=Character_Dynamics_13{roots=1,tips=1}
            row.definition.name=spring.name
            row.definition.weight,row.definition.enabled=spring.weight,spring.enabled
            row.definition.settings={root=grade,tip=grade,gravity=s.gravity,force=s.force,
                teleport_distance=s.reset_distance,max_step=s.max_step}
            if append(&rows,row)!=1 || append(&bones,spring.root,spring.end)!=2 {
                return .Out_Of_Memory
            }
            // The old centers were world-space. Keep their coordinates as offsets from the root
            // of the authored path. The new list is shared by all the rows of the character.
            for collision,j in spring.collisions[:spring.collision_count] {
                collider:=Character_Collider_13{
                    bone=spring.root,kind=.Sphere,offset=collision.position,rotation=1,
                    radius=collision.radius,
                }
                duplicate:=false
                for &prior in colliders {
                    if prior.bone==collider.bone && prior.offset==collider.offset &&
                        prior.radius==collider.radius {duplicate=true;break}
                }
                if duplicate {continue}
                if len(colliders)==256 {return .Invalid}
                base.text_set(collider.name[:],fmt.tprintf("sphere_%d_%d",i,j))
                if append(&colliders,collider)!=1 {return .Out_Of_Memory}
            }
        }
        asset.document_table_remove(doc,table)
    }
    asset.document_put(doc,c.types,"bone_dynamics",rows[:]) or_return
    asset.document_put(doc,c.types,"dynamics_bones",bones[:]) or_return
    asset.document_put(doc,c.types,"dynamics_colliders",colliders[:]) or_return
    return .None
}

@(private)
Character_Suppressed_Layer_14 :: enum u8 {Locomotion,Layers,Aim,Look}

@(private)
Character_Action_14 :: struct {
    name,clip:[64]u8 `mirai:"text"`,
    layer:[64]u8 `mirai:"text,optional"`,
    root_motion:enum u8 {None,Extract,In_Place} `mirai:"optional"`,
    fade_in,fade_out:f32 `mirai:"optional,min=0,unit=s"`,
    weight:f32 `mirai:"optional,min=0,max=1"`,
    speed:f32 `mirai:"optional,min=0"`,
    priority:i16 `mirai:"optional"`,
    cancel:enum u8 {Allow,Finish_Section,Deny} `mirai:"optional"`,
    animation:base.Asset_Id `mirai:"optional"`,
    clock:enum u8 {Own,World} `mirai:"optional"`,
    body_move:enum u8 {None,Additive,Override} `mirai:"optional"`,
    body_vertical:bool `mirai:"optional"`,
    entry:enum u8 {Start,Keep_Time,Match_Phase} `mirai:"optional"`,
    exit:f32 `mirai:"optional,min=0,max=1"`,
    exit_marker:[64]u8 `mirai:"text,optional"`,
    wrap:enum u8 {Once,Loop,Hold} `mirai:"optional"`,
    suppress_layers:bit_set[Character_Suppressed_Layer_14;u8] `mirai:"optional"`,
}

@(private)
character_13 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    table,found:=asset.document_table(doc,"actions")
    if !found {return .None}
    column:=&doc.tables[table].columns
    if len(column^)!=1 || column^[0].name!="" {return .Invalid}
    asset.document_column_convert(doc,c.types,table,0,Character_Action_14) or_return
    for row in 0..<doc.tables[table].rows {
        cell:=asset.document_cell(doc,table,0,row)
        cell[offset_of(Character_Action_14,suppress_layers)]=0
    }
    return .None
}
