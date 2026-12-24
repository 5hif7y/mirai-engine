package cache

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:time"
import "mirai:store"

// Results put together: their objects go into the store as they come and
// their refs are set in one commit, one flush of the disk for all instead of
// one each. A Cache whose batch is set puts into it, from any thread, and
// finds what waits in it; other readers of the store find it once committed.
// What is lost with a process that ends before is only built again.

// Refs a batch gathers before it commits on its own: until then the store
// holds back the sweeps of its root.
BATCH_REFS :: 256

Batch :: struct {
    c:Cache, // whose store it puts into and whose source is told; its own batch is nil
    lock:sync.Mutex, // of what follows
    sets:[dynamic]store.Ref_Set, // names of allocator
    given:[dynamic]bool,         // as long as sets: the source is told of it
    held:map[store.Hash]store.Hash, // the object of each ref of sets, by ref_key
    failed:bool, // a commit of its own failed: batch_commit says so
    allocator:runtime.Allocator,
}

// Begins a batch of c in b, for batch_end: put through batch_cache(b).
batch_begin :: proc(b:^Batch,c:Cache,allocator:=context.allocator) {
    b^={c=c,allocator=allocator}
    b.c.batch=nil
    b.sets.allocator,b.given.allocator,b.held.allocator=allocator,allocator,allocator
}

// The cache of a batch, whose puts it gathers.
batch_cache :: proc(b:^Batch) -> Cache {
    c:=b.c
    c.batch=b
    return c
}

// Sets every ref gathered, in one commit, and tells the source of them. False
// when these or some committed on their own before could not be kept: they are
// built the next time.
batch_commit :: proc(b:^Batch) -> bool {
    sync.mutex_lock(&b.lock)
    sets,given:=b.sets,b.given
    b.sets,b.given={},{}
    b.sets.allocator,b.given.allocator=b.allocator,b.allocator
    kept:=len(sets)==0 || store.refs_set(b.c.store,sets[:])==.None
    clear(&b.held)
    ok:=kept && !b.failed
    b.failed=false
    sync.mutex_unlock(&b.lock)
    for x,i in sets {
        if kept && given[i] && b.c.source.kept!=nil {b.c.source.kept(b.c.source.user,x.namespace,x.name,x.hash)}
        delete(x.namespace,b.allocator)
        delete(x.name,b.allocator)
    }
    delete(sets)
    delete(given)
    return ok
}

// batch_commit, and the batch ends.
batch_end :: proc(b:^Batch) -> bool {
    ok:=batch_commit(b)
    delete(b.sets)
    delete(b.given)
    delete(b.held)
    b^={}
    return ok
}

@(private)
batch_add :: proc(b:^Batch,namespace,ref:string,object:store.Hash,give:bool) -> bool {
    full:bool
    {
        sync.mutex_lock(&b.lock)
        defer sync.mutex_unlock(&b.lock)
        if reserve(&b.sets,len(b.sets)+1)!=nil || reserve(&b.given,len(b.given)+1)!=nil {return false}
        held_namespace,e:=strings.clone(namespace,b.allocator)
        if e!=nil {return false}
        held_ref,f:=strings.clone(ref,b.allocator)
        if f!=nil {
            delete(held_namespace,b.allocator)
            return false
        }
        if _,g:=map_insert(&b.held,ref_key(namespace,ref),object);g!=nil {
            delete(held_namespace,b.allocator)
            delete(held_ref,b.allocator)
            return false
        }
        append(&b.sets,store.Ref_Set{held_namespace,held_ref,object})
        append(&b.given,give)
        full=len(b.sets)>=BATCH_REFS
    }
    if full && !batch_commit(b) {
        sync.mutex_lock(&b.lock)
        b.failed=true
        sync.mutex_unlock(&b.lock)
        return false
    }
    return true
}

@(private)
batch_held :: proc(b:^Batch,namespace,ref:string) -> (object:store.Hash,ok:bool) {
    if b==nil {return}
    sync.mutex_lock(&b.lock)
    defer sync.mutex_unlock(&b.lock)
    return b.held[ref_key(namespace,ref)]
}

// Keeps object, whole in the batch of the store of c, under the ref: set and
// committed at once, or with the batch of c. The source is told, but of a
// result built to check the one it gave (Verify), which it has.
@(private)
keep :: proc(c:Cache,namespace,ref:string,object:store.Hash,now:Maybe(time.Time)=nil) -> bool {
    checked:=verify_settle(c.source.verify,namespace,ref,object)
    if c.batch!=nil && c.batch.c.store==c.store {return batch_add(c.batch,namespace,ref,object,!checked)}
    if store.ref_set(c.store,namespace,ref,object,now)!=.None {return false}
    if !checked && c.source.kept!=nil {c.source.kept(c.source.user,namespace,ref,object)}
    return true
}

// What names a ref in the tables of a batch and of a Verify.
@(private)
ref_key :: proc(namespace,ref:string) -> store.Hash {
    buffer:[2*store.NAME_MAX+1]u8
    n:=copy(buffer[:],namespace)
    buffer[n]='/'
    n+=1
    n+=copy(buffer[n:],ref)
    return store.address_of_bytes(buffer[:n])
}
