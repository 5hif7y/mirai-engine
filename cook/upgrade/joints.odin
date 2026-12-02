package upgrade

import "core:math/linalg"
import "core:mem"
import "mirai:asset"
import "mirai:std/base"
import mm "mirai:std/math"
import "mirai:std/serial"

// Scene 6 to 7: the frame of a Joint on its body a was the Transform of the
// entity of the joint, seen from a, and a left NONE was its parent. It is
// a_anchor and a_rotation in the space of a now, scaled as a is, and a left
// NONE is the entity of the joint, so that a joint lives on its body.
//
//   - A joint on the entity of its body a keeps a NONE and the identity.
//   - Any other takes as a the entity it joined (its parent when it named
//     none) and as its frame where its entity was, seen from that entity.
//   - One that joined nothing, with no a and no parent, keeps a NONE.
//
// An instance whose joint entity fixed its own Transform fixes the frame
// and a of its Joint instead.
@(private)
scene_6 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    s:asset.Scene
    asset.scene_from_document(&s,c.types,doc,6) or_return
    defer asset.scene_destroy(&s)
    scene_6_joints(&s,c) or_return
    return scene_give_back(&s,doc)
}

@(private="file")
scene_6_joints :: proc(s:^asset.Scene,c:^Context) -> asset.Error {
    Joint_Motion :: enum u32 {Free,Locked,Limited}
    Joint_Drive_Flag :: enum u32 {Position,Velocity,Disabled}
    Joint_Axis :: struct {
        motion:Joint_Motion,
        drive:bit_set[Joint_Drive_Flag;u32],
        lower,upper,position,velocity,hertz,damping_ratio,max_force:f32,
    }
    Joint :: struct {
        a,b:base.Entity,
        a_anchor:[3]f32,
        a_rotation:mm.Quat,
        b_frame:bool,
        b_anchor:[3]f32,
        b_rotation:mm.Quat,
        collide:bool,
        break_force,break_torque:f32,
        linear,angular:[3]Joint_Axis,
    }
    Transform :: struct {position:[3]f32,rotation:mm.Quat,scale:[3]f32}
    JOINT :: "Joint"
    TRANSFORM :: "Transform"

    table,found:=asset.scene_component(s,JOINT)
    if !found {return .None}
    stored:=s.doc.tables[table].columns[1].type
    if s.doc.schema.types[stored].kind!=.Struct || serial.schema_field(&s.doc.schema,stored,base.name_hash("a_anchor"))!=nil {return .None}

    allocator:=s.doc.allocator
    count:=s.doc.tables[table].rows
    asset.document_column_convert(&s.doc,c.types,table,1,Joint) or_return
    joints,no_joints:=make([]Joint,count,allocator);defer delete(joints,allocator)
    rows,no_rows:=mem.make_slice([]u32,count,allocator);defer delete(rows,allocator)
    if no_joints!=nil || no_rows!=nil {return .Out_Of_Memory}
    copy(rows,mem.slice_data_cast([]u32,s.doc.tables[table].columns[0].data))
    copy(joints,mem.slice_data_cast([]Joint,s.doc.tables[table].columns[1].data))

    // The world of an entity as the world composed it: its Transform under those of its parents, up to
    // the first without one.
    world :: proc(s:^asset.Scene,id:base.Entity_Id) -> mm.Transform {
        Transform :: struct {position:[3]f32,rotation:mm.Quat,scale:[3]f32}
        chain:[1024]Transform
        n:=0
        for at:=id;at!=0 && n<len(chain); {
            local,placed:=asset.scene_get(s,at,"Transform",Transform)
            if !placed {break}
            chain[n]=local
            n+=1
            row,known:=asset.scene_entity_find(s,at)
            if !known {break}
            at=asset.scene_entity(s,row).parent
        }
        placed:=mm.TRANSFORM_IDENTITY
        for i:=n-1;i>=0;i-=1 {placed=mm.transform_compose(placed,{chain[i].position,chain[i].rotation==0?1:chain[i].rotation,chain[i].scale})}
        return placed
    }
    ids:=asset.scene_ids(s)
    moved:=make(map[base.Entity_Id]bool,allocator);defer delete(moved)
    for &joint,at in joints {
        id:=ids[rows[at]]
        a:=base.Entity_Id(u64(joint.a))
        if a==0 {a=asset.scene_entity(s,int(rows[at])).parent}
        joint.a,joint.a_anchor,joint.a_rotation={},{},1
        if a==0 || a==id {continue}
        here,there:=world(s,id),world(s,a)
        inverse:=mm.quat_inverse(there.rotation)
        local:=mm.quat_rotate(inverse,here.position-there.position)
        for axis in 0..<3 {if there.scale[axis]!=0 {local[axis]/=there.scale[axis]}}
        joint.a,joint.a_anchor,joint.a_rotation=base.Entity(u64(a)),local,linalg.normalize(inverse*here.rotation)
        moved[id]=true
    }
    asset.scene_fill(s,JOINT,rows,joints) or_return

    joint_hash,transform_hash:=base.name_hash(JOINT),base.name_hash(TRANSFORM)
    fixed:=make(map[base.Entity_Id]bool,allocator);defer delete(fixed)
    for override in s.overrides {
        if override.component==transform_hash && moved[override.entity] {fixed[override.entity]=true}
    }
    for id in ids {
        if !fixed[id] {continue}
        for path in ([3]string{"a","a_anchor","a_rotation"}) {asset.scene_override_add(s,id,joint_hash,path) or_return}
    }
    return .None
}
