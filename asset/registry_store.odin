package asset

import "base:intrinsics"
import "core:mem"
import "core:slice"
import "core:strings"
import "mirai:std/base"
import "mirai:store"

// Virtual store backing for a Registry's root: files live as content-addressed
// objects in a borrowed store.Store and are probed and read by parts without
// copying any file to disk. Disk mounts (engine/plugin/guest) still scan on
// disk alongside the virtual root, and r.memory always takes precedence.

// Backs the registry root virtually with entries in s and scans it (plus any
// disk mounts and memory overrides). Invalid if r or s is nil, or any entry
// path is malformed.
registry_store_set :: proc(r:^Registry,s:^store.Store,entries:[]Registry_Store_Entry) -> Error {
    if r==nil || r.allocator.procedure==nil || s==nil {return .Invalid}
    next,next_err:=make(map[string]Registry_Store_Entry,len(entries),r.allocator)
    if next_err!=nil {return .Out_Of_Memory}
    failed:=true
    defer if failed {
        for path in next {delete(path,r.allocator)}
        delete(next)
    }
    for entry in entries {
        path,path_err:=registry_store_path_clean(entry.path,context.temp_allocator)
        if path_err!=.None {return path_err}
        if registry_skipped(path) {continue}
        if existing,seen:=next[path];seen {
            next[existing.path]={path=existing.path,address=entry.address,size=entry.size}
            continue
        }
        owned,alloc_err:=strings.clone(path,r.allocator)
        if alloc_err!=nil {return .Out_Of_Memory}
        _,slot,_,map_err:=map_entry(&next,owned)
        if map_err!=nil {
            delete(owned,r.allocator)
            return .Out_Of_Memory
        }
        slot^={path=owned,address=entry.address,size=entry.size}
    }
    for path in r.store_entries {delete(path,r.allocator)}
    delete(r.store_entries)
    r.store=s
    r.store_entries=next
    failed=false
    return registry_scan(r)
}

// Detaches virtual store backing from the registry root, removing root files
// and folders while preserving disk mounts and in-memory entries.
registry_store_clear :: proc(r:^Registry) -> Error {
    if r==nil || r.allocator.procedure==nil {return .Invalid}
    if r.store==nil && len(r.store_entries)==0 {return .None}
    for path in r.store_entries {delete(path,r.allocator)}
    clear(&r.store_entries)
    r.store=nil
    r.revision+=1
    gone:=make([dynamic]base.Asset_Id,context.temp_allocator)
    kept:=0
    for file in r.files {
        if !registry_in_mount(r,file.path) {
            if file.state==.Asset {append(&gone,file.id)}
            delete(file.path,r.allocator)
            continue
        }
        r.files[kept]=file
        kept+=1
    }
    base.truncate(&r.files,kept)
    kept=0
    for folder in r.folders {
        if !registry_in_mount(r,folder) {delete(folder,r.allocator);continue}
        r.folders[kept]=folder
        kept+=1
    }
    base.truncate(&r.folders,kept)
    indexed:=registry_index(r)
    if len(r.memory)>0 {
        for &held in r.memory {
            if registry_memory_record(r,&held)!=.None {indexed=.Out_Of_Memory}
        }
        if again:=registry_index(r);again!=.None {indexed=again}
    }
    for id in gone {registry_note_removed(r,id)}
    return indexed
}

// The store address of a virtual root path, when the registry is store-backed.
// Does not check memory overrides.
registry_store_find :: proc(r:^Registry,path:string) -> (address:store.Hash,ok:bool) {
    entry:=registry_store_entry_find(r,path) or_return
    return entry.address,true
}

// Whether path belongs to the virtual store root (not absolute or in a disk mount).
registry_store_owns :: proc(r:^Registry,path:string) -> bool {
    return r!=nil && r.store!=nil && !registry_outside(path) && !registry_in_mount(r,path)
}

