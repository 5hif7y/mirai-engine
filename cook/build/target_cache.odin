package build

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "mirai:cook/workspace"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:store"

// The library of a project is what its generated world compiles to against
// the declarations of the engine and of its plugin libraries, so the same
// project in another folder (a copy, a checkout, the workspace of a live
// session) builds the same library. The cache every checkout of the
// repository shares keeps it by what it was built from, and only the first
// folder compiles it. A live build may also share a signed entry.
//
// What a compile reads is known once it ends, so an entry is found in two
// steps. Its name carries what is known before (target_cache_key) and the
// fingerprint of what the compiler read; beside the library it lists those
// sources by the folder they are under. A folder takes the library when its
// own files under those names give that fingerprint.

@(private)
TARGET_CACHE :: "targets"

// Counts in the key of every entry: a change of what an entry holds leaves
// the ones written before unread until the cache drops them.
@(private)
TARGET_CACHE_VERSION :: 3

// How many libraries of projects the shared cache keeps, the last used
// first, including the objects of the target.
// Every change built leaves one, which the other folders with that change
// take while it is among the last.
@(private)
TARGET_CACHE_ENTRIES :: 32

// How many entries of its key a build reads its sources against, the last
// used first: a fingerprint each (60 ms for the 1800 sources of the game
// template) before a build that misses compiles.
@(private)
TARGET_CACHE_TRIES :: 3

// The library hash and size, source list hash and linker archive hash,
// followed by one source per line.
@(private)
TARGET_CACHE_SOURCES :: "sources"

// The folders the sources of a build are named by in an entry.
@(private)
Target_Roots :: struct {
    folders:[2]string, // the project and the engine, the longer first: one may hold the other
    names:[2]string,   // what a path under each starts with in an entry
    shared:[3]string,  // what every folder of the machine reads in the same place: the dependencies of the engine, the folder of the compiler and ODIN_ROOT; "": none
}

// What an entry holds besides its library.
@(private)
Target_Entry :: struct {
    folder:string,
    hash:u64,         // the fingerprint of what the library was built from, which the folder is named after
    library_hash:u64, // of the bytes of the library
    link_hash:u64,    // of the command and objects together
    library_size:int, // bytes
    sources:[]string, // what its compiler read, in the folders of the job that reads it
}

// Whether the library of the job goes to and comes from the shared cache:
// the one of a project, built without debug information, which stays with
// the objects of the folder that compiled it. The game is built whole from
// the sources into the folder it ships from.
@(private)
target_cached :: proc(job:^Job) -> bool {
    return job.target!=.Game && job.action==.Build && !slice.contains(job.flags,"-debug")
}

// What the entries a build may take are named after before it knows what a
// compile reads: the compiler, the flags and the plugin libraries the target
// links, each named after what it is built from.
@(private)
target_cache_prefix :: proc(job:^Job) -> string {
    key,_:=fingerprint(job.engine_root,job.compiler,job.flags,nil,project_folder=job.root)
    key=base.hash_combine(key,TARGET_CACHE_VERSION)
    for &lib in job.plugins {key=base.hash_combine(key,base.name_hash(lib.file))}
    names:=TARGET_NAMES
    return fmt.tprintf("%s-%016x-",names[job.target],key)
}

@(private)
target_cache_folder :: proc(job:^Job) -> string {
    return workspace.cache_folder(job.engine_root,TARGET_CACHE,context.temp_allocator)
}

@(private)
target_roots :: proc(job:^Job) -> Target_Roots {
    temp:=context.temp_allocator
    folder,engine:=slashes(job.root,temp),slashes(job.engine_root,temp)
    roots:=Target_Roots{folders={folder,engine},names={"<project>","<root>"}}
    if len(engine)>len(folder) {roots.folders,roots.names={engine,folder},{"<root>","<project>"}}
    roots.shared[0]=workspace.deps_folder(job.engine_root,temp)
    roots.shared[1]=job.compiler[:max(strings.last_index_byte(job.compiler,'/'),0)]
    if configured,found:=os.lookup_env("ODIN_ROOT",temp);found {roots.shared[2]=strings.trim_right(slashes(configured,temp),"/")}
    return roots
}

