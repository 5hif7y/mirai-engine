package editor

import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "mirai:core"
import "mirai:editor/history"
import egui "mirai:engine/gui"
import "mirai:host"
import "mirai:host/uitree"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

PANEL_EXTENSION :: ".ui"
PANEL_CAPACITY :: 32
PANEL_ID_BYTES :: 48
@(private) PANELS_SCOPE :: ui.Id(0x70616e6c)

// Instances borrow their schema, so a panel stays put when the menu is sorted.
Project_Panel :: struct {
    id:[PANEL_ID_BYTES]u8,
    document:string,
    tree:ui.Widget_Tree,
    instance:ui.Tree_Instance,
    schema:serial.Schema,
    sources:[dynamic]Panel_Source,
    events:[]ui.Tree_Event,
    session:^Session,
    scroll:[2]f32,
    open:bool,
}

@(storage,free="panels_free")
Project_Panels :: struct {
    list:[dynamic]^Project_Panel,
    root:u64,
    generation:int,
    tweaks:[dynamic]Panel_Tweak,
    selection:u64, // hash of the ordered handles, unchanged when undo restores the same selection
}

@(private)
panel_free :: proc(p:^Project_Panel) {
    a:=p.schema.allocator
    if p.instance.allocator.procedure!=nil {ui.tree_instance_destroy(&p.instance)}
    if p.tree.allocator.procedure!=nil {ui.tree_destroy(&p.tree)}
    serial.schema_destroy(&p.schema)
    delete(p.document,a)
    delete(p.events,a)
    delete(p.sources)
    free(p,a)
}

panels_free :: proc(panels:^Project_Panels) {
    for p in panels.list {panel_free(p)}
    delete(panels.list)
    delete(panels.tweaks)
    panels^={}
}

@(private)
panel_folder :: proc(s:^Session) -> string {
    return project.folder_path(s.project_root,.Panels,context.temp_allocator)
}

@(private)
panel_file :: proc(s:^Session,id:string) -> string {
    return project.path(panel_folder(s),fmt.tprintf("%s%s",id,PANEL_EXTENSION),allocator=context.temp_allocator)
}

@(private)
panel_find :: proc(panels:^Project_Panels,id:string) -> int {
    for p,i in panels.list {if base.text_get(p.id[:])==id {return i}}
    return -1
}

// An id is what names its file: lower case letters, digits, - and _.
@(private)
panel_id_check :: proc(id:string) -> string {
    if id=="" {return "the id is empty"}
    if len(id)>=PANEL_ID_BYTES {return fmt.tprintf("the id %q is longer than %d bytes",id,PANEL_ID_BYTES-1)}
    for c in transmute([]u8)id {
        switch c {
        case 'a'..='z','0'..='9','-','_':
        case: return fmt.tprintf("the id %q has %q: an id has lower case letters, digits, - and _",id,rune(c))
        }
    }
    return ""
}

@(private)
panels_sync :: proc(s:^Session,panels:^Project_Panels) {
    root:=base.name_hash(s.project_root)+1
    if panels.root==root && panels.generation==s.library_generation {return}
    panels_free(panels)
    panels.root,panels.generation=root,s.library_generation
    if s.project_root=="" {return}
    entries,error:=os.read_all_directory_by_path(panel_folder(s),context.temp_allocator)
    if error!=nil {return}
    for entry in entries {
        if entry.type!=.Regular || !strings.has_suffix(entry.name,PANEL_EXTENSION) {continue}
        id:=strings.trim_suffix(entry.name,PANEL_EXTENSION)
        text,read_error:=os.read_entire_file(entry.fullpath,context.temp_allocator)
        if read_error!=nil {log.warnf("%s cannot be read",entry.fullpath);continue}
        if _,problem:=panel_load(s,panels,id,string(text),false);problem!="" {
            log.warnf("%s: %s",entry.fullpath,problem)
        }
    }
}