// Reads the raw bytes of a virtual store entry (asset or plain file) into a
// standard slice owned by allocator (freed with delete). Ignores r.memory.
registry_store_bytes :: proc(r:^Registry,path:string,allocator:=context.allocator,limit:=u64(DEFAULT_MEMORY_LIMIT)) -> (data:[]u8,error:Error) {
    address,in_store:=registry_store_find(r,path)
    if !in_store {return nil,.Not_Found}
    o,open_err:=store.object_open(r.store,address)
    if open_err!=.None {return nil,object_error(open_err)}
    if len(store.object_meta(&o))>0 {
        store.object_close(&o)
        raw:=object_file(r.store,address,context.temp_allocator,limit) or_return
        defer mem.free_bytes(raw,context.temp_allocator)
        out,alloc_err:=make([]u8,len(raw),allocator)
        if alloc_err!=nil {return nil,.Out_Of_Memory}
        copy(out,raw)
        return out,.None
    }
    defer store.object_close(&o)
    size:=store.object_size(&o)
    if size>limit {return nil,.Too_Large}
    out,alloc_err:=make([]u8,int(size),allocator)
    if alloc_err!=nil {return nil,.Out_Of_Memory}
    if size>0 {
        if read_err:=store.object_read(&o,0,out);read_err!=.None {
            delete(out,allocator)
            return nil,object_error(read_err)
        }
    }
    return out,.None
}

@(private)
registry_store_entry_find :: proc(r:^Registry,path:string) -> (entry:Registry_Store_Entry,ok:bool) {
    if r==nil || r.store==nil {return {},false}
    return r.store_entries[path]
}

// Opens a file of the registry for reading: from memory if held there, by
// parts from its virtual store when store-backed, or from disk otherwise.
registry_open :: proc(r:^Registry,path:string,a:^Asset,allocator:=context.allocator,limit:=u64(DEFAULT_MEMORY_LIMIT),decoder:^Decoder=nil) -> Error {
    if r==nil || a==nil {return .Invalid}
    a^={}
    if held,found:=registry_memory_find(r,path);found {
        if held.removed {return .Not_Found}
        if u64(len(held.data))>limit {return .Too_Large}
        data:=asset_bytes_clone(held.data,allocator) or_return
        return asset_take(a,data,allocator,limit,decoder)
    }
    if address,in_store:=registry_store_find(r,path);in_store {
        return asset_open_object(a,r.store,address,allocator,limit,decoder)
    }
    if r.store!=nil && !registry_outside(path) && !registry_in_mount(r,path) {
        return .Not_Found
    }
    full:=registry_file_path(r,path,context.temp_allocator)
    if full=="" {return .Out_Of_Memory}
    return asset_load(a,full,allocator,limit,decoder)
}

// Populates r.files and r.folders from r.store_entries during registry_scan.
@(private)
registry_store_populate :: proc(r:^Registry) -> Error {
    if len(r.store_entries)==0 {return .None}
    scratch,no_scratch:=new(store.Object_Scratch,context.temp_allocator)
    if no_scratch!=nil {return .Out_Of_Memory}
    seen_folders:=make(map[string]struct{},context.temp_allocator)
    for path,entry in r.store_entries {
        for i in 0..<len(path) {
            if path[i]!='/' {continue}
            folder:=path[:i+1]
            if folder in seen_folders {continue}
            seen_folders[folder]={}
            listed,no_folder:=strings.clone(folder,r.allocator)
            if no_folder!=nil {return .Out_Of_Memory}
            if _,no_room:=append(&r.folders,listed);no_room!=nil {
                delete(listed,r.allocator)
                return .Out_Of_Memory
            }
        }
        file:=Registry_File{first_dependency=u32(len(r.dependencies))}
        r.stats.files+=1
        r.stats.opened+=1
        registry_store_probe(r,entry,&file,&r.dependencies,scratch) or_return
        registry_file_add(r,file,path) or_return
    }
    return .None
}

