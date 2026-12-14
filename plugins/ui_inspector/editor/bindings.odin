package ui_inspector_editor

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mirai:asset"
import "mirai:cook/author"
import "mirai:core"
import "mirai:editor"
import "mirai:editor/api"
import "mirai:host"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:host/uitree"
import "mirai:ui"

// A .ui as the check of the project read it last: the stamp of its file and
// the widgets it names, checked_uses[first:][:count].
Ui_Checked :: struct {
    id:base.Asset_Id,
    stamp:[2]i64,
    first,count:int,
}

// The .ui of the project checked again when the game is another build, or
// when they change: only those whose file changed and those that use them.
// What fails is said once.
@(step="ui",after="editor_panels")
ui_bindings_check :: proc(s:^editor.Session,u:^Ui_Inspector,app:^host.App) {
    a:=app.assets
    if a==nil || app.info==nil || s.gui==nil || !s.gui.begun || editor.playing(s) {return}
    if u.checked_info==app.info && u.checked_revision==a.revision {return}
    first:=u.checked_info==nil
    all:=u.checked_info!=app.info
    u.checked_info,u.checked_revision=app.info,a.revision
    if u.problems.allocator.procedure==nil {
        u.problems=make([dynamic]author.Bind_Problem,app.allocator)
        u.checked=make([dynamic]Ui_Checked,app.allocator)
        u.checked_uses=make([dynamic]base.Asset_Id,app.allocator)
    }
    before:=bind_files(u.problems[:])
    if !bind_check_changed(u,app.allocator,a,app.info,all) {return}
    if files:=bind_files(u.problems[:]);files>0 && (files!=before || first) {
        names:=make([dynamic]string,context.temp_allocator)
        for &problem in u.problems {
            if name:=editor.asset_name_of(a,problem.asset,"missing");!slice.contains(names[:],name) {append(&names,name)}
        }
        editor.notify(s,fmt.tprintf("%d interfaces bind paths the game does not have or do not load: %s",files,strings.join(names[:],", ",context.temp_allocator)))
    }
}

// How many .ui the problems are of.
@(private)
bind_files :: proc(problems:[]author.Bind_Problem) -> (files:int) {
    for &problem,i in problems {
        earlier:=false
        for &other in problems[:i] {earlier|=other.asset==problem.asset}
        files+=int(!earlier)
    }
    return
}

// Checks the .ui whose file changed since the last check (all: every one),
// and those that use them through their widgets. False when none did.
@(private)
bind_check_changed :: proc(u:^Ui_Inspector,allocator:runtime.Allocator,a:^host.Assets,info:^core.World_Info,all:bool) -> bool {
    dirty:=make([dynamic]base.Asset_Id,context.temp_allocator)
    checked :: proc(u:^Ui_Inspector,id:base.Asset_Id) -> int {
        for &c,i in u.checked {if c.id==id {return i}}
        return -1
    }
    for &file in a.registry.files {
        if file.kind!=asset.KIND_UI || file.id=={} {continue}
        at:=checked(u,file.id)
        if all || at<0 || u.checked[at].stamp!=([2]i64{file.size,file.time}) {append(&dirty,file.id)}
    }
    for &c in u.checked {
        if file,found:=asset.registry_find(&a.registry,c.id);!found || file.kind!=asset.KIND_UI {append(&dirty,c.id)}
    }
    // Those that use a changed one, through as many widgets as they go.
    for grew:=len(dirty)>0;grew; {
        grew=false
        for &c in u.checked {
            if slice.contains(dirty[:],c.id) {continue}
            for use in u.checked_uses[c.first:][:c.count] {
                if slice.contains(dirty[:],use) {append(&dirty,c.id);grew=true;break}
            }
        }
    }
    if len(dirty)==0 {return false}
    for i:=len(u.problems)-1;i>=0;i-=1 {
        if slice.contains(dirty[:],u.problems[i].asset) {ordered_remove(&u.problems,i)}
    }
    kept:=make([dynamic]Ui_Checked,context.temp_allocator)
    uses:=make([dynamic]base.Asset_Id,context.temp_allocator)
    for c in u.checked {
        if slice.contains(dirty[:],c.id) {continue}
        moved:=c
        moved.first=len(uses)
        append(&uses,..u.checked_uses[c.first:][:c.count])
        append(&kept,moved)
    }
    clear(&u.checked);clear(&u.checked_uses)
    append(&u.checked,..kept[:])
    append(&u.checked_uses,..uses[:])
    for id in dirty {
        file,found:=asset.registry_find(&a.registry,id)
        if !found || file.kind!=asset.KIND_UI {continue}
        entry:=Ui_Checked{id=id,stamp={file.size,file.time},first=len(u.checked_uses)}
        if data,_,loaded:=uitree.read(&a.registry,&a.types,id);loaded {
            for &template in data.components {
                if template.widget!={} {append(&u.checked_uses,template.widget)}
            }
        }
        entry.count=len(u.checked_uses)-entry.first
        append(&u.checked,entry)
        author.bind_check_file(&u.problems,&u.bind_types,allocator,author.assets_of(a),info,id)
    }
    return true
}
@(storage)
Ui_Bind_Api :: struct {provider:editor.Api_Provider}
ui_bind_api_default :: proc() -> Ui_Bind_Api {return {provider={register=bind_api_register}}}