// Validate and reserve the menu slot before replacing either the file or the live instance.
@(private)
panel_load :: proc(s:^Session,panels:^Project_Panels,id,text:string,write:bool) -> (at:int,problem:string) {
    if why:=panel_id_check(id);why!="" {return -1,why}
    if write && !collab_can_open(s) {return -1,COLLAB_HOST_FILES}
    at=panel_find(panels,id)
    if at<0 && len(panels.list)>=PANEL_CAPACITY {return -1,fmt.tprintf("A project holds %d panels",PANEL_CAPACITY)}
    p,err:=new(Project_Panel)
    if err!=nil {return -1,ui.READING_MEMORY}
    serial.schema_init(&p.schema)
    p.schema.unsized=true
    defer if problem!="" {panel_free(p)}
    p.session=s
    base.text_set(p.id[:],id)
    if why:=panel_document(p,text);why!="" {return -1,why}
    p.document,err=strings.clone(text)
    if err!=nil || at<0 && reserve(&panels.list,len(panels.list)+1)!=nil {return -1,ui.READING_MEMORY}
    if write {
        _=os.make_directory_all(panel_folder(s))
        if serial.file_write_atomic(panel_file(s,id),transmute([]u8)text)!=.None {
            return -1,fmt.tprintf("%s cannot be written",panel_file(s,id))
        }
    }
    if at>=0 {
        panel_free(panels.list[at])
        panels.list[at]=p
    } else {
        at=len(panels.list)
        for other,i in panels.list {
            if strings.compare(id,base.text_get(other.id[:]))<0 {at=i;break}
        }
        inject_at(&panels.list,at,p)
    }
    return at,""
}

@(private)
panel_delete :: proc(s:^Session,panels:^Project_Panels,at:int) -> bool {
    if !collab_can_open(s) {return false}
    p:=panels.list[at]
    path:=panel_file(s,base.text_get(p.id[:]))
    if os.exists(path) && os.remove(path)!=nil {return false}
    ordered_remove(&panels.list,at)
    panel_free(p)
    return true
}

@(private)
panel_document :: proc(p:^Project_Panel,text:string) -> string {
    s:=p.session
    data:ui.Tree_Data
    resources:ui.Tree_Resources
    if s.app!=nil && s.app.assets!=nil {
        a:=s.app.assets
        source,imports,why:=uitree.read_source(&a.registry,&a.types,{},text)
        if why!="" {return why}
        linked,ok:=ui.tree_link(source,imports)
        if !ok {return "The widgets of this panel cannot be linked"}
        data=linked
        textures,e:=make([]u32,len(data.images),context.temp_allocator)
        fonts,f:=make([]u8,len(data.fonts),context.temp_allocator)
        if e!=nil || f!=nil {return ui.READING_MEMORY}
        for image,i in data.images {
            if image.texture=={} || a.renderer==nil {continue}
            if t:=host.assets_texture_image(a,image.texture);t!=nil {
                textures[i]=egui.image_quad(a.renderer,t.handle).data
            }
        }
        for font,i in data.fonts {fonts[i],_=host.content_font(s.app,font.font)}
        resources={textures=textures,fonts=fonts}
    } else {
        reading:=ui.Reading{raw=text,allocator=context.temp_allocator}
        ok:bool
        data,_,ok=ui.tree_source_read(&reading)
        if !ok {return reading.problem}
    }
    if len(data.nodes)==0 {return "A panel needs nodes"}
    if s.gui!=nil && s.gui.ctx!=nil {panel_theme(s.gui.ctx,&data)}
    if s.app!=nil {resources.programs=host.content_ui_programs(s.app.assets,data.styles)}
    if !ui.tree_load(&p.tree,data,resources) {return "Invalid panel tree or resources"}
    bindings:=panel_host(p)
    if !ui.tree_instance_init(&p.instance,&p.tree,&bindings) {
        f:=&p.instance.failure
        reason:=base.text_get(f.reason[:])
        if reason=="" && f.node>=0 && f.node<p.tree.node_count {
            reason=ui.tree_binding(&p.tree,&p.tree.nodes[f.node],f.binding)
        }
        return fmt.tprintf("Panel node %d (%v) cannot bind: %s",f.node,f.binding,reason)
    }
    events,err:=make([]ui.Tree_Event,64+len(p.tree.sets))
    if err!=nil {return ui.READING_MEMORY}
    p.events=events
    return ""
}