// Probes a single store object's header, directory, groups and dependencies
// without reading bulk data or touching disk. Corrupt or missing store objects
// stay Broken; non-asset objects become Other.
@(private)
registry_store_probe :: proc(r:^Registry,entry:Registry_Store_Entry,file:^Registry_File,dependencies:^[dynamic]base.Asset_Id,scratch:^store.Object_Scratch) -> Error {
    file.size=i64(min(entry.size,u64(max(i64))))
    file.time=registry_store_time(entry.address)
    file.state=.Broken
    o,open_error:=store.object_open(r.store,entry.address,scratch)
    if open_error!=.None {return .Out_Of_Memory if open_error==.Out_Of_Memory else .None}
    defer store.object_close(&o)
    meta:=store.object_meta(&o)
    if len(meta)==0 {
        return registry_store_probe_flat(r,&o,file,dependencies)
    }
    header,header_error:=header_read(meta)
    if header_error==.Not_An_Asset || (header_error==.Truncated && (len(meta)<4 || intrinsics.unaligned_load((^u32)(raw_data(meta)))!=MAGIC)) {
        file.state=.Other
        if file.size==0 {file.size=i64(min(store.object_size(&o),u64(max(i64))))}
        return .None
    }
    if header_error!=.None {return .None}
    count:=int(header.chunk_count)
    groups:=store.object_groups(&o)
    if len(meta)!=HEADER_SIZE+count*CHUNK_ENTRY_SIZE || len(groups)!=count {return .None}
    blob:=Blob{data=meta,header=header}
    total:=u64(0)
    end:=u64(HEADER_SIZE+count*CHUNK_ENTRY_SIZE)
    has_schema,has_tables:=false,false
    deps_group:=-1
    for i in 0..<count {
        ce:=blob_chunk(&blob,i)
        if !chunk_entry_check(header,ce) || ce.offset<end {return .None}
        end=ce.offset+ce.size
        g:=groups[i]
        next:=groups[i+1].offset if i+1<count else store.object_size(&o)
        if g.tag!=u32(ce.tag) || g.index!=u32(ce.index) || next<g.offset || next-g.offset!=ce.size {return .None}
        total+=ce.uncompressed_size
        if total>DEFAULT_MEMORY_LIMIT {return .None}
        switch ce.tag {
        case TAG_SCHM: has_schema=true
        case TAG_TDIR: has_tables=true
        case TAG_DEPS: deps_group=i
        }
    }
    if header.total_size!=end || !has_schema || !has_tables {return .None}
    file.size=i64(min(header.total_size,u64(max(i64))))
    file.id,file.owner,file.kind,file.kind_version,file.flags,file.content_hash=
        header.id,header.owner,header.kind,header.kind_version,header.flags,header.content_hash
    if deps_group>=0 {
        ce:=blob_chunk(&blob,deps_group)
        dep_count:=ce.uncompressed_size/size_of(base.Asset_Id)
        if ce.uncompressed_size%size_of(base.Asset_Id)!=0 || dep_count>REGISTRY_MAX_DEPENDENCIES || ce.compression!=.None || ce.size!=ce.uncompressed_size {
            return .None
        }
        if dep_count>0 {
            stored,no_stored:=make([]u8,int(ce.size),r.allocator)
            if no_stored!=nil {return .Out_Of_Memory}
            defer delete(stored,r.allocator)
            if read_err:=store.group_read(&o,deps_group,0,stored);read_err!=.None {
                return .Out_Of_Memory if read_err==.Out_Of_Memory else .None
            }
            first:=len(dependencies)
            if resize(dependencies,first+int(dep_count))!=nil {return .Out_Of_Memory}
            copy(mem.slice_to_bytes(dependencies[first:]),stored)
            file.dependency_count=u32(dependencies_unique(dependencies,first))
        }
    }
    file.state=.Asset
    return .None
}

