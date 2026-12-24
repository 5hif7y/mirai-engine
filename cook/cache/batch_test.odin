package cache

import "core:fmt"
import "core:testing"
import "core:thread"
import "mirai:asset"
import "mirai:std/base"
import "mirai:store"

@(private="file")
NAME :: "meshes"
@(private="file")
VERSION :: 4

// The result of key, as a build that gives built makes it.
@(private="file")
bytes_of :: proc(key,built:u64) -> []u8 {
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    return result_bytes(&types,key,VERSION,u8(built))
}

@(private="file")
Told :: struct {kept,fetches:int,peer:^store.Store}

@(private="file")
told_source :: proc(told:^Told,verify:^Verify=nil) -> Source {
    fetch :: proc(user:rawptr,into:^store.Store,namespace:string,names:[]string,status:[]Fetch_Status) {
        told:=(^Told)(user)
        told.fetches+=1
        if told.peer!=nil {store_source(told.peer).fetch(told.peer,into,namespace,names,status)}
    }
    kept :: proc(user:rawptr,namespace,name:string,object:store.Hash) {(^Told)(user).kept+=1}
    return {fetch=fetch,kept=kept,user=told,verify=verify}
}

// A put alone commits its own ref, a batch commits all at once, and on its own
// when it is full: the refs of one commit, one flush of the disk, are of one time.
@(test)
a_batch_commits_what_it_gathered_once :: proc(t:^testing.T) {
    defer free_all(context.temp_allocator)
    folder:=base.test_folder(t,"cache-batch")
    if folder=="" {return}
    cases:=[?]struct{name:string,puts:int,batched:bool,commits:int}{
        {"alone",3,false,3},
        {"none",0,true,0},
        {"one",1,true,1},
        {"some",40,true,1},
        {"full",BATCH_REFS,true,1},
        {"overfull",BATCH_REFS+1,true,2},
    }
    for x in cases {
        root:=fmt.tprintf("%s/%s",folder,x.name)
        s,error:=store.open(root,context.temp_allocator)
        if !testing.expect_value(t,error,store.Error.None) {return}
        defer store.close(&s)
        told:Told
        c:=Cache{store=&s,source=told_source(&told)}
        b:Batch
        batch_begin(&b,c)
        into:=x.batched?batch_cache(&b):c
        for k in 0..<x.puts {testing.expect(t,put(into,NAME,u64(k),VERSION,bytes_of(u64(k),1)))}
        if x.batched && x.puts>0 && x.puts<BATCH_REFS {
            here:[2]bool
            lookup(into,NAME,{0,1<<40},VERSION,here[:])
            testing.expectf(t,here=={true,false} && has(into,NAME,0,VERSION),"%s: the batch finds what waits in it",x.name)
            testing.expectf(t,told.kept==0,"%s: nothing is shared before it is committed",x.name)
        }
        testing.expect(t,batch_end(&b))
        testing.expectf(t,told.kept==x.puts,"%s: the source is told of %d",x.name,told.kept)
        reader,reader_error:=store.open(root,context.temp_allocator)
        testing.expect_value(t,reader_error,store.Error.None)
        defer store.close(&reader)
        times:=make(map[i64]struct{},allocator=context.temp_allocator)
        for k in 0..<x.puts {
            testing.expectf(t,has({store=&reader},NAME,u64(k),VERSION),"%s: %d is kept",x.name,k)
            namespace:[store.NAME_MAX]u8
            ref:[REF_BYTES]u8
            _,at,_:=store.ref_get_time(&reader,folder_namespace(NAME,&namespace),ref_name(u64(k),VERSION,&ref))
            times[at]={}
        }
        testing.expectf(t,len(times)==x.commits,"%s: %d commits",x.name,len(times))
    }
}

@(test)
threads_put_into_one_batch :: proc(t:^testing.T) {
    defer free_all(context.temp_allocator)
    folder:=base.test_folder(t,"cache-batch-threads")
    if folder=="" {return}
    s,error:=store.open(folder)
    if !testing.expect_value(t,error,store.Error.None) {return}
    defer store.close(&s)
    b:Batch
    batch_begin(&b,{store=&s})
    THREADS,EACH :: 4,100
    Work :: struct {c:Cache,first:u64,ok:bool}
    work:[THREADS]Work
    threads:[THREADS]^thread.Thread
    for &w,i in work {
        w={c=batch_cache(&b),first=u64(i*EACH)}
        threads[i]=thread.create_and_start_with_poly_data(&w,proc(w:^Work) {
            defer free_all(context.temp_allocator)
            w.ok=true
            for k in w.first..<w.first+EACH {w.ok&=put(w.c,NAME,k,VERSION,bytes_of(k,1))}
        })
    }
    for x in threads {
        thread.join(x)
        thread.destroy(x)
    }
    testing.expect(t,batch_end(&b))
    for w in work {testing.expect(t,w.ok)}
    for k in u64(0)..<THREADS*EACH {testing.expectf(t,has({store=&s},NAME,k,VERSION),"%d is kept",k)}
}