@(private)
path_under :: proc(path,folder:string) -> bool {
    return folder!="" && len(path)>len(folder) && path[len(folder)]=='/' && project.path_same(path[:len(folder)],folder)
}

// Whether a path is one an entry lists: on a line of its own, and it names
// nothing through the folder above another.
@(private)
target_source_plain :: proc(path:string) -> bool {
    if strings.contains_any(path,"\n\r\x00\\") {return false}
    rest:=path
    for part in strings.split_iterator(&rest,"/") {
        if part==".." {return false}
    }
    return true
}

// The name of a source in an entry: its path from the project or the engine,
// or the path itself under what the machine shares. False for a source
// elsewhere, such as a package a project imports from beside its folder:
// another folder reads another one there, and the build is not kept.
@(private)
target_source_name :: proc(source:string,roots:Target_Roots) -> (name:string,ok:bool) {
    if !target_source_plain(source) {return "",false}
    for folder,i in roots.folders {
        if path_under(source,folder) {return strings.concatenate({roots.names[i],source[len(folder):]},context.temp_allocator),true}
    }
    for folder,i in roots.shared {
        if path_under(source,folder) {return fmt.tprintf("<shared%d>%s",i,source[len(folder):]),true}
    }
    return "",false
}

// The source an entry names, in the folders of this job. False for a name
// target_source_name does not give for them.
@(private)
target_source_path :: proc(name:string,roots:Target_Roots) -> (path:string,ok:bool) {
    if !target_source_plain(name) {return "",false}
    for prefix,i in roots.names {
        if path_under(name,prefix) {return strings.concatenate({roots.folders[i],name[len(prefix):]},context.temp_allocator),true}
    }
    for folder,i in roots.shared {
        prefix:=fmt.tprintf("<shared%d>",i)
        if folder!="" && path_under(name,prefix) {
            return strings.concatenate({folder,name[len(prefix):]},context.temp_allocator),true
        }
    }
    return "",false
}

// What an entry lists, with its sources in the folders of roots. False when
// the list is not as it was written, and the entry is removed, or it names
// what these folders do not have.
@(private)
target_entry_read :: proc(folder:string,roots:Target_Roots) -> (entry:Target_Entry,ok:bool) {
    name:=os.base(folder)
    entry.folder=folder
    entry.hash=strconv.parse_u64_of_base(name[strings.last_index_byte(name,'-')+1:],16) or_return
    data,error:=os.read_entire_file(project.path(folder,TARGET_CACHE_SOURCES,allocator=context.temp_allocator),context.temp_allocator)
    if error!=nil || !target_entry_decode(&entry,roots,string(data)) {
        remove_later({folder})
        return entry,false
    }
    return entry,true
}

@(private)
target_entry_decode :: proc(entry:^Target_Entry,roots:Target_Roots,text:string) -> bool {
    header,_,listed:=strings.partition(text,"\n")
    fields:=strings.fields(header,context.temp_allocator)
    whole:=len(fields)==4
    listed_hash:u64
    if whole {
        hashed,sized,checked,linked:bool
        entry.library_hash,hashed=strconv.parse_u64_of_base(fields[0],16)
        entry.library_size,sized=strconv.parse_int(fields[1],10)
        listed_hash,checked=strconv.parse_u64_of_base(fields[2],16)
        entry.link_hash,linked=strconv.parse_u64_of_base(fields[3],16)
        whole=hashed && sized && checked && linked && listed_hash==base.hash64(transmute([]u8)listed)
    }
    if !whole || entry.library_size<=0 {return false}
    sources:=make([dynamic]string,context.temp_allocator)
    for line in strings.split_lines_iterator(&listed) {
        path,ok:=target_source_path(line,roots)
        if !ok {return false}
        if _,err:=append(&sources,path);err!=nil {return false}
    }
    entry.sources=sources[:]
    return len(sources)>0
}

