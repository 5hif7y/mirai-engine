package editor

import "core:os"
import "core:slice"
import "core:strings"
import "mirai:asset"
import "mirai:cook/build"
import vcs "mirai:kai"
import "mirai:platform"
import "mirai:project"
import "mirai:store"

// Imports stage their target directory. Code tasks index only the source
// folders in a detached project. Scene edits go straight to the live World.

LIVE_STAGE_FILES :: 1<<14  // files a stage holds at most
LIVE_STAGE_BYTES :: 256<<20 // maximum source bytes copied into a stage
LIVE_STAGE_DEPTH :: 16      // folders under the stage

Live_Stage :: struct {
    folder:string, // absolute, with forward slashes; "" when there is none
    // What each file of the copy held, by its path in the stage. Zero: an empty
    // stand-in for a file of the project the stage does not copy, which keeps
    // its name taken.
    before:map[string]store.Hash,
    originals:map[string][]u8, // shares path keys with before, only for mergeable files
    project:bool,
}

// A new empty stage under parent ("": the folder of the system for temporary files).
live_stage_open :: proc(stage:^Live_Stage,parent,pattern:string) -> bool {
    live_stage_close(stage)
    parent:=parent
    if parent=="" {
        ok:bool
        parent,ok=platform.path_temporary_folder(context.temp_allocator)
        if !ok {return false}
    }
    folder,error:=os.make_directory_temp(parent,pattern,context.temp_allocator)
    if error!=nil {return false}
    forward,_:=strings.replace_all(folder,"\\","/",context.temp_allocator)
    stage.folder=strings.clone(forward)
    return true
}

// Removes the stage with what it holds.
live_stage_close :: proc(stage:^Live_Stage) {
    if stage.folder!="" {_=os.remove_all(stage.folder)}
    delete(stage.folder)
    for _,bytes in stage.originals {delete(bytes)}
    delete(stage.originals)
    for path in stage.before {delete(path)}
    delete(stage.before)
    stage^={}
}

// Whether a path of a stage can name a file of the project: relative, with
// forward slashes, without empty, dot or dot-dot names, without a drive.
live_stage_path_valid :: proc(path:string) -> bool {
    return vcs.path_valid(path) && path[0]!='.' && !strings.contains(path,"/.")
}

@(private)
live_generated :: proc(path:string) -> bool {
    return strings.equal_fold(path,"game/shaders/shaders_gen.odin") ||
        strings.equal_fold(path[max(strings.last_index_byte(path,'/')+1,0):],build.TEST_WORLDS_FILE)
}

// The author and receiver agree on which sources can be integrated.
live_task_path :: proc(path:string) -> bool {
    names:=project.FOLDER_NAMES
    folder:=path[:max(strings.index_byte(path,'/'),0)]
    return (folder==names[.Game] || folder==names[.Editor]) && strings.has_suffix(path,".odin") &&
        !live_generated(path) && !strings.contains(path,"/testdata/")
}

@(private)
live_stage_paths :: proc(stage:^Live_Stage,paths:^[dynamic]string) -> bool {
    if !stage.project {return live_walk(stage.folder,"",.Stage,paths)}
    names:=project.FOLDER_NAMES
    // Guard the other inputs of a build as well. A private shader or
    // manifest edit could make code compile only for its author.
    for folder in ([]project.Folder{.Game,.Editor,.Shaders}) {
        if !live_walk(stage.folder,names[folder],.Stage,paths) {return false}
    }
    if !live_walk(stage.folder,names[.Plugins],.Code,paths) {return false}
    if info,e:=os.lstat(project.path(stage.folder,project.PROJECT_FILE,allocator=context.temp_allocator),context.temp_allocator);e==nil {
        if info.type!=.Regular {return false}
        append(paths,project.PROJECT_FILE)
    } else if e!=.Not_Exist {return false}
    return len(paths)<=LIVE_STAGE_FILES
}

@(private)
live_stage_index :: proc(stage:^Live_Stage) -> string {
    stage.project=true
    paths:=make([dynamic]string,context.temp_allocator)
    if !live_stage_paths(stage,&paths) {return "The project holds too many files for a task"}
    reserved:=0
    for path in paths {
        if live_generated(path) || !live_stage_path_valid(path) {continue}
        data,e:=os.read_entire_file(project.path(stage.folder,path,allocator=context.temp_allocator),context.allocator)
        if e!=nil {return "A project file could not be read for the task"}
        key:=strings.clone(path)
        stage.before[key]=store.address_of_bytes(data)
        if live_task_path(path) && len(data)<=LIVE_PROPOSAL_BYTES-reserved {
            stage.originals[key]=data
            reserved+=len(data)
        } else {delete(data)}
    }
    return ""
}

// Prepares the stage of an import into folder of the assets of a project
// (relative to them): every file under it that an earlier import of source
// (its name) wrote is copied, so the import finds its ids and what was edited
// in it, and every other file is an empty stand-in that keeps its name taken.
live_stage_copy_imported :: proc(stage:^Live_Stage,assets,folder,source:string) -> string {
    paths:=make([dynamic]string,context.temp_allocator)
    if !live_walk(assets,folder,.Stage,&paths) {return "The folder holds too many files to import into it"}
    types:asset.Types
    asset.types_init(&types,context.temp_allocator)
    names:=project.FOLDER_NAMES
    total:=0
    for path in paths {
        full:=project.path(assets,path,allocator=context.temp_allocator)
        staged:=project.path(names[.Assets],path,allocator=context.temp_allocator)
        _,info,imported,_:=asset.import_peek(full,&types)
        if !imported || strings.truncate_to_byte(string(info.source[:]),0)!=source {
            if !live_stage_put(stage,staged,nil,stand_in=true) {return strings.concatenate({path," could not be staged"},context.temp_allocator)}
            continue
        }
        data,error:=os.read_entire_file(full,context.temp_allocator)
        if error!=nil {return strings.concatenate({path," could not be read to stage it"},context.temp_allocator)}
        total+=len(data)
        if total>LIVE_STAGE_BYTES {return "What earlier imports of the source wrote is too large to stage"}
        if !live_stage_put(stage,staged,data) {return strings.concatenate({path," could not be staged"},context.temp_allocator)}
    }
    return ""
}

