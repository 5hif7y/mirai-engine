package navigation

import "mirai:core"
import "mirai:std/ai"
import "mirai:std/base"

// Worker slots and cached heightfields stay live. Replay sees only the completions
// observed by this tick and uses separate scratch for its gathers.
@(private)
Build_Replay :: struct {
    before:Build_Tracking,
    tick:u64,
    valid,busy:bool,
    published:[dynamic]Build_Outcome,
    started:[NAV_CHECKS_PER_TICK]Build_Launch,
    slots,count,launched:int,
    gather:Build,
}

@(private)
Build_Launch :: struct {class:int,air:bool,key:u64,stamp:u32}

@(private)
Agent_Replay :: struct {
    before:Agent_Tracking,
    tick:u64,
    valid,restored:bool,
}

@(private)
replay_clear :: proc(r:^Build_Replay) {
    for &item in r.published {
        ai.nav_tile_data_free(&item.result)
        ai.nav_volume_data_free(&item.zone_result)
    }
    clear(&r.published)
    r.count,r.slots,r.launched=0,0,0
    r.valid,r.busy=false,false
}

@(private)
publication_hold :: proc(dst,src:^Build_Outcome) -> bool {
    dst^=src^
    dst.result,dst.zone_result={},{}
    if src.status!=.Built {return true}
    ok:bool
    if src.air {dst.zone_result,ok=ai.nav_volume_data_hold(&src.zone_result)}
    else {dst.result,ok=ai.nav_tile_data_hold(&src.result)}
    return ok
}

@(private)
builds_busy :: proc(b:^Navigation_Builds) -> bool {
    if b.replaying {return b.replay.busy}
    for build in b.builds {if build.busy {return true}}
    return false
}

@(private)
build_journal :: proc "contextless" (r:^Build_Replay,time:core.Time) -> bool {
    return time.resimulating && r!=nil && r.valid && r.tick==time.tick
}

// Intent and Apply read the previous React step, even after React ran live.
builds_tracking :: proc "contextless" (b:^Navigation_Builds,time:core.Time) -> ^Build_Tracking {
    if b==nil {return nil}
    if r:=b.checks[time.tick%core.CHECK_TICKS];build_journal(r,time) {return &r.before}
    return &b.tracking
}

@(private)
builds_begin :: proc(b:^Navigation_Builds,n:^Navigation,time:core.Time,
    sync_check:core.Ref(core.Sync_Check),problems:^core.Problems,
) -> bool {
    slot:=&b.checks[time.tick%core.CHECK_TICKS]
    b.replay=slot^
    b.replaying=build_journal(b.replay,time)
    b.recording=time.playing && !time.resimulating && sync_check.ptr!=nil && sync_check.on
    if !b.replaying && b.replay!=nil {replay_clear(b.replay)}
    if !b.recording && !b.replaying {return true}
    if b.recording && b.replay==nil {
        if buffer,err:=new(Build_Replay);err==nil {b.replay,slot^=buffer,buffer}
    }
    r:=b.replay
    if b.replaying {
        r.launched=0
        if tracking_copy(&b.tracking,&r.before) {
            b.cursor=n.cursor
            return true
        }
        b.uid=0
    } else if r!=nil && reserve(&r.published,len(b.builds))==nil &&
              tracking_copy(&r.before,&b.tracking) {
        r.tick,r.valid=time.tick,true
        return true
    }
    core.report(problems,core.NONE,"navigation.memory","No memory for navigation build replay")
    b.recording=false
    return !time.resimulating
}

@(private)
agents_begin :: proc(a:^Navigation_Agents,time:core.Time,
    sync_check:core.Ref(core.Sync_Check),problems:^core.Problems,
) -> bool {
    slot:=&a.checks[time.tick%core.CHECK_TICKS]
    r:=slot^
    if r!=nil && r!=a.replay {r.restored=false}
    a.replay=r
    if time.resimulating {
        if r==nil || !r.valid || r.tick!=time.tick {
            if r!=nil {r.valid=false}
            return true
        }
        if r.restored {return true}
        if agent_tracking_copy(&a.tracking,&r.before) {
            r.restored=true
            return true
        }
        a.uid=0
    } else {
        if !time.playing || sync_check.ptr==nil || !sync_check.on {
            if r!=nil {r.valid=false}
            return true
        }
        if r==nil {
            if buffer,err:=new(Agent_Replay);err==nil {r,a.replay,slot^=buffer,buffer,buffer}
        }
        if r!=nil {
            if r.valid && r.tick==time.tick && !r.restored {return true}
            r.tick,r.restored,r.valid=time.tick,false,agent_tracking_copy(&r.before,&a.tracking)
            if r.valid {return true}
        }
    }
    core.report(problems,core.NONE,"navigation.memory","No memory for navigation agent replay")
    return !time.resimulating
}