Ui_Paths_Params :: struct {
    asset:base.Asset_Id,
    node:[ui.TREE_NAME_CAPACITY]u8 `mirai:"text,label=Its name; the paths of a node inside a List start at its element"`,
    binding:[ui.TREE_NAME_CAPACITY]u8 `mirai:"text,label=Widget binding parameter or Text; Value; Visible; Selected; Disabled; Items; Key; Image; Tint; Variant; or Data: what a widget instance gives its @ paths"`,
    prefix:[ui.TREE_PATH_CAPACITY]u8 `mirai:"text,optional,label=The path walked so far. Empty: the sources (the components of the entity the interface is for and the storages); past a struct its fields; past a field of type Entity the components of that entity"`,
}
Ui_Rename_Params :: struct {
    from:[ui.TREE_PATH_CAPACITY]u8 `mirai:"text,label=Each path that is it or starts with it and a dot starts with to instead"`,
    to:[ui.TREE_PATH_CAPACITY]u8 `mirai:"text"`,
}
Ui_Empty_Params :: struct {}

Ui_Describe_Params :: struct {kind:[256]u8 `mirai:"text,optional,label=Node kind, widget name or path, or empty for the catalog"`}
Ui_Check_Result :: struct {
    problems:[]Ui_Check_Problem `mirai:"label=Each binding the game lacks once and each .ui that does not load; at most 16 by .ui"`,
}
Ui_Check_Problem :: struct {
    asset:string `mirai:"label=The name of the file of the .ui"`,
    node:string `mirai:"label=The node that fails: its name, or instance/node inside a widget; empty when it does not load"`,
    binding:string `mirai:"label=The binding that fails; Text (in braces) for a name in braces of the text; empty when it does not load"`,
    path:string `mirai:"label=What the binding names that the game does not have or cannot show there; empty for a name in braces or when it does not load"`,
    loads:bool `mirai:"label=False: it does not load because a widget it uses is missing or an override names a node its widget no longer has"`,
    message:string `mirai:"label=What fails for a person"`,
}
Ui_Rename_Result :: struct {
    files:[]string `mirai:"label=The paths of the .ui it changed"`,
}

@(private)
bind_api_register :: proc(s:^editor.Session) {
    editor.api_method_register(s,{params=type_info_of(Ui_Describe_Params),result=type_info_of(author.Ui_Description),name="ui.describe",summary="Node kinds, children, bindings, property and style types for ui.write and ui.patch.",flags={.Read_Only},run=api_describe})
    editor.api_method_register(s,{params=type_info_of(Ui_Paths_Params),result=type_info_of(author.Ui_Paths_Result),name="ui.paths",summary="Lists what a binding of a node of a .ui can take, one level of the data of the game at a time.",flags={.Read_Only},run=api_paths})
    editor.api_method_register(s,{params=type_info_of(Ui_Empty_Params),result=type_info_of(Ui_Check_Result),name="ui.check",summary="Checks every .ui of the project against the types of the game of this build: the paths they bind that the game lacks, the names of styles, tokens, components and parameters that resolve to nothing, and each .ui that does not load with why.",flags={.Read_Only},run=api_check})
    editor.api_method_register(s,{params=type_info_of(Ui_Rename_Params),result=type_info_of(Ui_Rename_Result),name="ui.path.rename",summary="Follows a field or a source the code renamed in the paths of every .ui: bindings, widget data, text expressions and button assignments. One step of history per file.",run=api_rename})
}

