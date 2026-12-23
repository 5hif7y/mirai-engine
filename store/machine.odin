package store

import "core:strings"
import "core:time"

// Sweeps the store of a machine: the one procedure a long-running owner of it
// (a share, an editor) calls now and then. First the refs of every cache
// namespace (CACHE_PREFIX) that cache expires go (cache_expiring).
// What stays is what live names (what the owner holds open), what every lease
// of a running process names, and every ref left of every namespace. While
// another sweep runs or a batch is open the result is busy and nothing is
// swept: the owner sweeps again later.
// reclaim: what nothing names leaves the disk now (Sweep_Options). The
// root keeps RESERVE, so that a sweep of a full volume still compacts.
machine_sweep :: proc(s:^Store,live:[]Hash,now:Maybe(time.Time)=nil,reclaim:=false,cache:=MACHINE_CACHE) -> (result:Sweep_Result,error:Error) {
    at:=now.? or_else time.now()
    namespaces:=ref_namespaces(s,context.temp_allocator) or_return
    caches:=make([dynamic]string,0,len(namespaces),context.temp_allocator)
    for namespace in namespaces {
        if strings.has_prefix(namespace,CACHE_PREFIX) {append(&caches,namespace)}
    }
    if len(caches)>0 {
        refs:=cache_refs(s,caches[:]) or_return
        cache_forget(s,refs[:cache_expiring(s,refs,at,cache)],at) or_return
    }
    held:=make([dynamic]Hash,0,len(live)+256,context.temp_allocator)
    append(&held,..live)
    for namespace in namespaces {
        refs:=ref_list(s,namespace,context.temp_allocator) or_return
        for ref in refs {append(&held,ref.hash)}
    }
    return sweep(s,held[:],{now=now,reclaim=reclaim,reserve=RESERVE})
}

// What the sweep of the machine's store keeps of its caches unless the
// machine says otherwise (cook/cache.machine_policy).
MACHINE_CACHE :: Cache_Policy{ttl=CACHE_TTL,budget=MACHINE_CACHE_BUDGET}
MACHINE_CACHE_BUDGET :: 20<<30