// Probes a flat Kai byte-stream store object without reading bulk chunks.
@(private="file")
registry_store_probe_flat :: proc(r:^Registry,o:^store.Object,file:^Registry_File,dependencies:^[dynamic]base.Asset_Id) -> Error {
    size:=store.object_size(o)
    head:[REGISTRY_HEAD]u8
    n:=int(min(size,u64(len(head))))
    if n>0 {
        if e:=store.object_read(o,0,head[:n]);e!=.None {
            return .Out_Of_Memory if e==.Out_Of_Memory else .None
        }
    }
    header,header_error:=header_read(head[:n])
    if header_error==.Not_An_Asset || (header_error==.Truncated && (n<4 || intrinsics.unaligned_load((^u32)(raw_data(head[:])))!=MAGIC)) {
        file.state=.Other
        if file.size==0 {file.size=i64(min(size,u64(max(i64))))}
        return .None
    }
    if header_error!=.None || header.total_size!=size {return .None}
    count:=int(header.chunk_count)
    dir_size:=HEADER_SIZE+count*CHUNK_ENTRY_SIZE
    if u64(dir_size)>size {return .None}
    dir_data:=head[:dir_size]
    if dir_size>n {
        buf,alloc_err:=make([]u8,dir_size,context.temp_allocator)
        if alloc_err!=nil {return .Out_Of_Memory}
        if e:=store.object_read(o,0,buf);e!=.None {
            return .Out_Of_Memory if e==.Out_Of_Memory else .None
        }
        dir_data=buf
    }
    blob:=Blob{data=dir_data,header=header}
    total:=u64(0)
    has_schema,has_tables:=false,false
    deps_group:=-1
    for i in 0..<count {
        ce:=blob_chunk(&blob,i)
        if !chunk_entry_check(header,ce) {return .None}
        total+=ce.uncompressed_size
        if total>DEFAULT_MEMORY_LIMIT {return .None}
        switch ce.tag {
        case TAG_SCHM: has_schema=true
        case TAG_TDIR: has_tables=true
        case TAG_DEPS: deps_group=i
        }
    }
    if !has_schema || !has_tables {return .None}
    file.size=i64(min(header.total_size,u64(max(i64))))
    file.id,file.owner,file.kind,file.kind_version,file.flags,file.content_hash=
        header.id,header.owner,header.kind,header.kind_version,header.flags,header.content_hash
    if deps_group>=0 {
        ce:=blob_chunk(&blob,deps_group)
        dep_count:=ce.uncompressed_size/size_of(base.Asset_Id)
        if ce.uncompressed_size%size_of(base.Asset_Id)!=0 || dep_count>REGISTRY_MAX_DEPENDENCIES || ce.compression!=.None || ce.size!=ce.uncompressed_size {
            return .None
        }
        if dep_count>0 {
            stored,no_stored:=make([]u8,int(ce.size),r.allocator)
            if no_stored!=nil {return .Out_Of_Memory}
            defer delete(stored,r.allocator)
            if read_err:=store.object_read(o,ce.offset,stored);read_err!=.None {
                return .Out_Of_Memory if read_err==.Out_Of_Memory else .None
            }
            first:=len(dependencies)
            if resize(dependencies,first+int(dep_count))!=nil {return .Out_Of_Memory}
            copy(mem.slice_to_bytes(dependencies[first:]),stored)
            file.dependency_count=u32(dependencies_unique(dependencies,first))
        }
    }
    file.state=.Asset
    return .None
}

// Deterministic non-zero stamp below Unix nanosecond timestamps so changes to
// a store address invalidate Content_Stamp without colliding with memory_time.
@(private="file")
registry_store_time :: proc "contextless" (address:store.Hash) -> i64 {
    address:=address
    bits:=intrinsics.unaligned_load((^u64)(&address[0]))
    return i64(1+(bits&((u64(1)<<56)-1)))
}

// Normalizes separators and rejects empty, absolute, traversal or control paths.
@(private="file")
registry_store_path_clean :: proc(path:string,allocator:mem.Allocator) -> (clean:string,error:Error) {
    if path=="" {return "",.Invalid}
    buf,err:=make([]u8,len(path),allocator)
    if err!=nil {return "",.Out_Of_Memory}
    for i in 0..<len(path) {
        c:=path[i]
        if c<0x20 || c==':' {return "",.Invalid}
        buf[i]='/' if c=='\\' else c
    }
    clean=string(buf)
    if clean[0]=='/' || clean[len(clean)-1]=='/' || registry_outside(clean) {return "",.Invalid}
    rest:=clean
    for part in strings.split_iterator(&rest,"/") {
        if part=="" || part=="." || part==".." {return "",.Invalid}
    }
    return clean,.None
}

// Sorts r.folders and removes duplicates while freeing redundant copies.
@(private)
registry_folders_sort :: proc(r:^Registry) {
    if len(r.folders)<=1 {return}
    slice.sort(r.folders[:])
    kept:=1
    for i in 1..<len(r.folders) {
        if r.folders[i]==r.folders[kept-1] {
            delete(r.folders[i],r.allocator)
            continue
        }
        r.folders[kept]=r.folders[i]
        kept+=1
    }
    base.truncate(&r.folders,kept)
}
