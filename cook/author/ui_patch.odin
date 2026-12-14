package author

import "core:fmt"
import "mirai:ui"

// All operations share one private source tree. Only the complete result is validated.
document_patch :: proc(root,input:^Ui_Json,written:^Written) -> string {
    steps:=[]^Ui_Json{input}
    if input.kind=='[' {steps=input.items[:]}
    if len(steps)==0 {return "patch needs an operation"}
    for step,i in steps {
        if why:=patch_step(root,step,written);why!="" {return fmt.tprintf("patch[%d]: %s",i,why)}
    }
    return ""
}

@(private)
patch_step :: proc(root,step:^Ui_Json,written:^Written) -> string {
    if step.kind!='{' {return "expected an operation object"}
    rows:=ui_json_rows(root)
    op,node,before,parent:^Ui_Json
    for item in step.items {
        switch item.key {
        case "node","before","move":
            if item.kind!='"' {return fmt.tprintf("%s must be a string",item.key)}
            if item.value!="" {
                at:=doc_row(rows,item.value)
                if at<0 {return fmt.tprintf("%s: no node named '%s'",item.key,item.value)}
                if item.key=="node" {node=rows[at]} else if item.key=="before" {before=rows[at]} else {parent=rows[at]}
            }
            if item.key!="move" {continue}
        case "set","insert","remove","rename":
        case: return fmt.tprintf("unknown key '%s'",item.key)
        }
        if op!=nil {return "one operation per object"}
        op=item
    }
    if op==nil {return "expected set, insert, move, remove or rename"}
    if node==nil && op.key!="insert" {return "node is required"}
    if before!=nil && op.key!="move" && op.key!="insert" {return "before needs move or insert"}
    switch op.key {
    case "remove":
        if op.raw!="true" {return "remove must be true"}
        if !ui_json_delete(root,node,keep_targets=true) {return "cannot remove node"}
        written.removed+=len(rows)-len(ui_json_rows(root))
    case "rename":
        if op.kind!='"' || !ui_json_rename(root,node,op.value) {return "invalid or duplicate name"}
    case "move":
        if parent==nil {parent=root}
        if !ui_json_move(node,parent,before) {return "invalid move: check cycles and destination"}
    case "insert":
        if node==nil {node=root}
        if ui_json_insert(node,op.raw,before)==nil {return "insert needs one node and a valid destination"}
        written.made+=len(ui_json_rows(root))-len(rows)
    case "set":
        if op.kind!='{' {return "set must be an object"}
        for field in op.items {
            if field.kind!='n' && !ui_grid_choice(node,field.key) {return ui.READING_MEMORY}
        }
        for field in op.items {
            key:=field.key
            if key=="name" || key=="kind" || key=="children" {return fmt.tprintf("cannot set '%s' here",key)}
            if !ui_json_set(node,key,"" if field.kind=='n' else field.raw) {return ui.READING_MEMORY}
        }
    }
    return ""
}

// Changing how columns are sized replaces the previous choice.
ui_grid_choice :: proc(node:^Ui_Json,key:string) -> bool {
    if key!="tracks" && key!="columns" && key!="auto_fit_min" {return true}
    for other in ([?]string{"tracks","columns","auto_fit_min"}) {
        if other!=key && !ui_json_set(node,other,"") {return false}
    }
    return true
}