// The loader creates an anonymous default for each unstyled kind. Preserve named
// defaults and explicit looks, including those supplied by imported widgets.
@(private)
panel_theme :: proc(ctx:^ui.Context,data:^ui.Tree_Data) {
    field:=ui.sheet_look(ctx,"button","field")
    field.text.size=ui.metric(ctx,"font")
    field.track,field.mark,field.knob=ui.tone(ctx,"rule"),ui.tone(ctx,"accent"),ui.tone(ctx,"text")
    for info,i in data.style_infos {
        if info.name[0]!=0 || info.defaults=={} {continue}
        switch info.family {
        case .Text:    data.styles[i].text=field.text
        case .Control: data.styles[i]=field
        case .Box:
            if .Progress in info.defaults {
                data.styles[i]={fill=field.mark,track=field.track,radius=field.radius}
            }
        }
    }
}

@(private)
Panel_Source :: struct {
    name:u64,
    index:serial.Type_Index,
    table:^core.Table_Info, // nil for storages
    storage:int,
    entity:core.Entity,
    before,after:[]u8, // borrowed for one batch of events
}

@(private)
panel_host :: proc(p:^Project_Panel) -> ui.Bind_Host {
    return {user=p,schema=&p.schema,source=panel_source,fetch=panel_fetch,rows=panel_rows,edit=panel_edit}
}

@(private)
panel_named :: proc(p:^Project_Panel,name:u64) -> ^Panel_Source {
    for &source in p.sources {if source.name==name {return &source}}
    return nil
}

@(private)
panel_source :: proc(user:rawptr,name:u64) -> (type:serial.Type_Index,storage,ok:bool) {
    p:=(^Project_Panel)(user)
    if src:=panel_named(p,name);src!=nil {return src.index,src.table==nil,true}
    s:=p.session
    src:=Panel_Source{name=name}
    first:=len(p.schema.fields)
    for &t in s.info.tables {
        if t.place!=.World || base.name_hash(t.name)!=name {continue}
        src.table=&t
        type,ok=serial.schema_add_type_info(&p.schema,t.info)
        break
    }
    if src.table==nil {
        for &st,i in s.info.storages {
            if st.by_world || st.place!=.World && st.setting==.None || base.name_hash(st.name)!=name {continue}
            src.storage,storage=i,true
            type,ok=serial.schema_add_type_info(&p.schema,st.info)
            break
        }
    }
    if !ok {return}
    for &field in p.schema.fields[first:] {
        if !field_shown(field) {field.name_hash=0}
        // Staging copies the row, never storage owned by a slice header.
        if p.schema.types[field.type].kind==.Slice {field.flags+={.Read_Only}}
    }
    src.index=type
    _,err:=append(&p.sources,src)
    return type,storage,err==nil
}

// NONE denotes a root binding. Hops through an Entity always name that exact entity.
@(private)
panel_fetch :: proc(user:rawptr,name:u64,entity:base.Entity) -> (data:rawptr,stamp:u64) {
    p:=(^Project_Panel)(user)
    s:=p.session
    src:=panel_named(p,name)
    w:=shown_world(s)
    if src==nil {return}
    if src.table==nil {
        st:=&s.info.storages[src.storage]
        if st.setting!=.None && (!playing(s) || st.place==.Shared) {return setting_data(s,src.storage),0}
        return core.world_storage_at(w,src.storage),0
    }
    t:=core.world_table_at(w,src.table)
    if entity!=core.NONE {return core.raw_find(t,src.table.info,entity),0}
    src.entity=history.selection_active(s.selection)
    if core.raw_row(t,src.entity)<0 {
        if len(t.entities)==0 {return}
        src.entity=t.entities[0]
    }
    return core.raw_find(t,src.table.info,src.entity),0
}

@(private)
panel_rows :: proc(user:rawptr,name:u64) -> (data:rawptr,count,stride:int,stamp:u64) {
    p:=(^Project_Panel)(user)
    src:=panel_named(p,name)
    if src==nil || src.table==nil {return}
    t:=core.world_table_at(shown_world(p.session),src.table)
    if t.on==0 {return}
    return core.raw_value(t,src.table.info,0),t.on,src.table.info.size,0
}

