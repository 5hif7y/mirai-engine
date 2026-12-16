package author

import "core:fmt"
import "core:io"
import "core:strconv"
import "core:strings"
import "mirai:asset"
import "mirai:host"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

@(private)
Ui_Audit_Document :: struct {path:string,frames:[]ui.Audit_Frame,problems:[]string}

@(private)
Ui_Audit_Result :: struct {
    documents:[]Ui_Audit_Document,
    layouts,errors,warnings:int,
}

@(private)
ui_audit_document :: proc(ctx:^ui.Context,c:^Checked_Interface,sizes:[][2]int) -> []ui.Audit_Frame {
    if !c.ready {return nil}
    nodes,_,expanded:=ui.tree_expand(c.linked,context.temp_allocator)
    if !expanded || len(nodes)!=c.tree.node_count {return nil}
    names,e:=make([]string,len(nodes),context.temp_allocator)
    if e!=nil {return nil}
    for &node,i in nodes {names[i]=serial.text_field(node.name[:])}
    frames,ok:=ui.audit_sweep(ctx,&c.tree,&c.instance,sizes,names)
    return frames if ok else nil
}

@(private)
ui_audit_command :: proc(p:^Project,args:[]string,output,errors:io.Writer) -> int {
    if len(args)<3 || len(args)%2!=1 || args[0]!="json" && args[0]!="text" {return 2}
    sizes,err:=make([][2]int,len(args)/2,context.temp_allocator)
    if err!=nil {fmt.wprintln(errors,"out of memory for UI audit sizes");return 1}
    for arg,i in args[1:] {
        n,ok:=strconv.parse_int(arg,10)
        if !ok || n<=0 || n>65535 {return 2}
        sizes[i/2][i%2]=n
    }
    ctx:ui.Context
    if !ui.context_init(&ctx,{}) {fmt.wprintln(errors,"cannot initialize UI layout");return 1}
    defer ui.context_destroy(&ctx)
    assets:=host.Assets{registry=p.registry,types=p.types,allocator=context.temp_allocator}
    app:=host.App{assets=&assets,allocator=context.temp_allocator}
    ctx.game.user=&ctx
    ctx.game.texts=host.app_texts(&app)
    ctx.game.prompts=proc(user:rawptr,action:u64,family:ui.Prompt_Family,out:[]ui.Prompt) -> int {
        if action==0 || len(out)==0 {return 0}
        out[0]={input=.South,family=family}
        return 1
    }
    ctx.game.marker=proc(user:rawptr,target:base.Entity,point:[3]f32,m:ui.Marker) -> (ui.Marker_Point,bool) {
        c:=(^ui.Context)(user)
        return {viewport={0,0,c.size.x,c.size.y},distance=10,opacity=1},true
    }
    types:Bind_Types
    defer bind_types_free(&types)
    docs:=make([dynamic]Ui_Audit_Document,context.temp_allocator)
    problems:=make([dynamic]Bind_Problem,context.temp_allocator)
    result:Ui_Audit_Result
    for &file in p.registry.files {
        if file.kind!=asset.KIND_UI {continue}
        doc:=Ui_Audit_Document{path=file.path}
        clear(&problems)
        checked:Checked_Interface
        defer checked_interface_destroy(&checked)
        if file.id!={} {
            interface_prepare_file(&checked,&problems,&types,context.allocator,p.assets,p.info,
                                   file.id,{},ctx.game.texts)
            doc.frames=ui_audit_document(&ctx,&checked,sizes)
        }
        messages:=make([dynamic]string,context.temp_allocator)
        for &problem in problems {append(&messages,bind_problem_text(p.assets,&problem))}
        if doc.frames==nil && len(messages)==0 {append(&messages,"could not load or lay out interface")}
        doc.problems=messages[:]
        result.errors+=len(messages)
        result.layouts+=len(doc.frames)
        for frame in doc.frames {
            for issue in frame.issues {
                if issue.warning {result.warnings+=1} else {result.errors+=1}
            }
        }
        if _,e:=append(&docs,doc);e!=nil {fmt.wprintln(errors,"out of memory for UI results");return 1}
    }
    result.documents=docs[:]
    if args[0]=="json" {
        if code:=query_print(result,"",output,errors);code!=0 {return code}
    } else {
        for doc in docs {
            for problem in doc.problems {fmt.wprintfln(output,"%s: error: %s",doc.path,problem)}
            for frame in doc.frames {
                if len(frame.issues)==0 {continue}
                pages:=""
                if len(frame.pages)>0 {pages=fmt.tprintf(" [%s]",strings.join(frame.pages,", ",context.temp_allocator))}
                fmt.wprintfln(output,"%s %dx%d%s",doc.path,int(frame.surface.w),int(frame.surface.h),pages)
                for issue in frame.issues {
                    fmt.wprintfln(output,"  %s %s %s: %s","warning" if issue.warning else "error",issue.code,issue.node,issue.reason)
                }
            }
        }
        fmt.wprintln(output,"Offline sweep uses default binding values and empty bound lists.")
        fmt.wprintfln(output,"%d UI documents, %d layouts, %d errors, %d warnings",len(docs),result.layouts,result.errors,result.warnings)
    }
    return 1 if result.errors>0 else 0
}