// The entry of the shared cache built from what this folder has: among those
// of the key of the job, the last used first, the one whose sources, read
// here, give the fingerprint it is named after.
@(private)
target_cache_find :: proc(job:^Job) -> (entry:Target_Entry,found:bool) {
    if !target_cached(job) {return}
    listed,_:=os.read_all_directory_by_path(target_cache_folder(job),context.temp_allocator)
    prefix:=target_cache_prefix(job)
    Candidate :: struct {folder:string,used:time.Time}
    candidates:=make([dynamic]Candidate,context.temp_allocator)
    for item in listed {
        // Not one being written or removed.
        if item.type!=.Directory || !strings.has_prefix(item.name,prefix) || strings.contains(item.name,".") {continue}
        used,stat_error:=os.modification_time_by_path(project.path(item.fullpath,CACHE_COMPLETE,allocator=context.temp_allocator))
        if stat_error==nil {append(&candidates,Candidate{slashes(item.fullpath,context.temp_allocator),used})}
    }
    slice.sort_by(candidates[:],proc(a,b:Candidate) -> bool {return time.diff(b.used,a.used)>0})
    roots:=target_roots(job)
    for candidate in candidates[:min(len(candidates),TARGET_CACHE_TRIES)] {
        entry=target_entry_read(candidate.folder,roots) or_continue
        if current,_:=fingerprint(job.engine_root,job.compiler,job.flags,entry.sources,project_folder=job.root);current==entry.hash {return entry,true}
    }
    return target_remote_find(job)
}

// A command names the object folder as well as files of the project and
// engine. Mask the longest paths first, including native Windows paths.
@(private)
target_link_command :: proc(job:^Job,record:Link_Record,store:bool) -> string {
    roots:=target_roots(job)
    command:=record.command
    for i in 0..<3 {
        path,name:=record.folder,"<objects>"
        if i>0 {path,name=roots.folders[i-1],roots.names[i-1]}
        for native in 0..<(ODIN_OS==.Windows?2:1) {
            if native==1 {
                path,_=strings.replace_all(path,"/","\\",context.temp_allocator)
            }
            separator:="/" if native==0 else "\\"
            from:=strings.concatenate({path,separator},context.temp_allocator)
            to:=strings.concatenate({name,separator},context.temp_allocator)
            if !store {from,to=to,from}
            command,_=strings.replace_all(command,from,to,context.temp_allocator)
        }
    }
    return command
}

@(private)
target_link_store :: proc(job:^Job,w:^serial.Writer) -> bool {
    record:=link_record_read(job.link_file,context.temp_allocator) or_return
    if !project.path_same(os.dir(record.folder),objects_root(job.root,context.temp_allocator)) {return false}
    files,e:=os.read_all_directory_by_path(record.folder,context.temp_allocator)
    if e!=nil || len(files)==0 {return false}
    serial.write_u64(w,record.hash)
    serial.write_string(w,target_link_command(job,record,true))
    for file in files {
        if file.type!=.Regular {return false}
        data,error:=os.read_entire_file(file.fullpath,context.allocator)
        defer delete(data)
        if error!=nil {return false}
        serial.write_string(w,file.name)
        serial.write_string(w,string(data))
    }
    return w.overflow==0
}

@(private)
target_link_take :: proc(job:^Job,entry:Target_Entry) -> (ok:bool) {
    a:=context.temp_allocator
    bytes,e:=os.read_entire_file(project.path(entry.folder,"objects",allocator=a),context.allocator)
    defer delete(bytes)
    if e!=nil || base.hash64(bytes)!=entry.link_hash {
        remove_later({entry.folder})
        return false
    }
    r:=serial.reader_init(bytes)
    record:=Link_Record{hash=serial.read_u64(&r),command=serial.read_string(&r)}
    root:=objects_root(job.root,a)
    if r.failed || record.command=="" || serial.reader_remaining(&r)==0 {return false}
    if old,had:=link_record_read(job.link_file,a);had {
        if !project.path_same(os.dir(old.folder),root) {
            if os.remove(job.link_file)!=nil {return false}
        } else if link_record_stands(old,record.hash) {return true}
    }
    if os.make_directory_all(root)!=nil && !os.is_dir(root) {return false}
    folder,err:=os.make_directory_temp(root,"target-*",a)
    if err!=nil {return false}
    defer if !ok {_=os.remove_all(folder)}
    for serial.reader_remaining(&r)>0 {
        name:=serial.read_string(&r)
        data:=serial.read_string(&r)
        if r.failed || name=="" || name=="." || name==".." ||
           strings.contains_any(name,"/\\:\x00") {return false}
        if os.write_entire_file(project.path(folder,name,allocator=a),data)!=nil {return false}
    }
    record.folder=slashes(folder,a)
    record.command=target_link_command(job,record,false)
    link_record_write(job.link_file,record)
    return os.is_file(job.link_file)
}