@(private)
panel_edit :: proc(user:rawptr,name:u64,entity:base.Entity) -> rawptr {
    p:=(^Project_Panel)(user)
    s:=p.session
    src:=panel_named(p,name)
    if src==nil || watching(s) {return nil}
    if src.after!=nil {return raw_data(src.after)}
    value,_:=panel_fetch(user,name,entity)
    if value==nil {return nil}
    if src.table==nil {
        st:=&s.info.storages[src.storage]
        if playing(s) || st.setting==.None || !collab_can_configure(s) ||
           s.settings_layer==.Engine && st.setting!=.Machine {return nil}
    } else if !inspector_listed(s,src.table) || section_refused(s,src.entity) {return nil}
    src.before=mem.byte_slice(value,int(p.schema.types[src.index].size))
    src.after=slice.clone(src.before,context.temp_allocator) or_else nil
    return raw_data(src.after)
}

@(private)
Panel_Write :: struct {
    table:^core.Table_Info,
    entity:core.Entity,
    storage,offset:int,
    bytes:[]u8,
}

// The tree writes through a source pointer. Only the affected leaves travel to the
// editor, so Keep cannot capture an adjacent value changed by the simulation.
@(private)
panel_changes :: proc(p:^Project_Panel,src:^Panel_Source,index:serial.Type_Index,offset:int,writes:^[dynamic]Panel_Write,text:=false) -> bool {
    t:=&p.schema.types[index]
    bytes:=src.after[offset:][:t.size]
    if slice.equal(bytes,src.before[offset:][:t.size]) {return true}
    switch {
    case t.kind==.Struct:
        for f in serial.schema_fields(&p.schema,index) {
            panel_changes(p,src,f.type,offset+int(f.offset),writes,.Text in f.flags) or_return
        }
    case t.kind==.Array && !text:
        stride:=int(p.schema.types[t.elem].size)
        for i in 0..<int(t.count) {panel_changes(p,src,t.elem,offset+i*stride,writes) or_return}
    case:
        _,err:=append(writes,Panel_Write{src.table,src.entity,src.storage,offset,bytes})
        if err!=nil {return false}
    }
    return true
}

@(private)
panel_commit :: proc(p:^Project_Panel,events:[]ui.Tree_Event) -> string {
    s:=p.session
    bindings:=panel_host(p)
    defer for &src in p.sources {src.before,src.after=nil,nil}
    for &event in events {
        #partial switch event.kind {
        case .Changed:
            if !ui.tree_commit_event(&p.instance,&event,&bindings) {return "This panel value is not editable"}
        case .Dropped:
            if event.drop_mode!=.None && !ui.tree_commit_drop(&p.instance,&p.instance,event,&bindings) {
                return "These values cannot be moved"
            }
        }
    }
    writes:=make([dynamic]Panel_Write,context.temp_allocator)
    for &src in p.sources {
        if src.after==nil {continue}
        if src.table==nil {
            if why:=setting_problem(s,s.info.storages[src.storage].info,raw_data(src.after));why!="" {return why}
        }
        if !panel_changes(p,&src,src.index,0,&writes) {return ui.READING_MEMORY}
    }
    if len(writes)==0 {return ""}
    if playing(s) {return panel_preview(s,shown_world(s),writes[:])}
    label:=base.text_get(p.id[:])
    if s.gui!=nil && s.gui.ctx.scrub.id!=0 && s.inspector!=nil {
        if !gesture_begin(s,base.name_hash(label),label) {return "The scene is not editable"}
    }
    opened,ready:=edit_open(s,label)
    if !ready {return "The scene is not editable"}
    defer edit_close(s,opened)
    for write in writes {
        if write.table==nil {
            setting_write(s,write.storage,write.offset,write.bytes)
        } else if !field_write(s,write.table,{write.entity},write.offset,write.bytes) {
            return "This field cannot be edited"
        }
    }
    return ""
}

