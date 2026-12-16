package workspace

import "core:os"
import "core:strings"
import "core:thread"
import "core:time"
import "mirai:project"
import "mirai:std/base"

@(private)
schema_skip :: proc(name:string) -> bool {return name[0]=='.' || name=="testdata"}

@(private)
schema_source :: proc(name:string) -> bool {
    return strings.has_suffix(name,".odin") && !strings.has_suffix(name,"_test.odin")
}

@(private)
schema_child :: proc(folder,name:string,key:u64,total:^u64,depth:=0) -> bool {
    if depth>128 {return false} // symlink cycle
    path,error:=strings.concatenate({folder,"/",name})
    return error==nil && schema_tree(path,base.name_hash("/",base.name_hash(name,key)),total,depth)
}

@(private)
schema_stamp :: proc(key:u64,name:string,size,modified:i64) -> u64 {
    return base.hash_mix(base.hash_mix(base.name_hash(name,key),u64(size)),u64(modified))
}

// A local cache key. Mix each relative path before adding its stamp so that
// directory enumeration order is immaterial, including after a rename.
schema_fingerprint :: proc(p:^project.Project) -> (hash:u64,ok:bool) {
    if p==nil || p.root=="" {return}
    context.allocator=context.temp_allocator
    Engine :: struct {root:string,hash:u64,ok:bool}
    // Invalidate cached defaults when constant evaluation changes.
    engine:=Engine{root=p.engine_root,hash=base.name_hash("source-defaults-2")}
    scan :: proc(e:^Engine) {
        context.allocator=context.temp_allocator
        if e.root=="" {e.ok=true;return}
        for folder in ([]string{"core","asset","engine","editor","std","render","host","ui","audio","rhi","platform"}) {
            if !schema_child(e.root,folder,base.HASH_SEED,&e.hash) {return}
        }
        e.ok=true
    }
    worker:=thread.create_and_start_with_poly_data(&engine,scan) if len(p.active)>0 else nil
    if worker==nil {scan(&engine)}
    defer {
        if worker!=nil {thread.join(worker);thread.destroy(worker)}
        hash=base.hash_mix(hash,engine.hash)
        ok&&=engine.ok
    }
    if manifest,err:=os.stat(project.path(p.root,project.PROJECT_FILE),context.allocator);err==nil {
        hash=schema_stamp(base.HASH_SEED,manifest.name,manifest.size,time.to_unix_nanoseconds(manifest.modification_time))
    } else if err!=.Not_Exist {return 0,false}
    for folder in ([]project.Folder{.Game,.Editor}) {
        if !schema_tree(project.folder_path(p.root,folder),base.hash_mix(base.HASH_SEED,u64(folder)),&hash) {return 0,false}
    }
    parts:=project.PART_NAMES
    for index in p.active {
        plugin:=&p.plugins[index]
        name:=base.name_hash(base.text_get(plugin.manifest.name[:]))
        hash=base.hash_mix(hash,name)
        for part in ([]project.Plugin_Part{.Runtime,.Editor}) {
            if part in plugin.manifest.parts && !schema_child(plugin.folder,parts[part],name,&hash) {return 0,false}
        }
    }
    return hash,true
}
