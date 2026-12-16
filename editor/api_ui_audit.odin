package editor

import "mirai:core"
import "mirai:editor/api"
import egui "mirai:engine/gui"
import "mirai:host"
import "mirai:ui"

Api_Ui_Audit_Params :: struct {
    player:int `mirai:"optional,min=0,max=3,label=Network player whose Play run to inspect"`,
}

Api_Ui_Audit_Interface :: struct {
    path:string,
    entity:core.Entity,
    player:int,
    world:bool,
    frame:ui.Audit_Frame `mirai:"label=Last completed layout in surface units with its visible Switcher pages"`,
}

Api_Ui_Audit :: struct {
    interfaces:[]Api_Ui_Audit_Interface,
    problems:[]Api_Play_Ui_Problem `mirai:"label=Outstanding GUI reports including unresolved bindings"`,
    errors,warnings:int `mirai:"label=Layout findings across all interfaces"`,
}

@(private)
api_ui_audit_register :: proc(s:^Session,st:^Api_State) {
    api_register(s,st,{name="ui.audit",flags={.Read_Only},
        summary="Checks the current Play screens and world widgets for clipping, overlap, collapsed content, repeated labels and low contrast without advancing the game.",
        params=type_info_of(Api_Ui_Audit_Params),result=type_info_of(Api_Ui_Audit),run=api_ui_audit})
}

@(private)
api_ui_audit :: proc(s:^Session,call:^api.Call) {
    p:=api.call_params(call,Api_Ui_Audit_Params)
    r,_:=api_play_run(s,call,p.player)
    if r==nil {api_no_game(call);return}
    v:=Play_Ui_View{session=s,gui=host.app_world_storage(s.app,r.world,egui.Gui),
        world=run_ref(s,r),allocator=context.temp_allocator}
    result,ok:=ui_audit_of(&v)
    if !ok {api.call_fail(call,api.SERVER_ERROR,"Could not inspect the last UI layout");return}
    api.call_result(call,Api_Ui_Audit)^=result
}

@(private)
ui_audit_of :: proc(v:^Play_Ui_View) -> (r:Api_Ui_Audit,ok:bool) {
    r.problems=play_ui_problems(v)
    g:=v.gui
    if g==nil {return r,true}
    interfaces:=make([dynamic]Api_Ui_Audit_Interface,v.allocator)
    for &entry in g.plan {
        if entry.hiding || entry.player<0 || entry.player>=len(g.surfaces) {continue}
        ctx:=g.surfaces[entry.player].ctx
        at:=play_ui_instance_of(g,entry.entity,entry.world,entry.player)
        if ctx==nil || at<0 {continue}
        instance:=&g.instances[at]
        tree:=play_ui_tree(instance,entry.content)
        if tree==nil || !instance.shown {continue}
        scale:=ctx.scale if ctx.scale>0 else 1
        surface:=g.surfaces[entry.player].rect/scale
        scope:=egui.screen_scope(ctx,instance.entity)
        if entry.world {
            surface={0,0,entry.panel.size.x,entry.panel.size.y}
            scope=ui.id(ctx,"world",core.entity_index(instance.entity))
        }
        names:=play_ui_names(v,instance.asset,tree)
        ui.id_push(ctx,scope)
        frame,valid:=ui.audit_frame(ctx,tree,&instance.instance,{surface.x,surface.y,surface.z,surface.w},names)
        ui.id_pop(ctx)
        if !valid {return}
        for issue in frame.issues {if issue.warning {r.warnings+=1} else {r.errors+=1}}
        if _,e:=append(&interfaces,Api_Ui_Audit_Interface{asset_path(v.session,instance.asset),
            instance.entity,entry.player,entry.world,frame});e!=nil {return}
    }
    r.interfaces=interfaces[:]
    return r,true
}
