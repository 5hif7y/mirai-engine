package hub

import "core:net"
import "core:sync"
import "core:testing"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:kai/remote"
import "mirai:std/base"
import "mirai:store"

@(test)
ddc_introductions_prefer_local_addresses :: proc(t:^testing.T) {
    public:=net.IP4_Address{192,0,2,1}
    other:=net.IP4_Address{192,0,2,2}
    local:=kai.ip_of(net.IP4_Address{10,1,2,3})
    org:=authority.Org{id={0=1},members=make([dynamic]authority.Member,context.temp_allocator)}
    sv:=Server{slots=make([]Slot,3,context.temp_allocator),
               ddc_peers=make(map[int]DDC_Peer,context.temp_allocator)}
    se:=Caller{sv=&sv,c=&kai.Conn{remote={public,7000}},key={0=3}}
    ask:=DDC_Peer{toolchain={0=1},ip=local,port=9000}
    for &x,i in sv.slots {
        key:=kai.Key{0=u8(i+1)}
        append(&org.members,authority.Member{key=key,role=.Writer})
        x={open=true,watching=true,watch_org=org.id,outbox=new(Outbox,context.temp_allocator),
           c=new(kai.Conn,context.temp_allocator)}
        x.c.peer=key
        x.c.remote={i==0?other:public,7001+i}
        sv.ddc_peers[i]={toolchain=ask.toolchain,ip=local,port=u16(8001+i)}
    }
    for tc in ([]struct{wan:bool,count:int}{{false,1},{true,2}}) {
        out:[kai.SOURCES_MAX]kai.Cache_Source
        n:=ddc_sources(&se,&org,ask,tc.wan,&out)
        testing.expect_value(t,n,tc.count)
        testing.expect_value(t,out[0],kai.Cache_Source{{0=2},local,8002,1})
        if tc.wan {
            testing.expect_value(t,out[1],kai.Cache_Source{{0=1},kai.ip_of(other),7001,0})
        } else {testing.expect_value(t,sv.slots[0].outbox.used,0)}
        testing.expect_value(t,sv.slots[2].outbox.used,0)
    }
}

@(test)
ddc_producers_need_a_live_authorized_watch :: proc(t:^testing.T) {
    sv:Server
    if !rig_start(t,&sv,base.test_folder(t,"ddc-auth")) {return}
    defer server_stop(&sv)
    a,b,second:remote.Session
    for l in ([3]^remote.Session{&a,&b,&second}) {
        if !testing.expect_value(t,remote.session_open_guest(l,rig_name(&sv)),kai.Error.None) {return}
    }
    defer remote.session_close(&a)
    defer remote.session_close(&b)
    defer remote.session_close(&second)
    reg,e:=remote.account_register(&a,"alice","Alice","Desktop")
    if !testing.expect_value(t,e,kai.Error.None) {return}
    org:=kai.random_id(kai.Org_Id)
    tool:=store.Hash{0=1}
    testing.expect_value(t,remote.org_create(&a,org,"Studio","Alice","A",sv.operator),kai.Error.None)
    testing.expect_value(t,remote.cache_holds(&a,org,tool),kai.Error.Unauthorized)
    testing.expect_value(t,remote.cache_holds(&b,org,tool),kai.Error.Unauthorized)
    out:[kai.SOURCES_MAX]kai.Cache_Source
    for role in ([3]kai.Role{.Reader,.Writer,.Reader}) {
        testing.expect_value(t,remote.member_set(&a,org,
            {key=b.identity.key,role=role,name="Bob",device="B"}),kai.Error.None)
        if b.held==nil {testing.expect_value(t,remote.watch(&b,org),kai.Error.None)}
        if role==.Reader {
            sync.mutex_lock(&sv.lock)
            testing.expect_value(t,len(sv.ddc_peers),0)
            sync.mutex_unlock(&sv.lock)
        }
        testing.expect_value(t,remote.cache_holds(&b,org,tool),
                             role==.Reader?kai.Error.Unauthorized:kai.Error.None)
        n,err:=remote.cache_sources(&a,org,tool,false,&out)
        testing.expect_value(t,err,kai.Error.None)
        testing.expect_value(t,n,int(role==.Writer))
    }
    secret,te:=remote.token_make(&a,org,{.Cache_Write},"build",3600)
    testing.expect_value(t,te,kai.Error.None)
    _,ue:=remote.token_use(&b,org,secret)
    testing.expect_value(t,ue,kai.Error.None)
    for scope in ([3]store.Hash{tool,{},tool}) {
        testing.expect_value(t,remote.cache_holds(&b,org,scope),kai.Error.None)
        n,err:=remote.cache_sources(&a,org,tool,false,&out)
        testing.expect_value(t,err,kai.Error.None)
        testing.expect_value(t,n,int(scope!={}))
    }
    testing.expect_value(t,remote.token_drop(&a,org,authority.secret_hash(secret)),kai.Error.None)
    testing.expect_value(t,remote.cache_holds(&b,org,tool),kai.Error.Unauthorized)
    testing.expect_value(t,remote.account_recover(&second,"alice",reg.recovery_codes[0],"PC"),
                         kai.Error.None)
    testing.expect_value(t,remote.watch(&second,org),kai.Error.None)
    testing.expect_value(t,remote.cache_holds(&second,org,tool),kai.Error.None)
    n,_:=remote.cache_sources(&a,org,{0=2},true,&out)
    testing.expect_value(t,n,0)
    n,_=remote.cache_sources(&a,org,tool,true,&out)
    testing.expect_value(t,n,1)
    testing.expect_value(t,remote.account_device_revoke(&a,second.identity.key),kai.Error.None)
    n,e=remote.cache_sources(&a,org,tool,true,&out)
    testing.expect_value(t,e,kai.Error.None)
    testing.expect_value(t,n,0)
    sync.mutex_lock(&sv.lock)
    testing.expect_value(t,len(sv.ddc_peers),0)
    sync.mutex_unlock(&sv.lock)
}