// Publishes the library of an entry in place of the one the job has, with
// what its compiler read and the stamp of that. False when the library is
// not the one the entry was written with, and the entry is removed, or it
// cannot be put in place: the target is built, and no stamp says it stands.
@(private)
target_cache_take :: proc(job:^Job,entry:Target_Entry) -> bool {
    library,error:=os.read_entire_file(project.path(entry.folder,os.base(job.published),allocator=context.temp_allocator),context.allocator)
    defer delete(library)
    if error!=nil || len(library)!=entry.library_size || base.hash64(library)!=entry.library_hash {
        remove_later({entry.folder})
        return false
    }
    if !target_link_take(job,entry) {return false}
    _=os.remove(job.stamp_file)
    for folder in ([2]string{job.work,os.dir(job.published)}) {
        if os.make_directory_all(folder)!=nil && !os.is_dir(folder) {return false}
    }
    if os.write_entire_file(job.staged,library,os.Permissions_Default)!=nil {
        _=os.remove(job.staged)
        return false
    }
    // The previous one, which a program may have loaded, is removed once it is free (job_files_remove).
    retired:=project.path(job.work,fmt.tprintf("%s.old",job.prefix),allocator=context.temp_allocator)
    if !publish(job.staged,job.published,retired) {
        _=os.remove(job.staged)
        return false
    }
    read:Dependencies
    sources,loaded:=make([dynamic]string,context.temp_allocator),make([dynamic]string,context.temp_allocator)
    for source in entry.sources {append(&sources if strings.has_suffix(source,".odin") else &loaded,source)}
    read.source_files,read.load_files=sources[:],loaded[:]
    text,marshal_error:=json.marshal(read,allocator=context.temp_allocator)
    if marshal_error!=nil || os.write_entire_file(job.sources_file,text)!=nil ||
       os.write_entire_file(job.stamp_file,fmt.tprintf("%x %s",entry.hash,job.published))!=nil {
        _=os.remove(job.stamp_file)
        return false
    }
    cache_entry_used(entry.folder)
    return true
}

// Keeps the library the job just published and stamped with hash, the
// fingerprint of sources, which its compiler read. Not when one of them is
// outside the folders an entry names (target_source_name).
@(private)
target_cache_store :: proc(job:^Job,hash:u64,sources:[]string) {
    if !target_cached(job) || len(sources)==0 {return}
    roots:=target_roots(job)
    names:=strings.builder_make(context.temp_allocator)
    for source in sources {
        name,named:=target_source_name(source,roots)
        if !named {return}
        strings.write_string(&names,name)
        strings.write_byte(&names,'\n')
    }
    entry:=project.path(target_cache_folder(job),fmt.tprintf("%s%016x",target_cache_prefix(job),hash),allocator=context.temp_allocator)
    staging,fresh:=cache_entry_begin(entry)
    if !fresh {return}
    library,error:=os.read_entire_file(job.published,context.allocator)
    defer delete(library)
    objects:serial.Writer
    serial.writer_init(&objects)
    defer serial.writer_destroy(&objects)
    if !target_link_store(job,&objects) {
        _=os.remove_all(staging)
        return
    }
    data:=serial.writer_bytes(&objects)
    listed:=strings.to_string(names)
    list:=fmt.tprintf("%016x %d %016x %016x\n%s",base.hash64(library),len(library),
        base.hash64(transmute([]u8)listed),base.hash64(data),listed)
    if error!=nil || !target_entry_write(staging,job,list,library,data) {
        _=os.remove_all(staging)
        return
    }
    cache_entry_commit(entry,staging,TARGET_CACHE_ENTRIES)
    if job.targets.give==nil || !cache_entry_complete(entry) {return}
    key,ok:=target_remote_key(job)
    if !ok {return}
    total:=len(list)+len(library)+len(data)+96
    if total>TARGET_REMOTE_BYTES {return}
    w:serial.Writer
    serial.writer_init(&w,total)
    defer serial.writer_destroy(&w)
    serial.write_bytes(&w,key[:])
    serial.write_u64(&w,hash)
    serial.write_string(&w,list)
    serial.write_string(&w,string(library))
    serial.write_string(&w,string(data))
    if w.overflow==0 {job.targets.give(job.targets.user,key,serial.writer_bytes(&w))}
}

