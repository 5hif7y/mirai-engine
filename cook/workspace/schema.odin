package workspace

import "core:os"
import "core:slice"
import "core:strings"
import "mirai:project"
import "mirai:std/base"

// Include additions and removals, and hash the bytes the generator actually parsed.
// A checkout can move. Only names relative to a source root enter the digest.
schema_fingerprint :: proc(p:^project.Project,parsed:map[string]string=nil) -> (hash:u64,ok:bool) {
    context.allocator=context.temp_allocator
    tree :: proc(folder:string,h:^u64,parsed:map[string]string,depth:=0) -> bool {
        if depth>128 {return false} // symlink cycle
        entries,error:=os.read_all_directory_by_path(folder,context.allocator)
        if error!=nil {return false}
        slice.sort_by(entries,proc(a,b:os.File_Info) -> bool {return a.name<b.name})
        for e in entries {
            if strings.has_prefix(e.name,".") || e.name=="testdata" {continue}
            path:=project.path(folder,e.name)
            if e.type==.Directory || e.type==.Symlink && os.is_dir(path) {
                child:=u64(0)
                if !tree(path,&child,parsed,depth+1) {return false}
                if child!=0 {h^=base.hash_combine(h^,base.hash_combine(base.name_hash(e.name),child))}
                continue
            }
            if !strings.has_suffix(e.name,".odin") || strings.has_suffix(e.name,"_test.odin") {continue}
            source,held:=parsed[path]
            if !held {
                data,read:=os.read_entire_file(path,context.allocator)
                if read!=nil {return false}
                source=string(data)
            }
            h^=base.hash_combine(base.hash_combine(h^,base.name_hash(e.name)),base.hash64(transmute([]u8)source))
        }
        return true
    }
    folders:=[]string{"core","asset","engine","editor","std","render","host","ui","audio","rhi","platform"}
    roots,failed:=make([dynamic]string,0,len(folders)+2+2*len(p.active))
    if failed!=nil {return 0,false}
    for folder in folders {
        append(&roots,project.path(p.engine_root,folder))
    }
    append(&roots,project.folder_path(p.root,.Game),project.folder_path(p.root,.Editor))
    parts:=project.PART_NAMES
    for index in p.active {
        plugin:=&p.plugins[index]
        hash=base.hash_combine(hash,base.name_hash(base.text_get(plugin.manifest.name[:])))
        for part in ([]project.Plugin_Part{.Runtime,.Editor}) {
            append(&roots,project.path(plugin.folder,parts[part]))
        }
    }
    manifest:=project.path(p.root,project.PROJECT_FILE)
    if os.is_file(manifest) {
        data,error:=os.read_entire_file(manifest,context.allocator)
        if error!=nil {return 0,false}
        hash=base.hash_combine(hash,base.hash64(data))
    }
    for root,i in roots {
        hash=base.hash_combine(hash,u64(i))
        if os.is_dir(root) && !tree(root,&hash,parsed) {return 0,false}
    }
    return hash,true
}
