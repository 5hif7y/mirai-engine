package animation_editor

import "core:fmt"
import "mirai:core"
import "mirai:editor"
import "mirai:editor/history"
import erender "mirai:engine/render"
import "mirai:host"
import "mirai:std/base"
import "mirai:editor/kit"
import "mirai:ui"
import anim "plugins:animation/runtime"

// The skeleton a rig poses: that of the mesh it shows, or of the rig whose pose its Pose_Source shares.
@(private)
rig_skeleton :: proc(s:^editor.Session,w:core.World_Ref,rig:core.Entity) -> base.Asset_Id {
    return mesh_skeleton(s,w,pose_owner(s,w,rig))
}

@(private)
mesh_skeleton :: proc(s:^editor.Session,w:core.World_Ref,e:core.Entity) -> base.Asset_Id {
    shown,has:=editor.entity_get(w,e,erender.Mesh_Renderer)
    if !has || shown.mesh=={} || s.app==nil || s.app.assets==nil {return {}}
    mesh:=host.assets_mesh(s.app.assets,shown.mesh)
    return mesh.skeleton if mesh!=nil && !mesh.failed else {}
}

// The rig whose pose an entity shows: the rig of its Pose_Source when it shares that rig's
// skeleton, else itself. A mesh of another skeleton is a rig of its own that follows that one.
@(private)
pose_owner :: proc(s:^editor.Session,w:core.World_Ref,e:core.Entity) -> core.Entity {
    skin,has:=editor.entity_get(w,e,anim.Pose_Source)
    if !has || skin.rig==core.NONE || skin.rig==e {return e}
    own,theirs:=mesh_skeleton(s,w,e),mesh_skeleton(s,w,skin.rig)
    return e if own!={} && theirs!={} && own!=theirs else skin.rig
}

// Where a Bone_Attachment puts its entity in Edit is the attachment's, not an
// edit of the scene: the journal takes it, so the next step of the user or
// the API does not hold it and the document stays without changes.
@(step="frame",stage="begin",before="editor_tools")
animation_attachments_derived :: proc(s:^editor.Session,attachments:^core.Table(anim.Bone_Attachment,.Read),world:core.World_Ref) {
    if s.edits==nil || world.data!=s.edits.world {return}
    for row in 0..<core.count(attachments) {
        if core.at(attachments,row).enabled {history.edits_take_derived(s.edits,world,core.Transform,core.entity_at(attachments,row))}
    }
}

@(storage)
Animation_Inspector :: struct {provider:editor.Inspector_Provider}
ANIMATION_INSPECTOR_DEFAULT :: Animation_Inspector{provider={component=match_details}}

@(private)
match_details :: proc(c:editor.Inspector_Context) -> bool {
    if c.table==nil || c.table.type!=anim.Animation || len(c.entities)!=1 {return false}
    m,ok:=preview_match(c.world,c.session.app,c.entities[0])
    if !ok {return false}
    ctx:=c.session.gui.ctx
    value :: proc(ctx:^ui.Context,label,text:string) {
        if kit.property(ctx,label) {
            ui.text(ctx,ui.text_store(ctx,text),{size=ui.metric(ctx,"font_small"),color=ui.tone(ctx,"text"),
                align_y=.Center,ellipsis=true},ui.GROW,ui.GROW)
        }
    }
    r:=&m.result
    if mode:=base.text_get(r.requested.mode[:]);mode!="" {
        value(ctx,"Requested",mode)
        v:=r.requested.desired
        text:[96]u8
        value(ctx,"Target m/s",fmt.bprintf(text[:],"%.2f, %.2f, %.2f",v.x,v.y,v.z))
    } else {value(ctx,"Requested","No goal this tick")}
    value(ctx,"Base clip",base.text_get(r.clip[:]))
    status:=[anim.Match_Outcome]string{
        .Unknown="No search recorded",.Selected="Selected a new pose",.Continued="Kept current clip",
        .No_Alternative="Only current clip",.Missing_Mode="No clips for mode",
        .No_Candidate="All candidates excluded",
    }
    value(ctx,"Last search",status[r.outcome])
    if r.forced {value(ctx,"Override","Full-body action")}
    editor.inspector_fields(c)
    return true
}