// A result a source gives is built here too when it is checked: it is a miss
// until then, and what was built here is what stays.
@(test)
a_checked_result_is_built_here_and_compared :: proc(t:^testing.T) {
    defer free_all(context.temp_allocator)
    folder:=base.test_folder(t,"cache-verify")
    if folder=="" {return}
    Case :: struct {
        name:string,
        stride:u64,
        names:[]string,
        given,built:u64, // what the peer and this machine build
        batched:bool,
        hit:bool, // it is trusted: read as the source gave it
        checked,mismatched,kept:int,
    }
    cases:=[?]Case{
        {"off",0,nil,1,2,false,true,0,0,0},
        {"same",1,nil,1,1,false,false,1,0,0},
        {"differs",1,nil,1,2,false,false,1,1,0},
        {"differs-batched",1,nil,1,2,true,false,1,1,0},
        {"named",1,{NAME},1,2,false,false,1,1,0},
        {"not-named",1,{"textures"},1,2,false,true,0,0,0},
        {"not-sampled",max(u64),nil,1,2,false,true,0,0,0},
        {"peer-has-none",1,nil,0,2,false,false,0,0,1},
    }
    KEY :: 77
    for x in cases {
        peer,peer_error:=store.open(fmt.tprintf("%s/%s-peer",folder,x.name),context.temp_allocator)
        here,here_error:=store.open(fmt.tprintf("%s/%s-here",folder,x.name),context.temp_allocator)
        if !testing.expect(t,peer_error==.None && here_error==.None) {return}
        defer {store.close(&peer);store.close(&here)}
        if x.given!=0 {testing.expect(t,put({store=&peer},NAME,KEY,VERSION,bytes_of(KEY,x.given)))}
        Seen :: struct {calls:int,given,built:store.Hash}
        seen:Seen
        v:Verify
        verify_init(&v,x.stride,x.names)
        defer verify_destroy(&v)
        v.user=&seen
        v.mismatch=proc(user:rawptr,namespace,name:string,given,built:store.Hash) {
            seen:=(^Seen)(user)
            seen^={seen.calls+1,given,built}
        }
        told:=Told{peer=&peer}
        b:Batch
        c:=Cache{store=&here,source=told_source(&told,&v)}
        batch_begin(&b,c)
        if x.batched {c=batch_cache(&b)}
        found:[1]bool
        lookup(c,NAME,{KEY},VERSION,found[:])
        testing.expectf(t,found[0]==x.hit && has(c,NAME,KEY,VERSION)==x.hit,"%s: %v",x.name,found)
        if x.given!=0 {testing.expectf(t,told.fetches==1,"%s: asked once, not %d times",x.name,told.fetches)}
        if !x.hit {
            testing.expect(t,put(c,NAME,KEY,VERSION,bytes_of(KEY,x.built)))
            testing.expectf(t,has(c,NAME,KEY,VERSION),"%s: a hit once built",x.name)
        }
        testing.expect(t,batch_end(&b))
        testing.expectf(t,v.checked==x.checked && v.mismatched==x.mismatched && seen.calls==x.mismatched,"%s: %d checked, %d differ",x.name,v.checked,v.mismatched)
        testing.expectf(t,told.kept==x.kept,"%s: told of %d",x.name,told.kept)
        if x.mismatched>0 {testing.expect(t,seen.given!=seen.built && seen.given!={} && seen.built!={})}
        namespace:[store.NAME_MAX]u8
        ref:[REF_BYTES]u8
        object,error:=store.ref_get(&here,folder_namespace(NAME,&namespace),ref_name(KEY,VERSION,&ref))
        wanted,_:=asset.object_put(&here,bytes_of(KEY,x.hit?x.given:x.built))
        testing.expectf(t,error==.None && object==wanted,"%s: what stays",x.name)
    }
}

// The entries of a build go through the same source and the same check.
@(test)
an_entry_is_asked_of_a_source_and_checked :: proc(t:^testing.T) {
    defer free_all(context.temp_allocator)
    folder:=base.test_folder(t,"cache-entry-source")
    if folder=="" {return}
    peer,peer_error:=store.open(fmt.tprintf("%s/peer",folder),context.temp_allocator)
    if !testing.expect_value(t,peer_error,store.Error.None) {return}
    defer store.close(&peer)
    given:=[]Entry_File{{"code",transmute([]u8)string("given")}}
    testing.expect(t,entry_put(&peer,"shaders","stage",given))
    for checked in ([]bool{false,true}) {
        here,here_error:=store.open(fmt.tprintf("%s/here-%v",folder,checked),context.temp_allocator)
        if !testing.expect_value(t,here_error,store.Error.None) {return}
        defer store.close(&here)
        v:Verify
        verify_init(&v,checked?1:0,{"shaders"})
        defer verify_destroy(&v)
        told:=Told{peer=&peer}
        source:=told_source(&told,&v)
        _,alone:=entry_open(&here,"shaders","stage")
        testing.expect(t,!alone,"without a source it is a miss")
        e,found:=entry_open(&here,"shaders","stage",source=source)
        testing.expect_value(t,found,!checked)
        if found {
            read,ok:=entry_read(&e,"code",context.temp_allocator)
            testing.expect(t,ok && string(read)=="given")
            entry_close(&e)
            continue
        }
        testing.expect(t,entry_put(&here,"shaders","stage",{{"code",transmute([]u8)string("built")}},source=source))
        testing.expect(t,v.checked==1 && v.mismatched==1 && told.kept==0)
        e,found=entry_open(&here,"shaders","stage",source=source)
        if !testing.expect(t,found) {return}
        defer entry_close(&e)
        read,ok:=entry_read(&e,"code",context.temp_allocator)
        testing.expect(t,ok && string(read)=="built","what was built here stays")
    }
}
