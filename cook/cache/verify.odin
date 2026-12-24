package cache

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "mirai:store"

// Checks what a source gives against what is built here: a result it gives
// is a miss until this machine built it too, and the two objects, whose
// addresses are the hashes of their bytes, must be one. What was built here
// is what stays, so a result that differs is never read. Only builds that give
// the same bytes on every machine can be checked so (names).

// Told of a result given that is not what is built here.
Mismatch :: #type proc(user:rawptr,namespace,name:string,given,built:store.Hash)

Verify :: struct {
    stride:u64,       // one ref of stride is checked, the same on every machine: 1 all, 0 none
    names:[]string,   // the caches checked, borrowed; none: all
    mismatch:Mismatch, // nil: they are only counted
    user:rawptr,
    checked:int,      // atomic: results given that were built here too
    mismatched:int,   // atomic: of them, those that differ
    lock:sync.Mutex,  // of pending
    pending:map[store.Hash]store.Hash, // the object given for each ref not built here yet, by ref_key
}

verify_init :: proc(v:^Verify,stride:u64,names:[]string=nil,allocator:=context.allocator) {
    v^={stride=stride,names=names}
    v.pending.allocator=allocator
}

// What it counted stays.
verify_destroy :: proc(v:^Verify) {
    delete(v.pending)
    v.pending=nil
    v.stride=0
}

// Whether what a source gives for the ref is built here too.
@(private)
verify_takes :: proc(v:^Verify,namespace,ref:string) -> bool {
    if v==nil || v.stride==0 {return false}
    if len(v.names)>0 && !slice.contains(v.names,strings.trim_prefix(namespace,store.CACHE_PREFIX)) {return false}
    key:=ref_key(namespace,ref)
    return intrinsics.unaligned_load((^u64le)(&key[0]))%u64le(v.stride)==0
}

// The source just gave what s holds under the ref: held back when it is checked.
@(private)
verify_given :: proc(v:^Verify,s:^store.Store,namespace,ref:string) {
    if !verify_takes(v,namespace,ref) {return}
    object,error:=store.ref_get(s,namespace,ref)
    if error!=.None {return}
    sync.mutex_lock(&v.lock)
    defer sync.mutex_unlock(&v.lock)
    v.pending[ref_key(namespace,ref)]=object
}

// Whether the ref holds a result given and not built here yet: a miss.
@(private)
verify_waits :: proc(v:^Verify,namespace,ref:string) -> bool {
    if v==nil || v.stride==0 {return false}
    sync.mutex_lock(&v.lock)
    defer sync.mutex_unlock(&v.lock)
    return ref_key(namespace,ref) in v.pending
}

// built is what this machine made for the ref: whether one given waited for it.
@(private)
verify_settle :: proc(v:^Verify,namespace,ref:string,built:store.Hash) -> (checked:bool) {
    if v==nil || v.stride==0 {return false}
    key:=ref_key(namespace,ref)
    given:store.Hash
    {
        sync.mutex_lock(&v.lock)
        defer sync.mutex_unlock(&v.lock)
        given=v.pending[key] or_return
        delete_key(&v.pending,key)
    }
    sync.atomic_add(&v.checked,1)
    if given!=built {
        sync.atomic_add(&v.mismatched,1)
        if v.mismatch!=nil {v.mismatch(v.user,namespace,ref,given,built)}
    }
    return true
}
