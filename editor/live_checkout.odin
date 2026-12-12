package editor

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import "mirai:asset"
import "mirai:cook/build"
import "mirai:cook/install"
import "mirai:cook/workspace"
import "mirai:editor/history"
import "mirai:host"
import vcs "mirai:kai"
import "mirai:kai/remote"
import "mirai:project"
import "mirai:std/blake3"
import "mirai:store"

// The lock predates the directory and lives beside it, out of reach of the
// exported tree. A crashed editor leaves the pair with no lock holder.
@(private)
live_checkout_sweep :: proc(parent:string) {
    entries,e:=os.read_all_directory_by_path(parent,context.temp_allocator)
    if e!=nil {return}
    for entry in entries {
        id:[16]u8
        if entry.type!=.Directory || !vcs.hex_parse(entry.name,id[:]) {continue}
        path:=strings.concatenate({entry.fullpath,".lock"},context.temp_allocator)
        info,read:=os.lstat(path,context.temp_allocator)
        if read!=nil || info.type!=.Regular {continue}
        owner:=strings.concatenate({path,".owner"},context.temp_allocator)
        mark,err:=os.lstat(owner,context.temp_allocator)
        if err!=.Not_Exist && (err!=nil || mark.type!=.Regular) {continue}
        lock,taken,_,_:=workspace.lock_take(path,"live guest")
        if !taken {continue}
        live_checkout_remove(entry.fullpath,path,&lock)
    }
}

@(private)
live_checkout_new :: proc(parent:string,lock:^workspace.Lock) -> string {
    private:=os.Permissions{.Read_User,.Write_User,.Execute_User}
    if parent=="" || lock==nil || lock.held {return ""}
    if os.make_directory_all(parent,private)!=nil && !os.is_dir(parent) {return ""}
    if info,e:=os.lstat(parent,context.temp_allocator);e!=nil || info.type!=.Directory {return ""}
    live_checkout_sweep(parent)
    id:=vcs.random_id([16]u8)
    text:[32]u8
    root,err:=strings.concatenate({parent,"/",vcs.hex_text(id[:],text[:])})
    if err!=nil {return ""}
    path:=strings.concatenate({root,".lock"},context.temp_allocator)
    held,taken,_,_:=workspace.lock_take(path,"live guest")
    if !taken {delete(root);return ""}
    if os.make_directory(root,private)!=nil {
        workspace.lock_release(&held)
        os.remove(path)
        delete(root)
        return ""
    }
    lock^=held
    return root
}

@(private)
live_checkout_remove :: proc(root,path:string,lock:^workspace.Lock) {
    removed:=os.remove_all(root)==nil
    workspace.lock_release(lock)
    if removed {os.remove(path)}
}

@(private)
live_checkout_owned :: proc(root:string,lock:^workspace.Lock) -> bool {
    return root!="" && lock!=nil && lock.held &&
        lock.owner==strings.concatenate({root,".lock.owner"},context.temp_allocator)
}

@(private)
live_checkout_release :: proc(root:string,lock:^workspace.Lock) {
    if root=="" {return}
    defer delete(root)
    if !live_checkout_owned(root,lock) {return}
    path:=strings.concatenate({root,".lock"},context.temp_allocator)
    live_checkout_remove(root,path,lock)
}

// Called after the editor closed its chat database and before the previous
// checkout is reclaimed. Never move a chat into or out of a personal project.
@(private)
live_checkout_chats :: proc(old,next:^Live_Open) -> bool {
    if old==nil || next==nil || next.in_place || old.client!=next.client ||
       old.host!=next.host || old.link!=next.link {return true}
    if !live_checkout_owned(old.root,&old.lock) || !live_checkout_owned(next.root,&next.lock) {return false}
    folder :: proc(root:string) -> string {
        return project.path(root,project.FOLDER_NAMES[.Generated],AI_FOLDER,allocator=context.temp_allocator)
    }
    from,to:=folder(old.root),folder(next.root)
    if !os.exists(from) {return true}
    for path in ([2]string{os.dir(from),os.dir(to)}) {
        if info,e:=os.lstat(path,context.temp_allocator);e!=nil || info.type!=.Directory {return false}
    }
    return !os.exists(to) && os.rename(from,to)==nil
}

