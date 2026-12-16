package authority

import "core:testing"
import "mirai:kai"

@(test)
account_grants_leave_device_records_distinct :: proc(t:^testing.T) {
    state:Memory
    defer memory_destroy(&state)
    b:=memory_backing(&state)
    org,game:=kai.Org_Id{0=1},kai.Repo_Id{0=2}
    a,second,reader:=kai.Key{0=1},kai.Key{0=2},kai.Key{0=3}
    testing.expect_value(t,org_create(b,org,"Studio",{key=a,name="Alex",device="A"},1),Error.None)
    testing.expect_value(t,member_set(b,org,a,{key=reader,name="Alex",device="B",role=.Reader},2),
                         Error.None)
    testing.expect_value(t,repo_set(b,org,a,{id=game,name="Secret",access=.Listed,
        roles=make([dynamic]Repo_Role,context.temp_allocator)},3),Error.None)
    old,err:=org_read(b,org)
    if !testing.expect_value(t,err,Error.None) {return}
    snapshot,se:=org_bytes(&old)
    testing.expect_value(t,se,Error.None)
    Directory :: struct {reader,duplicate,revoked:bool}
    directory:Directory
    b.accounts={&directory,proc(data:rawptr,key:kai.Key) -> (kai.Principal_Id,bool) {
        d:=(^Directory)(data)
        if key[0]==3 {
            if !d.reader {return {},false}
            if !d.duplicate {return {0=2},false}
        }
        return {0=1},key[0]==1 && d.revoked
    }}
    _,missing:=org_reenroll(snapshot,b.accounts)
    testing.expect_value(t,missing,Error.Unauthorized)
    directory.reader,directory.duplicate=true,true
    _,duplicate:=org_reenroll(snapshot,b.accounts)
    testing.expect_value(t,duplicate,Error.Conflict)
    directory.duplicate=false
    doc,e:=org_reenroll(snapshot,b.accounts)
    if !testing.expect_value(t,e,Error.None) {return}
    restored,re:=org_of_bytes(snapshot)
    testing.expect(t,re==.None && restored.members[0].user=={} && restored.members[1].user=={})
    enrolled,ee:=org_of_bytes(doc)
    testing.expect(t,ee==.None && enrolled.members[0].user!=enrolled.members[1].user)
    linked,link_error:=org_read(b,org)
    testing.expect(t,link_error==.None && org_repo_role(&linked,game,second)==.Admin)
    directory.duplicate=true
    _,conflict:=org_read(b,org)
    testing.expect_value(t,conflict,Error.Conflict)
    directory.duplicate=false
    _,v,ve:=org_load(b,org,context.temp_allocator)
    testing.expect_value(t,ve,Error.None)
    testing.expect_value(t,org_save(b,&enrolled,v,context.temp_allocator),Error.None)
    o,oe:=org_read(b,org)
    testing.expect(t,oe==.None && org_repo_role(&o,game,second)==.Admin &&
                   org_repo_role(&o,game,reader)==.None)
    testing.expect_value(t,member_remove(b,org,second,a,4),Error.Last_Admin)
    testing.expect_value(t,member_set(b,org,second,{key=second,name="Alex",device="C",role=.Reader},4),
                         Error.Last_Admin)
    for k in ([2]kai.Key{a,second}) {
        testing.expect_value(t,head_set(b,org,game,k,{0=k[0]},5),Error.None)
    }
    _,held:=hold_set(b,org,game,a,{kind=.Lock,path="x",holders={a}},6)
    testing.expect_value(t,held,Error.None)
    _,denied:=hold_set(b,org,game,second,{kind=.Lock,path="x",holders={second}},7)
    testing.expect_value(t,denied,Error.Locked)
    refs,_,read:=refs_load(b,org,game,context.temp_allocator)
    testing.expect(t,read==.None && len(refs.heads)==2 && refs.heads[0].key==a &&
                   refs.heads[1].key==second && refs.holds[0].by==a)
    directory.revoked=true
    testing.expect(t,org_repo_role(&o,game,a)==.None && org_repo_role(&o,game,second)==.Admin)
}
