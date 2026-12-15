package core

import "core:mem"
import "mirai:std/base"

// A variable number of values per owner, packed into one World buffer. Owners
// keep a group index, never a slice across changes to the pool. Zero is empty.
Pool :: struct($T:typeid) {
    values:[dynamic]T,
    groups:[dynamic]Pool_Group,
    unused:int, // first vacant group + 1, linked through first
}
Pool_Group :: struct {first,count:int}

pool_items :: #force_inline proc "contextless" (p:^Pool($T),group:int) -> []T {
    if p==nil || group<=0 || group>len(p.groups) || p.groups[group-1].count==0 {return nil}
    span:=p.groups[group-1]
    return p.values[span.first:][:span.count]
}

pool_reserve :: proc(p:^Pool($T),group:int,count:int) -> bool {
    if p==nil || group<0 || group>len(p.groups) || count<0 {return false}
    old:=group==0?0:p.groups[group-1].count
    if group!=0 && old==0 {return false}
    limit:=max(int)/max(1,size_of(T))
    if count>limit-(len(p.values)-old) {return false}
    needed:=len(p.values)-old+count
    if needed>cap(p.values) {
        room:=max(needed,2*min(cap(p.values),limit/2))
        if reserve(&p.values,room)!=nil {return false}
    }
    if group!=0 || count==0 || p.unused!=0 || len(p.groups)<cap(p.groups) {return true}
    return reserve(&p.groups,max(4,len(p.groups)*2))==nil
}

// Only binding, rebinding and retirement move other groups. Removing a group
// never allocates, even in a freshly copied World with no spare capacity.
pool_resize :: proc(p:^Pool($T),group:^int,count:int) -> bool {
    if group==nil || !pool_reserve(p,group^,count) {return false}
    if group^==0 {
        if count==0 {return true}
        if p.unused!=0 {
            group^=p.unused
            p.unused=p.groups[group^-1].first
        } else {
            if append(&p.groups,Pool_Group{})!=1 {return false}
            group^=len(p.groups)
        }
        p.groups[group^-1]={len(p.values),0}
    }
    span:=&p.groups[group^-1]
    delta:=count-span.count
    if delta==0 {return true}
    end:=span.first+span.count
    total:=len(p.values)
    if delta>0 && resize(&p.values,total+delta)!=nil {return false}
    if end<total {
        copy(p.values[end+delta:],p.values[end:total])
        for &other in p.groups {
            if other.count>0 && other.first>=end {other.first+=delta}
        }
    }
    if delta>0 {mem.zero_slice(p.values[end:end+delta])}
    else {base.truncate(&p.values,total+delta)}
    span.count=count
    if count==0 {
        span.first,p.unused=p.unused,group^
        group^=0
    }
    return true
}

pool_append :: proc(p:^Pool($T),group:^int,value:T) -> bool {
    if group==nil {return false}
    n:=len(pool_items(p,group^))
    if !pool_resize(p,group,n+1) {return false}
    pool_items(p,group^)[n]=value
    return true
}

pool_clear :: proc(p:^Pool($T)) {
    clear(&p.values)
    clear(&p.groups)
    p.unused=0
}