// The shared scene is replaced by the new snapshot. Every other content
// change, an unknown base or a conflict requires a fresh export.
@(private)
live_source_changes :: proc(s:^store.Store,from,to:vcs.Revision,scene:="") -> (changes:[]vcs.Diff,ok:bool) {
    a:=context.temp_allocator
    before,e:=vcs.change_get(s,from,a)
    if e!=.None {return}
    after,read:=vcs.change_get(s,to,a)
    if read!=.None {return}
    files:=make([dynamic]vcs.Diff,a)
    if vcs.tree_diff(s,before.tree,after.tree,&files,a)!=.None {return}
    total:=u64(0)
    seen:=make(map[string]bool,a)
    for file in files {
        if !live_stage_path_valid(file.path) || file.before.kind!=.File || file.after.kind!=.File {return}
        key:=strings.to_lower(file.path,a)
        if key in seen {return}
        seen[key]=true
        if file.path==scene {
            if file.before.address=={} || file.after.address=={} {return}
        } else if !live_task_path(file.path) {return}
        for size in ([2]u64{file.before.size,file.after.size}) {
            if size>LIVE_STAGE_BYTES-total {return}
            total+=size
        }
    }
    return files[:],true
}

@(private)
live_scene_update :: proc(scene:^Live_Shared_Scene,before,after:[]u8) -> bool {
    h,e:=asset.header_read(before)
    if e!=.None || h.kind!=asset.KIND_SCENE || h.kind_version!=asset.SCENE_VERSION ||
       h.id!=scene.id || h.flags-{.Cooked}!={} || h.owner!={} {return false}
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    saved:asset.Scene
    if asset.scene_read(&saved,&types,after)!=.None {return false}
    defer asset.scene_destroy(&saved)
    if saved.doc.id!=h.id || saved.doc.flags!=h.flags || saved.doc.owner!=h.owner {return false}
    scene.content=saved.stamp
    return scene.content!=0
}

// Read both sides in full before touching the guest. No user's checkout is
// ever patched, including the folder a guest first joined from.
@(private)
live_source_files :: proc(s:^store.Store,root:string,changes:[]vcs.Diff,scene:^Live_Shared_Scene=nil) -> ([]history.Edit_File,bool) {
    files,e:=make([]history.Edit_File,len(changes),context.temp_allocator)
    if e!=nil {return nil,false}
    if scene!=nil {scene.content=0}
    saved:=-1
    for change,i in changes {
        f:=&files[i]
        here,why:=live_target(root,change.path)
        if why!="" || here!=(change.before.address!={}) {return nil,false}
        f.path=project.path(root,change.path,allocator=context.temp_allocator)
        f.held_present=here
        f.other_present=change.after.address!={}
        // Kai never fetches a zero-byte file's object.
        if change.before.size>0 {
            original,err:=vcs.file_bytes(s,change.before.address,context.temp_allocator,i64(change.before.size))
            if err!=.None || u64(len(original))!=change.before.size {return nil,false}
            f.held=original
        }
        if !history.file_holds(nil,f.path,here,f.held) {return nil,false}
        if change.after.size>0 {
            data,err:=vcs.file_bytes(s,change.after.address,context.temp_allocator,i64(change.after.size))
            if err!=.None || u64(len(data))!=change.after.size {return nil,false}
            f.other=data
        }
        if scene!=nil && change.path==scene.path {
            if !live_scene_update(scene,f.held,f.other) {return nil,false}
            saved=i
        }
    }
    // Let the file watcher see the saved scene only after the build succeeded.
    if saved>=0 {files[saved],files[len(files)-1]=files[len(files)-1],files[saved]}
    return files,true
}

