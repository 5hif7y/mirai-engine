package kai_assets

import "core:mem"
import vcs "mirai:kai"
import "mirai:kai/authority"
import kcache "mirai:kai/cache"
import "mirai:kai/remote"
import "mirai:store"

// An executable needs a current writer's signature. An org cache token alone
// must never confer the right to supply a library or a linker command.
Target_Cache :: struct {
    team:remote.Team,
    client:kcache.Client,
    repo:vcs.Repo_Id,
}

@(private)
Target_Proof :: struct #packed {writer:vcs.Key,signature:vcs.Signature}

target_open :: proc(c:^Target_Cache,s:^store.Store,link:remote.Link,cancel:^bool=nil) -> bool {
    if link.org=={} || link.repo=={} || remote.team_open(&c.team,s)!=.None {return false}
    c.team.cancel=cancel
    c.repo=link.repo
    kcache.client_open(&c.client,&c.team,link.org)
    return true
}

target_close :: proc(c:^Target_Cache) {
    kcache.client_close(&c.client)
    remote.team_close(&c.team)
}

@(private)
target_key :: proc(c:^Target_Cache,key:store.Hash) -> store.Hash {
    scope:=struct #packed {org:vcs.Org_Id,repo:vcs.Repo_Id,input:store.Hash}{
        c.client.org,c.repo,key,
    }
    return cache_key("libeditor-v1",string(mem.ptr_to_bytes(&scope)))
}

target_give :: proc(user:rawptr,key:store.Hash,bytes:[]u8) {
    c:=(^Target_Cache)(user)
    // A reader must not occupy the org's first-write-wins entry.
    if role,member:=remote.team_role(&c.team,c.client.org,c.repo);!member || role<.Writer {return}
    s:=c.team.store
    scoped:=target_key(c,key)
    claim:=[2]store.Hash{scoped,store.address_of_bytes(bytes)}
    proof:=Target_Proof{c.team.identity.key,vcs.sign(&c.team.identity,mem.ptr_to_bytes(&claim))}
    p,e:=store.put_begin(s)
    if e!=.None {return}
    if store.put_write(&p,bytes)!=.None {store.put_abandon(&p);return}
    object,_,err:=store.put_finish(&p,mem.ptr_to_bytes(&proof))
    if err==.None && store.commit(s)==.None {_=kcache.give(&c.client,s,scoped,object)}
}

// One client per build. Only the giving thread can be active during a take.
target_take :: proc(user:rawptr,key:store.Hash,limit:int) -> []u8 {
    c:=(^Target_Cache)(user)
    s:=c.team.store
    scoped:=target_key(c,key)
    outputs:[1]store.Hash
    if limit<=0 || !kcache.fetch(&c.client,s,{scoped},outputs[:]) || outputs[0]=={} ||
       !c.client.ask.connected {return nil}
    o,e:=store.object_open(s,outputs[0])
    if e!=.None {return nil}
    defer store.object_close(&o)
    meta:=store.object_meta(&o)
    if len(meta)!=size_of(Target_Proof) || store.object_size(&o)>u64(limit) {return nil}
    proof:Target_Proof
    copy(mem.ptr_to_bytes(&proof),meta)
    org,_,err:=remote.org_read(&c.client.ask.l,c.client.org)
    if err!=.None || !authority.org_repo_peer(&org,c.repo,proof.writer) ||
       authority.org_repo_role(&org,c.repo,proof.writer)<.Writer {return nil}
    bytes,alloc:=make([]u8,int(store.object_size(&o)))
    if alloc!=nil {return nil}
    if store.object_read(&o,0,bytes)==.None {
        claim:=[2]store.Hash{scoped,store.address_of_bytes(bytes)}
        if vcs.signature_valid(proof.writer,mem.ptr_to_bytes(&claim),proof.signature) {return bytes}
    }
    delete(bytes)
    return nil
}
