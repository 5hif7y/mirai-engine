package editor

import "mirai:editor/api"
import "mirai:std/base"
import "mirai:std/serial"

Api_Panel_Params :: struct {
    id:[PANEL_ID_BYTES]u8 `mirai:"text,label=The filename without .ui as panel.list gives it"`,
}

Api_Panel_Write_Params :: struct {
    id:[PANEL_ID_BYTES]u8 `mirai:"text,label=Filename without .ui (lowercase letters, digits, - and _)"`,
    document:serial.Json `mirai:"label=Complete .ui JSON with its 32-hex asset id and nodes. Bind controls to Component.field or Setting.field and use Button set for presets"`,
    open:bool `mirai:"optional,label=Show the panel in place of Details"`,
}

Api_Panel :: struct {
    id:[PANEL_ID_BYTES]u8 `mirai:"text"`,
    open:bool,
    file:string `mirai:"label=Path to panels/<id>.ui"`,
    document:serial.Json `mirai:"label=The document as panel.write takes it"`,
}
Api_Panel_List :: struct {panels:[]Api_Panel}
Api_Panel_Deleted :: struct {deleted:[PANEL_ID_BYTES]u8 `mirai:"text"`}

@(private)
panels_api_register :: proc(s:^Session,st:^Api_State) {
    write:=Api_Panel_Write_Params{open=true}
    api_register(s,st,{name="panel.list",summary="Lists the project's Tools panels and their .ui documents.",
        result=type_info_of(Api_Panel_List),flags={.Read_Only},run=api_panel_list})
    api_register(s,st,{name="panel.write",summary="Validates and writes a project panel, replacing the same id.",
        params=type_info_of(Api_Panel_Write_Params),defaults=&write,result=type_info_of(Api_Panel),run=api_panel_write})
    api_register(s,st,{name="panel.open",summary="Shows a project panel in place of Details.",
        params=type_info_of(Api_Panel_Params),result=type_info_of(Api_Panel),flags={.Idempotent,.View},run=api_panel_show})
    api_register(s,st,{name="panel.close",summary="Hides a panel and leaves it in Tools.",
        params=type_info_of(Api_Panel_Params),result=type_info_of(Api_Panel),flags={.Idempotent,.View},run=api_panel_show})
    api_register(s,st,{name="panel.delete",summary="Deletes a project panel and its file.",
        params=type_info_of(Api_Panel_Params),result=type_info_of(Api_Panel_Deleted),flags={.Destructive},run=api_panel_delete})
}

@(private)
api_panel_of :: proc(s:^Session,p:^Project_Panel) -> Api_Panel {
    return {p.id,p.open,panel_file(s,base.text_get(p.id[:])),serial.Json(p.document)}
}

@(private)
api_panel_list :: proc(s:^Session,call:^api.Call) {
    panels_sync(s,s.panels)
    list,err:=make([]Api_Panel,len(s.panels.list),call.allocator)
    if err!=nil {api.call_fail(call,api.SERVER_ERROR,"No memory for panels");return}
    for p,i in s.panels.list {list[i]=api_panel_of(s,p)}
    api.call_result(call,Api_Panel_List).panels=list
}

@(private)
api_panel_write :: proc(s:^Session,call:^api.Call) {
    if s.project_root=="" {api.call_fail(call,api.INVALID_PARAMS,"Open a project first");return}
    if !collab_can_open(s) {api.call_fail(call,api.SERVER_ERROR,COLLAB_HOST_FILES);return}
    panels_sync(s,s.panels)
    params:=api.call_params(call,Api_Panel_Write_Params)
    id:=base.text_get(params.id[:])
    at,why:=panel_load(s,s.panels,id,string(params.document),true)
    if why!="" {api.call_fail(call,api.INVALID_PARAMS,why);return}
    if params.open {panel_show(s,s.panels,at,true)}
    api.call_result(call,Api_Panel)^=api_panel_of(s,s.panels.list[at])
}

@(private)
api_panel_index :: proc(s:^Session,call:^api.Call) -> (int,bool) {
    panels_sync(s,s.panels)
    id:=base.text_get(api.call_params(call,Api_Panel_Params).id[:])
    at:=panel_find(s.panels,id)
    if at<0 {api.call_failf(call,api.INVALID_PARAMS,"Unknown panel %q. See panel.list",id)}
    return at,at>=0
}

@(private)
api_panel_show :: proc(s:^Session,call:^api.Call) {
    at,ok:=api_panel_index(s,call)
    if !ok {return}
    p:=s.panels.list[at]
    open:=call.method.name=="panel.open"
    if open || p.open {panel_show(s,s.panels,at,open)}
    api.call_result(call,Api_Panel)^=api_panel_of(s,p)
}

@(private)
api_panel_delete :: proc(s:^Session,call:^api.Call) {
    if !collab_can_open(s) {api.call_fail(call,api.SERVER_ERROR,COLLAB_HOST_FILES);return}
    at,ok:=api_panel_index(s,call)
    if !ok {return}
    id:=s.panels.list[at].id
    if !panel_delete(s,s.panels,at) {
        api.call_failf(call,api.SERVER_ERROR,"%s cannot be deleted",panel_file(s,base.text_get(id[:])))
        return
    }
    api.call_result(call,Api_Panel_Deleted).deleted=id
}