@(private)
replay_array :: proc(dst:^[dynamic]$T,src:[dynamic]T) -> bool {
    if resize(dst,len(src))!=nil {return false}
    copy(dst[:],src[:])
    return true
}

@(private)
tracking_copy :: proc(dst,src:^Build_Tracking) -> bool {
    dst.state=src.state
    if !core.entity_map_copy(&dst.areas,&src.areas) ||
       !core.entity_map_copy(&dst.obstacles,&src.obstacles) ||
       !core.entity_map_copy(&dst.links,&src.links) ||
       !replay_array(&dst.bounds,src.bounds) || !replay_array(&dst.air,src.air) ||
       !replay_array(&dst.water,src.water) || !replay_array(&dst.dry,src.dry) ||
       !replay_array(&dst.away,src.away) || !replay_array(&dst.bakes,src.bakes) {return false}
    d,s:=&dst.sections,&src.sections
    d.hash=s.hash
    if !replay_array(&d.items,s.items) || !replay_array(&d.away,s.away) ||
       !replay_array(&d.away_keys,s.away_keys) || !replay_array(&d.here,s.here) {return false}
    for &from,i in src.paged {
        if !replay_array(&dst.evicted[i],src.evicted[i]) {return false}
        to:=&dst.paged[i]
        if to.capacity!=from.capacity {
            base.hash_map_destroy(to)
            if from.capacity>0 && !base.hash_map_init(to,from.capacity) {return false}
        }
        copy(to.keys,from.keys)
        copy(to.values,from.values)
        to.usage,to.has_zero=from.usage,from.has_zero
    }
    if !src.region_busy {return true}
    corners,crossings:=dst.region.corners,dst.region.crossings
    dst.region=src.region
    dst.region.corners,dst.region.crossings=corners,crossings
    if !replay_array(&dst.region.corners,src.region.corners) ||
       !replay_array(&dst.region.crossings,src.region.crossings) {return false}
    return !src.region.searching || query_copy(&dst.query,&src.query) &&
           query_copy(&dst.volume_query,&src.volume_query)
}

@(private)
agent_tracking_copy :: proc(dst,src:^Agent_Tracking) -> bool {
    dst.state=src.state
    if !core.entity_map_copy(&dst.routes,&src.routes) ||
       !core.entity_map_copy(&dst.reservations,&src.reservations) ||
       !replay_array(&dst.waiting,src.waiting) {return false}
    for &tree,i in src.trees {
        other:=&dst.trees[i]
        query:=other.query
        other^=tree
        other.query=query
        if tree.built && !query_copy(&other.query,&tree.query) {return false}
    }
    if src.searching==core.NONE || src.searching_tree!=0 {return true}
    if src.searching_medium {return query_copy(&dst.medium_query,&src.medium_query)}
    if src.searching_air {return query_copy(&dst.volume_query,&src.volume_query)}
    return query_copy(&dst.query,&src.query)
}

// A sliced query can resume mid-search. Preserve its keyed frontier, excluding
// scratch for a single expansion or path read. The mesh lives at a stable World address.
@(private)
query_copy :: proc(dst,src:^$Q) -> bool {
    size:=len(src.points)
    if len(dst.points)!=size {
        when Q==ai.Nav_Query {ai.nav_query_destroy(dst)}
        else when Q==ai.Nav_Volume_Query {ai.nav_volume_query_destroy(dst)}
        else {ai.nav_medium_query_destroy(dst)}
        if size==0 {return true}
        when Q==ai.Nav_Query {
            if !ai.nav_query_init(dst,size) {return false}
        } else when Q==ai.Nav_Volume_Query {
            if !ai.nav_volume_query_init(dst,size) {return false}
        } else {
            if !ai.nav_medium_query_init(dst,size) {return false}
        }
    }
    if size==0 {return true}
    search,points:=dst.search,dst.points
    dst^=src^
    dst.search,dst.points=search,points
    d,s:=&dst.search,&src.search
    d.generation,d.used,d.start,d.goal=s.generation,s.used,s.start,s.goal
    d.goal_cost,d.goal_slot,d.status,d.found=s.goal_cost,s.goal_slot,s.status,s.found
    d.stats=s.stats
    d.open.count,d.open.peak,d.open.failed=s.open.count,s.open.peak,s.open.failed
    copy(d.open.node[:s.open.count],s.open.node)
    copy(d.open.key[:s.open.count],s.open.key)
    copy(d.open.slot,s.open.slot)
    copy(d.table,s.table)
    copy(d.table_stamp,s.table_stamp)
    copy(d.stamp,s.stamp)
    copy(d.closed,s.closed)
    copy(d.keys[:s.used],s.keys)
    copy(d.parent[:s.used],s.parent)
    copy(d.g[:s.used],s.g)
    copy(dst.points[:s.used],src.points)
    return true
}
