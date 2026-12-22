package render

import "mirai:core"
import mm "mirai:std/math"

// A placement supplied for this frame, in the world or under its drawn parent.
Draw_Transform :: struct {
    transform:mm.Transform,
    anchor:mm.Vec3, // world origin of an absolute placement
    local:bool,
}

@(storage,life="world_host",shared)
Draw_Transforms :: struct {
    roots:core.Entity_Map(Draw_Transform),
}

// Before those that place what is drawn, late in stage end.
@(step="late",loops="game editor")
draw_transforms_begin :: proc(draws:^Draw_Transforms) {
    if draws!=nil {core.entity_map_clear(&draws.roots)}
}

draw_transforms_free :: proc(draws:^Draw_Transforms) {core.entity_map_destroy(&draws.roots)}

// The render pose of an entity, including a presentation placement above it.
// A camera without an override already has its live transform from Camera_Follow.
drawn_entity :: proc(
    world:core.World_Transform,frame:core.Frame_Time,parents:^core.Table(core.Parent,$A),
    worlds:^core.Table(core.World_Transform,$B),e:core.Entity,draws:core.Ref(Draw_Transforms),
    locals:^core.Table(core.Transform,.Read)=nil,live:=false,origin:=mm.Vec3{},
    depth:=core.HIERARCHY_DEPTH,
) -> mm.Transform {
    shown:=world.transform if live else drawn_transform(world,frame)
    shown.position-=origin
    if draws.ptr==nil || len(draws.roots.values)==0 {return shown}
    chain:[core.HIERARCHY_DEPTH+1]core.Entity
    count:=0
    at:=e
    for left:=depth;at!=core.NONE && left>=0;left-=1 {
        root,placed:=core.get(worlds,at)
        if !placed {break}
        parent:core.Parent
        hung:=false
        if parents!=nil {parent,hung=core.get(parents,at)}
        if wanted:=core.entity_map_get(&draws.roots,at);wanted!=nil {
            transform:=wanted.transform
            if wanted.local {
                above,found:=core.get(worlds,parent.entity)
                if hung && found {
                    basis:=drawn_entity(above,frame,parents,worlds,parent.entity,draws,locals,
                        origin=origin,depth=left-1)
                    transform=mm.transform_compose(basis,transform)
                } else {transform.position-=origin}
            } else {transform.position+=wanted.anchor-origin}
            if locals!=nil {
                for i:=count-1;i>=0;i-=1 {
                    local,found:=core.get(locals,chain[i])
                    if !found {return shown}
                    transform=mm.transform_compose(transform,core.to_math(local))
                }
                return transform
            }
            if at==e {return transform}
            if relative,ok:=mm.transform_relative(world.transform,root.transform);ok {
                return mm.transform_compose(transform,relative)
            }
            break
        }
        if count>=len(chain) {break}
        chain[count]=at;count+=1
        at=parent.entity if hung else core.NONE
    }
    return shown
}