@(private)
api_describe :: proc(s:^editor.Session,call:^api.Call) {
    api_flush(s)
    p:=api.call_params(call,Ui_Describe_Params)
    result,why:=author.ui_describe(serial.text_field(p.kind[:]),author.assets_of(s.app.assets))
    if why!="" {api.call_fail(call,api.INVALID_PARAMS,why);return}
    api.call_result(call,author.Ui_Description)^=result
}

@(private)
api_paths :: proc(s:^editor.Session,call:^api.Call) {
    p:=api.call_params(call,Ui_Paths_Params)
    api_flush(s)
    result,why:=author.ui_paths(author.assets_of(s.app.assets),s.app.info,p.asset,serial.text_field(p.node[:]),serial.text_field(p.binding[:]),serial.text_field(p.prefix[:]))
    if why!="" {api.call_fail(call,api.INVALID_PARAMS,why);return}
    api.call_result(call,author.Ui_Paths_Result)^=result
}

@(private)
api_check :: proc(s:^editor.Session,call:^api.Call) {
    api_flush(s)
    a:=s.app.assets
    if a==nil || s.app.info==nil {api.call_fail(call,api.SERVER_ERROR,"the editor has no world or assets to check against");return}
    types:author.Bind_Types
    defer author.bind_types_free(&types)
    problems:=make([dynamic]author.Bind_Problem,context.temp_allocator)
    author.bind_check_all(&problems,&types,context.allocator,author.assets_of(a),s.app.info)
    result:=api.call_result(call,Ui_Check_Result)
    result.problems=make([]Ui_Check_Problem,len(problems),call.allocator)
    for &row,i in result.problems {
        problem:=&problems[i]
        row={node=strings.clone(serial.text_field(problem.name[:]),call.allocator),loads=problem.fault!=.Widget && problem.fault!=.Load,asset=author.file_name_of(author.assets_of(a),problem.asset,"missing"),message=author.bind_problem_text(author.assets_of(a),problem)}
        #partial switch problem.fault {
        case .Template: row.binding="Text (in braces)"
        case .Path: row.binding,row.path=fmt.tprintf("%v",problem.binding),strings.clone(serial.text_field(problem.path[:]),call.allocator)
        }
    }
}

@(private)
api_rename :: proc(s:^editor.Session,call:^api.Call) {
    p:=api.call_params(call,Ui_Rename_Params)
    api_flush(s)
    from,to:=serial.text_field(p.from[:]),serial.text_field(p.to[:])
    if from=="" || to=="" {api.call_fail(call,api.INVALID_PARAMS,"from and to are paths: Old_Name.field and New_Name.field");return}
    a:=s.app.assets
    if a==nil {api.call_fail(call,api.SERVER_ERROR,"the editor has no assets");return}
    files:=make([dynamic]string,call.allocator)
    for &file in a.registry.files {
        if file.kind!=asset.KIND_UI || file.id=={} {continue}
        root:=author.ui_json_read(author.assets_of(a),file.id)
        if root==nil {continue}
        data,imports,ok:=uitree.read(&a.registry,&a.types,file.id)
        rows:=author.ui_json_rows(root)
        if !ok || len(rows)!=len(data.nodes) {continue}
        count:=0
        for row,i in rows {
            for field in row.items {
                if strings.has_prefix(field.key,"bind_") || field.key=="data" {
                    count+=int(rename_path(row,field.key,from,to))
                }
            }
            count+=int(rename_path(row,"text",from,to,true))
            set:=author.ui_json_get(row,"set")
            for field in author.ui_json_items(row,"set") {
                key,ok:=ui.tree_expression_replace(field.key,from,to,false)
                if !ok || key!=field.key && author.ui_json_get(set,key)!=nil {
                    api.call_fail(call,api.INVALID_PARAMS,"cannot rename a set destination over another")
                    return
                }
                if key!=field.key {field.key=key;count+=1}
                count+=int(rename_path(set,key,from,to))
            }
            if c:=int(data.nodes[i].component)-1;c>=0 && c<len(imports) {
                for &param in imports[c].params {
                    if binding_param(param.field) || param.field==.Text {
                        count+=int(rename_path(row,serial.text_field(param.name[:]),from,to,param.field==.Text))
                    }
                }
            }
        }
        if count==0 {continue}
        if why:=source_write(s,file.id,author.ui_json_bytes(root),"Rename path");why!="" {continue}
        append(&files,strings.clone(file.path,call.allocator))
    }
    api.call_result(call,Ui_Rename_Result).files=files[:]
}