// The files of the stage whose content differs from what it was given, as
// changes for live_submit, with their data in allocator (live_stage_changes_free).
// keep chooses the paths that may be proposed; skipped counts the others the
// stage has that it was not given or that changed, removed those it was given
// that are gone. A stand-in written over is a problem: the stage was not to
// change it.
live_stage_changes :: proc(stage:^Live_Stage,keep:proc(path:string) -> bool,allocator:=context.allocator) -> (changes:[dynamic]Live_Change,skipped,removed:int,problem:string) {
    changes=make([dynamic]Live_Change,allocator)
    paths:=make([dynamic]string,context.temp_allocator)
    if !live_stage_paths(stage,&paths) {return changes,0,0,"The stage holds too many files to propose"}
    seen:=make(map[string]bool,context.temp_allocator)
    total:=0
    for path in paths {
        if stage.project && live_generated(path) {continue}
        seen[path]=true
        full:=project.path(stage.folder,path,allocator=context.temp_allocator)
        data,error:=os.read_entire_file(full,allocator)
        if error!=nil {
            live_stage_changes_free(&changes,allocator)
            return changes,0,0,strings.concatenate({path," could not be read from the stage"},context.temp_allocator)
        }
        before,given:=stage.before[path]
        if given && before=={} {
            delete(data,allocator)
            if len(data)==0 {continue}
            live_stage_changes_free(&changes,allocator)
            return changes,0,0,strings.concatenate({path," holds a file of the project the stage did not copy"},context.temp_allocator)
        }
        if given && store.address_of_bytes(data)==before {delete(data,allocator);continue}
        if !keep(path) || !live_stage_path_valid(path) {delete(data,allocator);skipped+=1;continue}
        total+=len(data)
        if total>LIVE_STAGE_BYTES {
            delete(data,allocator)
            live_stage_changes_free(&changes,allocator)
            return changes,0,0,"The changes are too large to propose"
        }
        original:=stage.originals[path]
        base_data:[]u8
        if len(original)>0 && len(original)<=LIVE_PROPOSAL_BYTES-total {base_data=slice.clone(original,allocator)}
        append(&changes,Live_Change{path=strings.clone(path,allocator),before=before,data=data,base_data=base_data})
    }
    for path,before in stage.before {
        if before!={} && path not_in seen {removed+=1}
    }
    return
}

live_stage_changes_free :: proc(changes:^[dynamic]Live_Change,allocator:=context.allocator) {
    for change in changes {delete(change.path,allocator);delete(change.data,allocator);delete(change.base_data,allocator)}
    delete(changes^)
    changes^=nil
}

// Writes data at path of the stage and keeps what it holds; a stand-in is empty.
@(private="file")
live_stage_put :: proc(stage:^Live_Stage,path:string,data:[]u8,stand_in:=false) -> bool {
    if !live_stage_path_valid(path) || path in stage.before {return false}
    full:=project.path(stage.folder,path,allocator=context.temp_allocator)
    if folder:=full[:max(strings.last_index_byte(full,'/'),0)];folder!="" && !os.is_dir(folder) {
        if os.make_directory_all(folder)!=nil {return false}
    }
    if os.write_entire_file(full,data)!=nil {return false}
    stage.before[strings.clone(path)]=stand_in?{}:store.address_of_bytes(data)
    return true
}

// Staging skips links. A build could follow them beyond what its hash reads.
@(private)
Live_Walk :: enum u8 {Stage,Code}

@(private)
live_walk :: proc(root,relative:string,walk:Live_Walk,paths:^[dynamic]string,depth:=0,ignore:^vcs.Ignore=nil) -> bool {
    code:=walk==.Code
    if depth>(code?vcs.DEPTH_MAX:LIVE_STAGE_DEPTH) {return false}
    full:=project.path(root,relative,allocator=context.temp_allocator)
    if depth==0 {
        if ignore!=nil {
            if _,_,hit:=vcs.ignore_entry(ignore,relative,true);hit {return true}
        }
        info,e:=os.lstat(full,context.temp_allocator)
        if e==.Not_Exist {return true}
        if e!=nil || info.type!=.Directory {return false}
    }
    entries,error:=os.read_all_directory_by_path(full,context.temp_allocator)
    if error!=nil {return false}
    if !code {slice.sort_by(entries,proc(a,b:os.File_Info) -> bool {return a.name<b.name})}
    for entry in entries {
        name:=entry.name
        if name=="" || name[0]=='.' || code && (name=="testdata" || name==build.TEST_WORLDS_FILE) {continue}
        path:=project.path(relative,name,allocator=context.temp_allocator)
        if ignore!=nil {
            if _,_,hit:=vcs.ignore_entry(ignore,path,entry.type==.Directory);hit {continue}
        }
        if entry.type==.Directory {
            if !live_walk(root,path,walk,paths,depth+1,ignore) {return false}
            continue
        }
        if code {
            if entry.type!=.Regular {return false}
            if name!=project.PLUGIN_FILE && !strings.has_suffix(name,".slang") && !strings.has_suffix(name,".odin") {continue}
        } else {
            if entry.type!=.Regular {continue}
            if len(paths)>=LIVE_STAGE_FILES {return false}
        }
        if _,e:=append(paths,path);e!=nil {return false}
    }
    return true
}