@(private)
panel_refresh :: proc(s:^Session,p:^Project_Panel) -> bool {
    p.session=s
    bindings:=panel_host(p)
    changed,_:=ui.tree_values_refresh(&p.instance,&bindings,core.NONE)
    return changed
}

@(step="ui",after="editor_panels")
panels_build :: proc(s:^Session,g:^Editor_Ui,panels:^Project_Panels) {
    if !g.begun || playing(s) && !panel_can_preview(s) {return}
    p:=panel_shown(panels)
    if p==nil {return}
    if panel_selection(s)!=panels.selection {p.open=false;return}
    if s.viewport.pick.active || scene_covered(s) {return}
    if panel_build(s,p) {
        id:=base.text_get(p.id[:])
        message:=fmt.tprintf("Deleted %s",id)
        if !panel_delete(s,panels,panel_find(panels,id)) {message=fmt.tprintf("%s cannot be deleted",id)}
        notify(s,message)
    }
}

@(private)
panel_build :: proc(s:^Session,p:^Project_Panel) -> (deleted:bool) {
    ctx:=s.gui.ctx
    name:=base.text_get(p.id[:])
    id:=ui.id_derive(ctx,PANELS_SCOPE,name)
    float:=tool_panel(s.gui,id)
    room:=ctx.size.y-float.offset.y-ui.metric(ctx,"margin")-float.padding[1]-float.padding[3]-24-float.gap
    if ui.panel(ctx,id,float) {
        ui.id_push(ctx,id)
        defer ui.id_pop(ctx)
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(24),align_y=.Center,gap=2}) {
            ui.label(ctx,name,ui.metric(ctx,"font"),ui.tone(ctx,"text"),0,font=ui.FONT_SEMIBOLD,fade=true)
            if playing(s) {
                if ui.button(ctx,ui.id(ctx,"close"),{icon=.Cross,width=22,height=22,icon_size=12}).clicked {p.open=false}
            } else {
                deleted=ui.button(ctx,ui.id(ctx,"delete"),{disabled=!collab_can_open(s),
                    icon=ui.icon_user(u8(User_Icon.Trash)),icon_color=ui.tone(ctx,"text_muted"),
                    variant="ghost",width=22,height=22,icon_size=12}).clicked
            }
        }
        if playing(s) {
            count:=len(s.panels.tweaks)
            room-=ui.metric(ctx,"row")+float.gap
            label:="Preview only until Stop" if count==0 else fmt.tprintf("Keep in scene (%d)",count)
            if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=4}) {
                keep:=ui.button(ctx,ui.id(ctx,"keep"),{label=label,variant="send",width=-1,center=true,disabled=count==0}).clicked
                if keep || count>0 && ui.button(ctx,ui.id(ctx,"revert"),{label="Revert",variant="field"}).clicked {
                    if why:=panel_finish_preview(s,keep);why!="" {notify(s,why)}
                }
            }
        }
        if ui.scroll_area(ctx,ui.id(ctx,"content"),&p.scroll,{width=ui.GROW,height=ui.FIT,max_height=max(room,80),direction=.Column,gap=3}) {
            panel_refresh(s,p)
            built:=ui.tree_build(ctx,&p.tree,&p.instance,{events=p.events})
            if built.animating {editor_ui_wake(s)}
            if built.dropped!=0 {notify(s,"Too many panel events")} else if built.count>0 {
                if why:=panel_commit(p,p.events[:built.count]);why!="" {notify(s,why)}
            }
            if ins:=s.inspector;ins!=nil && ins.gesture==base.name_hash(name) {
                if ctx.scrub.id==0 {gesture_end(s,ins.gesture)} else {ins.gesture_frame=s.frame}
            }
        }
    }
    return
}

@(private)
panel_selection :: proc(s:^Session) -> u64 {
    return base.hash64(mem.slice_to_bytes(s.selection.entities[:]))
}

panel_show :: proc(s:^Session,panels:^Project_Panels,at:int,on:bool) {
    if panels==nil {return}
    for p,i in panels.list {p.open=on && i==at}
    if !on || at<0 {return}
    if s.viewport.plugin_tool!=0 {tool_leave(s)}
    panels.selection=panel_selection(s)
}