// Runs on the link thread. The editor keeps running its loaded copy while
// the compiler publishes new products. Missing metadata or a busy build
// takes the usual fresh checkout path without sharing any writable files.
@(private)
live_update_build :: proc(se:^remote.Session,job:^Collab_Link) -> (updated:bool,problem:string) {
    old,l,s:=job.previous,job.prepare,job.s
    if len(remote.obliterated(s,job.org,job.repo))>0 {return}
    if remote.pull_graph(se,s,job.org,job.repo,l.revision,{old.revision})!=.None {return}
    changes,ok:=live_source_changes(s,old.revision,l.revision,l.scene.path)
    if !ok {return}
    objects:=make([dynamic]store.Hash,context.temp_allocator)
    for change in changes {
        if change.after.size>0 {
            if _,e:=append(&objects,change.after.address);e!=nil {return}
        }
    }
    if len(objects)>0 && remote.fetch_objects(se,s,job.org,job.repo,objects[:],l.revision)!=.None {return}
    l.timing.prepare_ms=live_stage_ms(l)
    return live_update_sources(job,changes)
}

@(private)
live_update_sources :: proc(job:^Collab_Link,changes:[]vcs.Diff) -> (updated:bool,problem:string) {
    old,l,s:=job.previous,job.prepare,job.s
    root:=old.root
    if !live_checkout_owned(root,&old.lock) {return}
    turn,available:=workspace.build_borrow(root)
    if !available && !sync.atomic_load(&job.stop) {
        // A concurrent agent can be finishing its short read of these products.
        path:=project.path(root,workspace.BUILD_FOLDER_LOCK,allocator=context.temp_allocator)
        if workspace.lock_wait(path,limit=250*time.Millisecond) {turn,available=workspace.build_borrow(root)}
    }
    if !available || !turn.held {return}
    defer if !updated {workspace.lock_release(&turn)}
    if hash,valid:=live_code_hash(root);!valid || hash!=old.code {return}
    files,ready:=live_source_files(s,root,changes,&l.scene)
    if !ready || sync.atomic_load(&job.stop) {return}
    written:=0
    defer if !updated {
        for f in files[:written] {
            if !history.file_put(nil,f.path,f.held_present,f.held) {
                if problem!="" {delete(problem)}
                problem=strings.clone("Could not restore the temporary guest sources")
                break
            }
        }
    }
    sources:=files
    if l.scene.content!=0 {sources=files[:len(files)-1]}
    for f in sources {
        if !history.file_put(nil,f.path,f.other_present,f.other) {return}
        written+=1
    }
    l.timing.reuse_ms=live_stage_ms(l)
    l.sources=code_fingerprint(root)
    if why:=live_compile(root,job.engine,job.runs,s.root,&job.stop,&l.stamp);why!="" {return false,why}
    code,valid:=live_code_hash(root)
    if !valid || l.sources!=code_fingerprint(root) {return}
    l.code=code
    if written<len(files) {
        saved:=files[written]
        if !history.file_put(nil,saved.path,true,saved.other) {return}
        written+=1
    }
    path:=project.project_library(root,"editor",context.temp_allocator)
    library,error:=host.project_library_load(path,l.allocator)
    if error!=.None {return false,strings.clone(host.library_error_text(error,path))}
    l.library=library
    l.build_turn=turn
    l.timing.build_ms=live_stage_ms(l)
    return true,""
}

@(private)
live_export_source :: proc(s:^Session) -> vcs.Tree_Export {
    if l:=s.live;l!=nil {return vcs.export_source(l.root,&l.files.index,runtime.heap_allocator())}
    if w:=kai_workspace(s);w!=nil {return vcs.export_source(w.root,&w.index,runtime.heap_allocator())}
    return {}
}

@(private)
live_checkout :: proc(se:^remote.Session,job:^Collab_Link) -> (root:string,why:string) {
    l:=job.prepare
    s,org,repo,revision:=job.s,job.org,job.repo,l.revision
    stop,lock:=&job.stop,&l.lock
    previous:=&job.seed
    held:[1]vcs.Revision
    have:[]vcs.Revision
    if job.previous!=nil {
        previous=&job.previous.files
        held[0]=job.previous.revision
        have=held[:]
    }
    data,e:=os.user_data_dir(context.temp_allocator)
    if e!=nil || !os.is_absolute_path(data) {return "",strings.clone("Cannot locate this user's data directory")}
    data,_=strings.replace_all(data,"\\","/",context.temp_allocator)
    parent:=project.path(data,"Mirai/live",allocator=context.temp_allocator)
    dir:=live_checkout_new(parent,lock)
    if dir=="" {return "",strings.clone("Cannot create a private folder for the guest project")}
    defer if root=="" {live_checkout_release(dir,lock)}
    if err:=remote.export_revision(se,s,org,repo,revision,dir,stop,&l.files,previous,have);err!=.None {
        return "",fmt.aprintf("Cannot export the host's revision: %s",remote.session_why(se,err))
    }
    l.timing.prepare_ms=live_stage_ms(l)
    if problem:=live_checkout_build(dir,job.engine,job.runs,s.root,stop,job.build_root,l);problem!="" {return "",problem}
    l.timing.build_ms=live_stage_ms(l)
    vcs.export_seal(&l.files)
    return dir,""
}