binding_param :: proc(field:ui.Tree_Param_Field) -> bool {
    return field==.Data || field>=.Bind_Value && field<=.Bind_Variant
}

rename_path :: proc(obj:^author.Ui_Json,key,from,to:string,template:=false) -> bool {
    field:=author.ui_json_get(obj,key)
    if field==nil || field.kind!='"' {return false}
    path,ok:=ui.tree_expression_replace(field.value,from,to,template)
    return ok && path!=field.value && author.ui_json_set(obj,key,author.ui_json_quote(path))
}

Path_Choice :: struct {path:string,fits,more:bool}

// Resolve only when a person opens a level. The next frame owns no reflection work.
path_choices :: proc(s:^editor.Session,u:^Ui_Inspector,binding,prefix:string) {
    prefix:=strings.clone(prefix,context.temp_allocator)
    a:=u.allocator
    for choice in u.choices {delete(choice.path,a)}
    delete(u.choices,a);delete(u.prefix,a);delete(u.pick_note,a)
    u.prefix=strings.clone(prefix,a)
    u.pick_scroll={}
    name:=author.ui_json_value(u.rows[u.selected],"name")
    if name=="" {name=fmt.tprintf("#%d",u.selected)}
    result,why:=author.ui_paths(author.assets_of(s.app.assets),s.app.info,u.id,name,binding,prefix)
    u.pick_note=strings.clone(why,a)
    u.choices=make([]Path_Choice,len(result.entries),a)
    for &c,i in u.choices {
        e:=result.entries[i]
        c={strings.clone(e.path,a),e.fits,e.navigable}
    }
}

path_picker :: proc(s:^editor.Session,u:^Ui_Inspector,binding:string) -> (path:string,picked:bool) {
    ctx:=s.gui.ctx
    button,popup:=ui.id(ctx,"bind"),ui.id(ctx,"paths")
    if ui.button(ctx,button,{icon=.Link,tip="Choose a game field",variant="ghost",width=ui.metric(ctx,"row")}).clicked {
        path_choices(s,u,binding,"")
        anchor,_:=ui.widget_rect(ctx,button)
        ui.popup_open(ctx,popup,anchor)
    }
    next,walk:="",false
    if ui.popup(ctx,popup,{min_width=280,search="Search paths",side=.Below,align_right=true}) {
        needle,searched:=ui.popup_search(ctx,popup)
        if searched {u.pick_scroll={}}
        if u.prefix!="" && ui.row(ctx,ui.id(ctx,"back"),{label=u.prefix,icon=.Chevron_Up}).clicked {
            if dot:=strings.last_index_byte(u.prefix,'.');dot>=0 {next=u.prefix[:dot]}
            walk=true
        }
        if u.pick_note!="" {ui.menu_header(ctx,u.pick_note)}
        if ui.scroll_area(ctx,ui.id(ctx,"choices"),&u.pick_scroll,{width=ui.GROW,height=ui.FIT,max_height=320,direction=.Column}) {
            for c,i in u.choices {
                if !base.contains_fold(c.path,needle) {continue}
                if c.fits && ui.menu_item(ctx,ui.id(ctx,"value",i),c.path,{icon=.Link}) {return c.path,true}
                if c.more && ui.row(ctx,ui.id(ctx,"next",i),{label=c.path,icon=.Chevron_Right}).clicked {next,walk=c.path,true}
            }
        }
    }
    if walk {
        path_choices(s,u,binding,next)
        anchor,_:=ui.widget_rect(ctx,button)
        ui.popup_open(ctx,popup,anchor)
    }
    return
}
