package store

import "core:fmt"
import "core:testing"
import "core:time"
import "mirai:std/base"

// Refs of caches aged 20 days, 10 days, 2 hours and 1 minute, each naming
// 100 KiB: what goes is what is older than the ttl and, at the budget, the
// oldest until the rest are CACHE_LOW percent of it, whichever takes more.
@(test)
cache_refs_go_by_age_and_by_budget_oldest_first :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"store-cache-expire");if folder=="" {return}
    s,ok:=test_store(t,folder);if !ok {return}
    defer close(&s)
    now:=time.now()
    SIZE :: 100<<10
    DAY :: 24*time.Hour
    ages:=[4]time.Duration{20*DAY,10*DAY,2*time.Hour,time.Minute}
    names:=[4]string{"d","c","b","a"} // not in the order of their age
    for age,i in ages {
        at:=time.time_add(now,-age)
        object,error:=test_put(&s,test_bytes(SIZE,u64(i)+1),at)
        testing.expect_value(t,error,Error.None)
        testing.expect_value(t,ref_set(&s,i%2==0?"cache-a":"cache-b",names[i],object,at),Error.None)
    }
    testing.expect_value(t,ref_set(&s,"library","kept",{1=1},time.time_add(now,-30*DAY)),Error.None)
    refs,error:=cache_refs(&s,{"cache-a","cache-b"})
    if !testing.expect_value(t,error,Error.None) || !testing.expect_value(t,len(refs),4) {return}
    for x,i in refs {testing.expectf(t,x.name==names[i],"oldest first: %d is %s",i,x.name)}
    cases:=[?]struct{policy:Cache_Policy,going:int}{
        {{},0},
        {{ttl=CACHE_TTL},1},
        {{ttl=30*time.Minute},3},
        {{ttl=CACHE_TTL,budget=1<<40},1},
        // 400 KiB against 300: down to 255 KiB, the two oldest.
        {{budget=300<<10},2},
        {{ttl=DAY,budget=300<<10},2},
        {{ttl=30*time.Minute,budget=300<<10},3},
        {{budget=50<<10},4},
    }
    for c,i in cases {
        testing.expectf(t,cache_expiring(&s,refs,now,c.policy)==c.going,"case %d: %v goes %d, not %d",i,c.policy,c.going,cache_expiring(&s,refs,now,c.policy))
    }
    // A ref set again since it was listed stays.
    testing.expect_value(t,ref_set(&s,"cache-b","c",refs[0].hash,now),Error.None)
    removed,forget_error:=cache_forget(&s,refs[:2])
    testing.expect(t,forget_error==.None && removed==1,fmt.tprintf("%v %d",forget_error,removed))
    _,gone:=ref_get(&s,"cache-a","d")
    _,stays:=ref_get(&s,"cache-b","c")
    _,other:=ref_get(&s,"library","kept")
    testing.expect(t,gone==.Missing && stays==.None && other==.None)
}

// A read sets a ref of a cache again only once it is CACHE_TOUCH old.
@(test)
a_cache_read_sets_a_stale_ref_again :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"store-cache-touch");if folder=="" {return}
    s,ok:=test_store(t,folder);if !ok {return}
    defer close(&s)
    now:=time.now()
    object,_:=test_put(&s,transmute([]u8)string("result"))
    cases:=[?]struct{name:string,age:time.Duration,touched:bool}{
        {"fresh",time.Minute,false},
        {"edge",CACHE_TOUCH,true},
        {"stale",3*CACHE_TOUCH,true},
    }
    for c in cases {
        set:=time.time_add(now,-c.age)
        testing.expect_value(t,ref_set(&s,"cache-x",c.name,object,set),Error.None)
        got,error:=cache_get(&s,"cache-x",c.name,now)
        testing.expect(t,error==.None && got==object,c.name)
        _,at,_:=ref_get_time(&s,"cache-x",c.name)
        testing.expectf(t,(at==now._nsec)==c.touched && (at==set._nsec)==!c.touched,"%s: set at %d",c.name,at)
    }
    _,missing:=cache_get(&s,"cache-x","none",now)
    testing.expect_value(t,missing,Error.Missing)
}