@(private)
live_build_seed :: proc(source,root:string,stop:^bool) -> string {
    if stop!=nil && sync.atomic_load(stop) {return strings.clone("Project build cancelled")}
    turn:workspace.Lock
    available:bool
    if source!="" {turn,available=workspace.build_borrow(source)}
    defer workspace.lock_release(&turn)
    if why:=install.copy_installed(source,root);why!="" {return strings.clone(why)}
    // The open project is of the same repository even on first join. Only its
    // generated products are candidates; the build fingerprints the exported files.
    if available && !build.build_state_copy(source,root,stop) {
        if stop!=nil && sync.atomic_load(stop) {return strings.clone("Project build cancelled")}
        // Never build from a partial copy.
        generated:=project.folder_path(root,.Generated,context.temp_allocator)
        if os.is_dir(generated) && os.remove_all(generated)!=nil {return strings.clone("Cannot clear the incomplete guest build")}
    }
    return ""
}

@(private)
live_checkout_build :: proc(root,engine,runs,store_root:string,stop:^bool,source:string="",live:^Live_Open=nil) -> string {
    if why:=live_build_seed(source,root,stop);why!="" {return why}
    // Establish the lock before any guest workspace can borrow these products.
    path:=project.path(root,workspace.BUILD_FOLDER_LOCK,allocator=context.temp_allocator)
    turn,taken,_,_:=workspace.lock_take(path,"live build")
    if !taken {return strings.clone("Cannot reserve the guest build folder")}
    defer workspace.lock_release(&turn)
    if live!=nil {live.timing.reuse_ms=live_stage_ms(live)}
    return live_compile(root,engine,runs,store_root,stop)
}

@(private)
live_compile :: proc(root,engine,runs,store_root:string,stop:^bool,stamp:^string=nil,test_package:="") -> string {
    if stop!=nil && sync.atomic_load(stop) {return strings.clone("Project build cancelled")}
    action:=build.Action.Test if test_package!="" else build.Action.Build
    r:=build_run_spawn(root,engine,runs,store_root,"",test_package,nil,action,.Editor,120 if action==.Test else 0)
    if r==nil {return strings.clone("Cannot start the project build")}
    defer build_run_destroy(r)
    for !build_run_poll(r) {
        if stop!=nil && sync.atomic_load(stop) {return strings.clone("Project build cancelled")}
        time.sleep(10*time.Millisecond)
    }
    if stop!=nil && sync.atomic_load(stop) {return strings.clone("Project build cancelled")}
    if !r.opened {return fmt.aprintf("Cannot open the project: %s",r.open_error)}
    if r.job==nil {return strings.clone("Project build cancelled")}
    if result:=&r.job.result;result.status!=.Built && result.status!=.Up_To_Date {
        for d in result.diagnostics {
            if d.severity==.Error {
                path,_:=strings.replace_all(d.file,"\\","/",context.temp_allocator)
                if len(path)>len(root) && strings.has_prefix(path,root) && path[len(root)]=='/' {path=strings.trim_left(path[len(root):],"/")}
                return fmt.aprintf("%s(%d:%d) %s",path,d.line,d.column,d.message)
            }
        }
        if action==.Test {
            for failure in result.tests.failed {
                return fmt.aprintf("Test failed: %s.%s. Run build.test for details.",failure.package_name,failure.name)
            }
            return fmt.aprintf("Tests failed in %s (%v)",test_package[len(root)+1:],result.failure)
        }
        return fmt.aprintf("Project build failed (%v): %s",result.failure,result.text)
    }
    if action==.Test {return ""}
    if r.shaders==nil {return strings.clone("Cannot build the project's shaders")}
    if shaders:=&r.shaders.result;shaders.status==.Failed || shaders.status==.Cancelled {
        return fmt.aprintf("Project shaders failed: %s",shaders.message)
    }
    // The compiler can publish an unstamped binary if its inputs moved.
    saved:=build.target_stamp_of(root,.Editor)
    if saved=="" {return strings.clone("The project build has no verified stamp. Build again.")}
    if stamp!=nil {stamp^=saved} else {delete(saved)}
    return ""
}