panel_shown :: proc(panels:^Project_Panels) -> ^Project_Panel {
    if panels!=nil {for p in panels.list {if p.open {return p}}}
    return nil
}

// Only the value the person entered travels back. A later simulation tick
// may have already changed the same field in the running game.
@(private)
Panel_Tweak :: struct {
    id:base.Entity_Id,
    table:^core.Table_Info,
    offset,size:int,
    before,after,initial_play:[64]u8,
}

@(private)
panel_can_preview :: proc(s:^Session) -> bool {
    return !watching(s) && run_find(s,0)!=nil && !play_plugin_active(s) && !s.edits.open
}

@(private)
panel_preview :: proc(s:^Session,w:core.World_Ref,writes:[]Panel_Write) -> string {
    if !panel_can_preview(s) || w.data==s.edit_world {return "Use local Play to preview values"}
    doc:=edited_world(s)
    changes,err:=make([]Panel_Tweak,len(writes),context.temp_allocator)
    if err!=nil {return "No memory for previews"}
    for write,i in writes {
        if write.table==nil {return "Change project settings in Edit"}
        c:=&changes[i]
        c.id,c.table,c.offset,c.size=api_entity_id(w,write.entity),write.table,write.offset,len(write.bytes)
        if c.size>len(c.after) || c.offset<0 || c.size==0 || c.offset+c.size>c.table.info.size || len(entity_offsets(c.table.info))>0 {
            return "Choose a small value on a component without entity references"
        }
        e:=api_entity(doc,c.id)
        if c.id==0 || e==core.NONE {return "Choose an entity saved in the scene"}
        ptr:=core.raw_find(core.world_table_at(doc,c.table),c.table.info,e)
        if ptr==nil {return "This component is only in the running game"}
        copy(c.before[:],([^]u8)(ptr)[c.offset:][:c.size])
        live:=core.raw_find(core.world_table_at(w,c.table),c.table.info,write.entity)
        if live==nil {return "The preview target disappeared"}
        copy(c.initial_play[:],([^]u8)(live)[c.offset:][:c.size])
        copy(c.after[:],write.bytes)
    }
    tweaks:=&s.panels.tweaks
    if reserve(tweaks,len(tweaks^)+len(changes))!=nil {return "No memory for previews"}
    for &c,i in changes {
        one:=[1]core.Entity{writes[i].entity}
        if !field_write(s,c.table,one[:],c.offset,c.after[:c.size]) {return "This field cannot be edited in Play"}
        found:=false
        for &old in tweaks^ {
            if old.id==c.id && old.table==c.table && old.offset==c.offset && old.size==c.size {
                old.after=c.after
                found=true
                break
            }
        }
        if !found {append(tweaks,c)}
    }
    return ""
}

@(private)
panel_finish_preview :: proc(s:^Session,keep:bool) -> string {
    if !panel_can_preview(s) {return "Finish the current edit first"}
    if !keep {
        w:=shown_world(s)
        for &c in s.panels.tweaks {
            e:=api_entity(w,c.id)
            if e!=core.NONE {field_write(s,c.table,{e},c.offset,c.initial_play[:c.size])}
        }
        clear(&s.panels.tweaks)
        return ""
    }
    doc:=edited_world(s)
    for &c in s.panels.tweaks {
        e:=api_entity(doc,c.id)
        if e==core.NONE || section_of(doc,e)!=core.NONE {return "A target disappeared or is locked"}
        ptr:=core.raw_find(core.world_table_at(doc,c.table),c.table.info,e)
        if ptr==nil || string(([^]u8)(ptr)[c.offset:][:c.size])!=string(c.before[:c.size]) {return "A scene value changed since the preview"}
    }
    opened,ok:=edit_open(s,"Keep Play adjustments",document=true)
    if !ok {return "The scene is not editable"}
    defer edit_close(s,opened)
    for &c in s.panels.tweaks {
        one:=[1]core.Entity{api_entity(doc,c.id)}
        field_write(s,c.table,one[:],c.offset,c.after[:c.size])
    }
    clear(&s.panels.tweaks)
    return ""
}
