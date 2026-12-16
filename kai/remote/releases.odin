package remote

import "core:mem"
import "core:slice"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:store"

// One grant per connection. Begin again after reconnecting to resume at
// the last byte the server kept, even if the reply to Finish was lost.
release_upload_begin :: proc(l:^Session,digest:store.Hash,size:i64) -> (
    offset:i64,sealed:bool,error:kai.Error,
) {
    if digest=={} || size<=0 || size>kai.RELEASE_BYTES_MAX {return 0,false,.Invalid_Argument}
    w:=kai.writer_make(context.temp_allocator)
    kai.write_value(&w,digest)
    kai.write_value(&w,i64le(size))
    reply:=send(l,.Release_Upload_Begin,&w) or_return
    r:=kai.Reader{data=reply}
    at:=i64(kai.read_value(&r,i64le))
    done:=kai.read_value(&r,u8)
    if r.short || r.at!=len(reply) || at<0 || at>size || done>1 || done==1 && at!=size {
        return 0,false,session_fail(l,.Corrupt)
    }
    return at,done==1,.None
}

@(private)
release_write :: proc(l:^Session,kind:kai.Msg,body:[]u8=nil,more:[]u8=nil) -> kai.Error {
    id:=ask(l,kind,body,more) or_return
    reply:=answer_wait(l,id) or_return
    if len(reply)!=0 {return session_fail(l,.Corrupt)}
    return .None
}

release_upload_chunk :: proc(l:^Session,offset:i64,bytes:[]u8) -> kai.Error {
    if offset<0 || len(bytes)==0 || len(bytes)>kai.RELEASE_CHUNK {return .Invalid_Argument}
    at:=i64le(offset)
    return release_write(l,.Release_Upload_Chunk,mem.ptr_to_bytes(&at),bytes)
}

release_upload_finish :: proc(l:^Session) -> kai.Error {
    return release_write(l,.Release_Upload_Finish)
}

// Commit independently when a build streamed its packages through the upload calls.
release_commit :: proc(l:^Session,m:^kai.Release_Manifest) -> kai.Error {
    manifest:=kai.release_manifest_encode(m) or_return
    if m.signing_key!=l.identity.key {return .Unauthorized}
    return release_write(l,.Release_Commit,manifest)
}

// Packages follow the manifest's target order. An empty slot requires an
// already sealed artifact, so a commit can be retried without local files.
release_publish :: proc(l:^Session,m:^kai.Release_Manifest,packages:[][]u8) -> kai.Error {
    manifest:=kai.release_manifest_encode(m) or_return
    if m.signing_key!=l.identity.key {return .Unauthorized}
    if len(packages)!=int(m.artifact_count) {return .Invalid_Argument}
    for bytes,i in packages {
        a:=&m.artifacts[i]
        if len(bytes)>0 && (i64(len(bytes))!=i64(a.size) ||
                            store.address_of_bytes(bytes)!=a.digest) {return .Corrupt}
        offset,sealed:=release_upload_begin(l,a.digest,i64(a.size)) or_return
        if sealed {continue}
        if len(bytes)==0 && offset!=i64(a.size) {return .Missing}
        for offset<i64(a.size) {
            end:=min(offset+kai.RELEASE_CHUNK,i64(a.size))
            release_upload_chunk(l,offset,bytes[offset:end]) or_return
            offset=end
        }
        release_upload_finish(l) or_return
    }
    return release_write(l,.Release_Commit,manifest)
}

@(private)
Release_Query :: struct #packed {
    game:kai.Game_Id,
    id:kai.Release_Id,
}

release_get :: proc(l:^Session,game:kai.Game_Id,id:kai.Release_Id={}) -> (
    manifest:kai.Release_Manifest,error:kai.Error,
) {
    if game=={} {return {},.Invalid_Argument}
    q:=Release_Query{game,id}
    bytes:=call(l,.Release_Resolve,mem.ptr_to_bytes(&q)) or_return
    m,e:=kai.release_manifest_decode(bytes)
    if e!=.None {return {},session_fail(l,e)}
    if m.game_id!=game || id!={} && id!=m.release_id {return {},session_fail(l,.Corrupt)}
    return m,.None
}

// The caller bounds the download before any allocation. Nothing escapes on
// failure, including a valid prefix of a damaged package.
release_download :: proc(l:^Session,m:^kai.Release_Manifest,target:kai.Release_Target,
                         max_bytes:i64,allocator:=context.allocator) -> (
    bytes:[]u8,error:kai.Error,
) {
    kai.release_manifest_verify(m) or_return
    for &a in m.artifacts[:m.artifact_count] {
        if a.target!=target {continue}
        if i64(a.size)>max_bytes {return nil,.Too_Large}
        out,me:=make([]u8,int(a.size),allocator)
        if me!=nil {return nil,.Out_Of_Memory}
        defer if error!=.None {delete(out,allocator)}
        q:struct #packed {game:kai.Game_Id,id:kai.Release_Id,target:kai.Release_Target,offset:i64le}
        q.game,q.id,q.target=m.game_id,m.release_id,target
        for at:=0;at<len(out); {
            q.offset=i64le(at)
            part:=call(l,.Release_Download_Chunk,mem.ptr_to_bytes(&q)) or_return
            if len(part)!=min(len(out)-at,kai.FRAME_FILL) {return nil,session_fail(l,.Corrupt)}
            at+=copy(out[at:],part)
        }
        if store.address_of_bytes(out)!=a.digest {return nil,session_fail(l,.Corrupt)}
        return out,.None
    }
    return nil,.Missing
}

release_rollback :: proc(l:^Session,game:kai.Game_Id,id:kai.Release_Id) -> kai.Error {
    if game=={} || id=={} {return .Invalid_Argument}
    q:=Release_Query{game,id}
    return release_write(l,.Release_Rollback,mem.ptr_to_bytes(&q))
}

release_list :: proc(l:^Session,game:kai.Game_Id) -> (
    head:kai.Release_Id,ids:[]kai.Release_Id,error:kai.Error,
) {
    if game=={} {return {},nil,.Invalid_Argument}
    g:=game
    reply:=call(l,.Release_List,g[:]) or_return
    r:=kai.Reader{data=reply}
    head=kai.read_value(&r,kai.Release_Id)
    n:=int(kai.read_value(&r,u16le))
    if n<1 || n>authority.RELEASES_MAX {return {},nil,session_fail(l,.Corrupt)}
    out,me:=make([]kai.Release_Id,n,context.temp_allocator)
    if me!=nil {return {},nil,.Out_Of_Memory}
    for &id,i in out {
        id=kai.read_value(&r,kai.Release_Id)
        if id=={} || slice.contains(out[:i],id) {return {},nil,session_fail(l,.Corrupt)}
    }
    if r.short || r.at!=len(reply) || !slice.contains(out,head) {
        return {},nil,session_fail(l,.Corrupt)
    }
    return head,out,.None
}
