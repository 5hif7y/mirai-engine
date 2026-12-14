package author

import "core:fmt"
import "core:slice"
import "mirai:asset"
import ui_cook "mirai:cook/uitree"
import "mirai:host/uitree"
import "mirai:std/base"
import "mirai:ui"

// Moving a target needs no rewrite. Uses name the input, including forwarded inputs.
// A removed name follows a unique replacement at the same target.
Param_Change :: struct {before,after:string}

params_changes :: proc(before,after:^Ui_Json) -> []Param_Change {
    if before==nil || before==after {return nil}
    changes:=make([dynamic]Param_Change,context.temp_allocator)
    for old in before.items {
        if ui_json_get(after,old.key)!=nil {continue}
        change:=Param_Change{before=old.key}
        if after!=nil {
            for item in after.items {
                if item.value!=old.value || ui_json_get(before,item.key)!=nil {continue}
                if change.after!="" {change.after="";break}
                change.after=item.key
            }
        }
        append(&changes,change)
    }
    return changes[:]
}

Follow_File :: struct {id:base.Asset_Id,bytes:[]u8,depth:int}

@(private)
Follow_Edit :: struct {root:^Ui_Json,depth:int}

// Collect all routes to the same file before checking it. A screen may use both a widget
// and a second widget forwarding that input. Save inner widgets first.
@(private)
widget_params_follow :: proc(a:Assets,id:base.Asset_Id,source:[]u8,changes:[]Param_Change) -> ([]Follow_File,string) {
    if len(changes)==0 {return nil,""}
    edits:=make(map[base.Asset_Id]Follow_Edit,context.temp_allocator)
    if why:=follow_inputs(a,id,changes,&edits,1);why!="" {return nil,why}
    sources:=make(map[base.Asset_Id]string,context.temp_allocator)
    sources[id]=string(source)
    files:=make([dynamic]Follow_File,context.temp_allocator)
    for other,edit in edits {
        bytes:=ui_json_bytes(edit.root)
        sources[other]=string(bytes)
        if _,err:=append(&files,Follow_File{other,bytes,edit.depth});err!=nil {return nil,ui.READING_MEMORY}
    }
    for file in files {
        data,imports,why:=uitree.read_source(a.registry,a.types,file.id,string(file.bytes),sources=sources)
        if why=="" && ui_cook.validate(data,imports,context.temp_allocator)!=.None {
            why=load_why(a,data,imports)
        }
        if why!="" {return nil,fmt.tprintf("%s: %s",doc_path(a,file.id),why)}
    }
    slice.sort_by(files[:],proc(x,y:Follow_File) -> bool {
        return x.depth<y.depth
    })
    return files[:],""
}

@(private)
follow_inputs :: proc(a:Assets,id:base.Asset_Id,changes:[]Param_Change,edits:^map[base.Asset_Id]Follow_Edit,depth:int) -> string {
    if depth>ui.TREE_DEPTH {return "widget nesting is too deep"}
    name:=doc_use_name(a,id,"")
    for at in asset.registry_dependents(a.registry,id) {
        file:=&a.registry.files[at]
        if !file.ui_source || file.id==id {continue}
        other:=file.id
        edit:=edits^[other]
        root:=edit.root
        if root==nil {root=ui_json_read(a,other)}
        if root==nil {return fmt.tprintf("cannot read %s",file.path)}
        modified:=false
        through:=make([dynamic]Param_Change,context.temp_allocator)
        params:=ui_json_get(root,"params")
        for row in ui_json_rows(root) {
            if ui_json_value(row,"kind")!=name {continue}
            instance:=ui_json_value(row,"name")
            for change in changes {
                if value:=ui_json_get(row,change.before);value!=nil {
                    if change.after=="" {
                        if !ui_json_set(row,change.before,"") {return ui.READING_MEMORY}
                    } else {value.key=change.after}
                    modified=true
                }
                if params==nil || instance=="" {continue}
                for i:=len(params.items)-1;i>=0;i-=1 {
                    input:=params.items[i]
                    if input.value!=fmt.tprintf("%s.%s",instance,change.before) {continue}
                    if change.after=="" {
                        append(&through,Param_Change{before=input.key})
                        ordered_remove(&params.items,i)
                    } else if !ui_json_set(params,input.key,ui_json_quote(fmt.tprintf("%s.%s",instance,change.after))) {return ui.READING_MEMORY}
                    modified=true
                }
            }
        }
        if !modified {continue}
        edits^[other]=Follow_Edit{root,max(depth,edit.depth)}
        if len(through)>0 {
            if why:=follow_inputs(a,other,through[:],edits,depth+1);why!="" {return why}
        }
    }
    return ""
}