// A source is identified by its project-relative name and content. The NUL
// terminates the path and a fixed-size digest delimits the file's bytes.
@(private)
live_code_hash :: proc(root:string,changes:[]Live_Change=nil,packages:^[dynamic]string=nil) -> (hash:store.Hash,ok:bool) {
    if root=="" {return}
    paths:=make([dynamic]string,context.temp_allocator)
    if _,e:=append(&paths,project.PROJECT_FILE);e!=nil {return}
    names:=project.FOLDER_NAMES
    for folder in ([]project.Folder{.Game,.Editor,.Plugins,.Shaders}) {
        if !live_code_paths(root,names[folder],0,&paths) {return}
    }
    // Compare the exact candidate built in a private workspace with the
    // host plus the proposed files, without first replacing host sources.
    overlay:map[string][]u8
    if len(changes)>0 {
        overlay=make(map[string][]u8,context.temp_allocator)
        for f in changes {
            if !live_task_path(f.path) {continue}
            if !slice.contains(paths[:],f.path) {
                if _,e:=append(&paths,f.path);e!=nil {return}
            }
            overlay[f.path]=f.data
        }
    }
    slice.sort(paths[:])
    h:blake3.Hasher
    for path in paths {
        if packages!=nil && (strings.has_prefix(path,"game/") || strings.has_prefix(path,"editor/")) &&
           strings.has_suffix(path,"_test.odin") {
            folder:=path[:strings.last_index_byte(path,'/')]
            if !slice.contains(packages[:],folder) {
                if _,err:=append(packages,folder);err!=nil {return}
            }
        }
        data:[]u8
        if proposed,found:=overlay[path];found {
            data=slice.clone(proposed)
            if len(data)!=len(proposed) {return}
        } else {
            full:=project.path(root,path,allocator=context.temp_allocator)
            info,read:=os.lstat(full,context.temp_allocator)
            if read!=nil || info.type!=.Regular {return}
            bytes,e:=os.read_entire_file(full,context.allocator)
            if e!=nil {return}
            data=bytes
        }
        defer delete(data)
        n:=0
        for c,i in data {
            if c=='\r' && i+1<len(data) && data[i+1]=='\n' {continue}
            data[n]=c
            n+=1
        }
        digest:=store.address_of_bytes(data[:n])
        blake3.update(&h,transmute([]u8)path)
        blake3.update(&h,[]u8{0})
        blake3.update(&h,digest[:])
    }
    return store.Hash(blake3.final(&h)),true
}

@(private)
live_code_paths :: proc(root,relative:string,depth:int,paths:^[dynamic]string) -> bool {
    if depth>vcs.DEPTH_MAX {return false}
    full:=project.path(root,relative,allocator=context.temp_allocator)
    info,read:=os.lstat(full,context.temp_allocator)
    if read==.Not_Exist && depth==0 {return true}
    if read!=nil || info.type!=.Directory {return false}
    entries,e:=os.read_all_directory_by_path(full,context.temp_allocator)
    if e!=nil {return false}
    for entry in entries {
        name:=entry.name
        if strings.has_prefix(name,".") || name=="testdata" || name==build.TEST_WORLDS_FILE {continue}
        if entry.type==.Symlink {return false}
        path:=project.path(relative,name,allocator=context.temp_allocator)
        if entry.type==.Directory {
            if !live_code_paths(root,path,depth+1,paths) {return false}
        } else if name==project.PLUGIN_FILE || strings.has_suffix(name,".slang") ||
                  strings.has_suffix(name,".odin") {
            if _,err:=append(paths,path);err!=nil {return false}
        }
    }
    return true
}
