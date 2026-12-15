package workspace

import "core:os"
import "core:strings"
import "mirai:project"
import "mirai:std/serial"

// Each working copy owns its edits, independent of the checkout's shared build locks.
writer_path :: proc(root:string) -> string {
    return project.path(root,".mirai","writer.lock",allocator=context.temp_allocator)
}

// Both the CLI dispatcher and the offline author use the same command classes.
author_writes :: proc(kind,verb:string) -> bool {
    switch kind {
    case "scene","ui": return verb=="write" || verb=="patch"
    case "records": return verb=="create" || verb=="write" || verb=="patch"
    case "texts": return verb=="set" || verb=="import"
    }
    return false
}

author_runtime :: proc(kind,verb:string) -> bool {
    return verb=="check" && (kind=="scene" || kind=="ui" || kind=="records") || kind=="ui" && verb=="paths"
}

// Repeating asset/document pairs or text triples uses a single project and lock.
author_stride :: proc(verb:string) -> int {
    switch verb {
    case "read","import": return 1
    case "write","patch": return 2
    case "set": return 3
    }
    return 0
}

// One explicit precondition for the entire operation. The caller keeps the
// original arguments when passing the command on to the offline writer.
author_options_take :: proc(kind:string,args:[]string) -> (revision:string,dry_run:bool,rest:[]string,ok:bool) {
    rest=args
    for at:=0;at<len(rest); {
        flag:=rest[at]
        if flag!="--revision" && flag!="--dry-run" {at+=1;continue}
        if kind!="scene" || at==0 {return}
        count:=1
        if flag=="--dry-run" {
            if rest[0]!="patch" || dry_run {return}
            dry_run=true
        } else {
            if rest[0]!="write" && rest[0]!="patch" || revision!="" || at+1>=len(rest) ||
               rest[at+1]=="" || strings.has_prefix(rest[at+1],"-") {return}
            revision=rest[at+1]
            count=2
        }
        trimmed,error:=make([]string,len(rest)-count,context.temp_allocator)
        if error!=nil {return}
        copy(trimmed,rest[:at])
        copy(trimmed[at:],rest[at+count:])
        rest=trimmed
    }
    return revision,dry_run,rest,true
}

author_text_put :: proc(file,text:string) -> bool {
    forward,_:=strings.replace_all(file,"\\","/",context.temp_allocator)
    if slash:=strings.last_index_byte(forward,'/');slash>0 {os.make_directory_all(forward[:slash])}
    line:=strings.concatenate({text,"\n"},context.temp_allocator)
    return serial.file_write_atomic(forward,transmute([]u8)line)==.None
}
