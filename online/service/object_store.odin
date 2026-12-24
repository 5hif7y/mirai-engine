package service

import "core:os"
import "core:strings"
import "core:time"
import "mirai:kai"
import "mirai:kai/hub"
import "mirai:online"
import "mirai:std/blake3"
import "mirai:store"

// A digest alone is not a grant. A publisher must have supplied the bytes
// even if another publisher has an identical (possibly private) package.
Object_Key :: struct {owner:kai.Key,digest:store.Hash}

@(private)
object_dir :: proc(sv:^Service,staging:=false) -> string {
    return strings.concatenate({sv.root,staging?"/releases/uploads":"/releases/objects"},
                               context.temp_allocator)
}

@(private)
object_path :: proc(sv:^Service,key:Object_Key,staging:=false) -> string {
    return strings.concatenate({object_dir(sv,staging),"/",hub.id_text(key.owner),"-",
                                hub.id_text(key.digest)},context.temp_allocator)
}

// Where the sealed releases are among the names of the server's backend.
@(private)
objects_folder :: proc(sv:^Service) -> string {return sv.s3.cfg=={}?"releases/objects/":"releases/"}

@(private)
object_name :: proc(sv:^Service,key:Object_Key) -> string {
    return strings.concatenate({objects_folder(sv),hub.id_text(key.owner),"-",hub.id_text(key.digest)},
                               context.temp_allocator)
}

@(private)
object_head :: proc(sv:^Service,key:Object_Key) -> (size:i64,error:kai.Error) {
    return sv.blobs.head(sv.blobs.data,object_name(sv,key))
}

@(private)
object_get :: proc(sv:^Service,key:Object_Key,offset:i64,out:[]u8) -> kai.Error {
    return sv.blobs.get_range(sv.blobs.data,object_name(sv,key),offset,out)
}

@(private)
Catalog_Assets :: struct {cover,about:[]u8}

// The same bounded read verifies a staging file, a commit and an offline restore.
@(private)
object_verify :: proc(sv:^Service,key:Object_Key,size:i64,staged:="",catalog:^Catalog_Assets=nil) -> kai.Error {
    actual:i64
    if staged!="" {
        actual=hub.object_stat(staged) or_return
    } else {
        actual=object_head(sv,key) or_return
    }
    if size<=0 || actual!=size {return .Corrupt}
    buffer,e:=make([]u8,int(min(size,1<<20)),context.allocator)
    if e!=nil {return .Out_Of_Memory}
    defer delete(buffer)
    h:blake3.Hasher
    files:[2]online.Catalog_File
    for offset:i64=0;offset<size; {
        bytes:=buffer[:min(i64(len(buffer)),size-offset)]
        if staged!="" {
            hub.object_read(staged,offset,bytes) or_return
        } else {
            object_get(sv,key,offset,bytes) or_return
        }
        if catalog!=nil {
            for target,i in ([2]^[]u8{&catalog.cover,&catalog.about}) {
                path:=i==0?online.RELEASE_COVER:online.RELEASE_ABOUT
                file:=&files[i]
                if offset==0 && len(target^)==0 {
                    file^=online.release_catalog_file(bytes,path)
                    if file.offset>size-i64(file.size) {file^={}}
                }
                if file.size==0 {continue}
                start:=max(offset,file.offset)
                end:=min(offset+i64(len(bytes)),file.offset+i64(file.size))
                if start>=end {continue}
                if start==file.offset {
                    buf,err:=make([]u8,file.size,context.temp_allocator)
                    if err!=nil {return .Out_Of_Memory}
                    target^=buf
                }
                copy(target^[start-file.offset:],bytes[start-offset:end-offset])
                if end==file.offset+i64(file.size) && !online.catalog_file_valid(path,target^) {target^=nil}
            }
        }
        blake3.update(&h,bytes)
        offset+=i64(len(bytes))
    }
    return store.Hash(blake3.final(&h))==key.digest?.None:.Corrupt
}

// Scan only canonical staging names. The release lock protects quota and in-flight seals.
@(private)
staging_scan :: proc(sv:^Service,cutoff:i64=0) -> (bytes:i64,error:kai.Error) {
    files,e:=os.read_all_directory_by_path(object_dir(sv,true),context.temp_allocator)
    if e!=nil {
        if code,ok:=e.(os.General_Error);ok && code==.Not_Exist {return}
        return 0,.Io
    }
    for x in files {
        key:Object_Key
        if x.type!=.Regular || len(x.name)!=129 || x.name[64]!='-' ||
           !kai.hex_parse(x.name[:64],key.owner[:]) ||
           !kai.hex_parse(x.name[65:],key.digest[:]) ||
           x.size<0 || x.size>max(i64)-bytes {return 0,.Io}
        if cutoff>0 && time.to_unix_seconds(x.modification_time)<=cutoff &&
           !sv.sealing[key] && os.remove(object_path(sv,key,true))==nil {continue}
        bytes+=x.size
        usage:=sv.staged[key.owner]
        usage.bytes+=x.size
        usage.files+=1
        sv.staged[key.owner]=usage
    }
    return
}