@(private)
target_entry_write :: proc(folder:string,job:^Job,list:string,library,objects:[]u8) -> bool {
    a:=context.temp_allocator
    return os.write_entire_file(project.path(folder,os.base(job.published),allocator=a),library)==nil &&
        os.write_entire_file(project.path(folder,"objects",allocator=a),objects)==nil &&
        os.write_entire_file(project.path(folder,TARGET_CACHE_SOURCES,allocator=a),list)==nil
}

// take returns caller-owned bytes from an authenticated writer or nil.
Target_Source :: struct {
    user:rawptr,
    code:store.Hash,
    take:proc(user:rawptr,key:store.Hash,limit:int) -> []u8,
    give:proc(user:rawptr,key:store.Hash,bytes:[]u8),
}

@(private)
TARGET_REMOTE_BYTES :: 512<<20

@(private)
target_remote_key :: proc(job:^Job) -> (store.Hash,bool) {
    if job.targets.code=={} || job.target!=.Editor || job.engine_folder=="" {return {},false}
    stamp:=engine_stamp_of(job.engine_folder,context.temp_allocator)
    if stamp=="" {return {},false}
    hex:[64]u8
    text:=fmt.tprintf("%v/%v/%s/%s/%s",ODIN_OS,ODIN_ARCH,target_cache_prefix(job),
                      store.hex(job.targets.code,&hex),stamp)
    return store.address_of_bytes(transmute([]u8)text),true
}

// Verify the dependency list against this checkout before admitting an entry
// to the local cache. The local reader then installs and rebases the objects.
@(private)
target_remote_find :: proc(job:^Job) -> (entry:Target_Entry,found:bool) {
    if job.targets.take==nil {return}
    key,ok:=target_remote_key(job)
    if !ok {return}
    bytes:=job.targets.take(job.targets.user,key,TARGET_REMOTE_BYTES)
    defer delete(bytes)
    if len(bytes)==0 || len(bytes)>TARGET_REMOTE_BYTES {return}
    r:=serial.reader_init(bytes)
    if !slice.equal(serial.read_bytes(&r,len(key)),key[:]) {return}
    entry.hash=serial.read_u64(&r)
    list:=serial.read_string(&r)
    library:=transmute([]u8)serial.read_string(&r)
    objects:=transmute([]u8)serial.read_string(&r)
    if r.failed || serial.reader_remaining(&r)!=0 || len(list)>8<<20 ||
       !target_entry_decode(&entry,target_roots(job),list) || len(library)!=entry.library_size ||
       base.hash64(library)!=entry.library_hash || base.hash64(objects)!=entry.link_hash {return}
    hash,_:=fingerprint(job.engine_root,job.compiler,job.flags,entry.sources,project_folder=job.root)
    if hash!=entry.hash {return}
    name:=fmt.tprintf("%s%016x",target_cache_prefix(job),hash)
    entry.folder=project.path(target_cache_folder(job),name,allocator=context.temp_allocator)
    staging,fresh:=cache_entry_begin(entry.folder)
    if fresh {
        if !target_entry_write(staging,job,list,library,objects) {
            _=os.remove_all(staging)
            return
        }
        cache_entry_commit(entry.folder,staging,TARGET_CACHE_ENTRIES)
    }
    return entry,cache_entry_complete(entry.folder)
}