// What the opener of a cache calls does nothing while the volume has room and
// nothing expired; else it forgets the refs of caches its policy says, those
// alone, and sweeps, but a root that holds more than caches only with what
// their owner says lives. Swept lately, it waits.
@(test)
maintaining_a_cache_forgets_what_expired_and_no_other_ref :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"store-cache-maintain");if folder=="" {return}
    now:=time.now()
    DAY :: 24*time.Hour
    Roots :: struct {asked:int,live:Hash}
    roots_of :: proc(user:rawptr,s:^Store,live:^[dynamic]Hash) -> Error {
        r:=(^Roots)(user)
        r.asked+=1
        append(live,r.live)
        return .None
    }
    Case :: struct {name:string,room:i64,expired,others,roots:bool,low:bool,forgotten:int,swept:bool}
    cases:=[?]Case{
        {"nothing to do",8<<30,false,true,true,false,0,false},
        {"expired",8<<30,true,true,true,false,1,true},
        {"low",100<<20,false,true,true,true,0,true},
        {"low and expired",100<<20,true,true,true,true,1,true},
        {"others without roots",100<<20,true,true,false,true,1,false},
        {"caches alone",100<<20,true,false,false,true,1,true},
    }
    for c,i in cases {
        root:=fmt.tprintf("%s/%d",folder,i)
        s,ok:=test_store(t,root);if !ok {return}
        defer close(&s)
        old:=time.time_add(now,-20*DAY)
        // Named by no ref, as what a record of Kai links to.
        linked,_:=test_put(&s,test_bytes(40<<10,1),old)
        stale,_:=test_put(&s,test_bytes(40<<10,2),old)
        fresh,_:=test_put(&s,test_bytes(40<<10,3),old)
        testing.expect_value(t,ref_set(&s,"cache-a","stale",stale,old if c.expired else now),Error.None)
        testing.expect_value(t,ref_set(&s,"cache-a","fresh",fresh,now),Error.None)
        if c.others {testing.expect_value(t,ref_set(&s,"kai-ops","head",fresh,time.time_add(now,-90*DAY)),Error.None)}
        hooks:=Hooks{limited=true,space=c.room}
        s.state.hooks=&hooks
        defer s.state.hooks=nil
        roots:=Roots{live=linked}
        options:=Cache_Maintain{policy={ttl=CACHE_TTL},now=now,user=&roots,roots=roots_of if c.roots else nil}
        got,error:=cache_maintain(&s,options)
        testing.expectf(t,error==.None && got.low==c.low && got.forgotten==c.forgotten && got.swept==c.swept,"%s: %v %v",c.name,error,got)
        testing.expectf(t,(roots.asked==1)==(c.swept && c.roots),"%s: the roots are asked for a sweep alone",c.name)
        _,gone:=ref_get(&s,"cache-a","stale")
        testing.expectf(t,(gone==.Missing)==c.expired,"%s: %v",c.name,gone)
        _,stays:=ref_get(&s,"cache-a","fresh")
        testing.expect_value(t,stays,Error.None)
        if c.others {
            _,kai:=ref_get(&s,"kai-ops","head")
            testing.expectf(t,kai==.None && chunk_has(&s,linked),"%s: a ref of no cache and what it links to stay",c.name)
        }
        if !c.swept {continue}
        testing.expect_value(t,ref_set(&s,"cache-a","later",fresh,time.time_add(now,-30*DAY)),Error.None)
        got,error=cache_maintain(&s,options)
        testing.expectf(t,error==.None && !got.swept && got.forgotten==0,"%s: swept just now, it waits: %v",c.name,got)
        options.now=time.time_add(now,CACHE_MAINTAIN_LOW_EVERY+time.Minute)
        got,error=cache_maintain(&s,options)
        testing.expectf(t,error==.None && got.swept==c.low,"%s: sooner on a volume that is low: %v",c.name,got)
    }
}
