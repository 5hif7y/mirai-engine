package authority

import "core:testing"
import "mirai:kai"

@(test)
account_grants_leave_device_records_distinct :: proc(t:^testing.T) {
    state:Memory
    defer memory_destroy(&state)
    b:=memory_backing(&state)
    team,game:=kai.Team_Id{0=1},kai.Repo_Id{0=2}
    a,second,reader:=kai.Key{0=1},kai.Key{0=2},kai.Key{0=3}
    testing.expect_value(t,team_create(b,team,"Studio",{key=a,name="Alex",device="A"},1),Error.None)
    testing.expect_value(t,member_set(b,team,a,{key=reader,name="Alex",device="B",role=.Reader},2),
                         Error.None)
    testing.expect_value(t,repo_set(b,team,a,{id=game,name="Secret",access=.Listed,
        roles=make([dynamic]Repo_Role,context.temp_allocator)},3),Error.None)
    old,err:=team_read(b,team)
    if !testing.expect_value(t,err,Error.None) {return}
    snapshot,se:=team_bytes(&old)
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
    _,missing:=team_reenroll(snapshot,b.accounts)
    testing.expect_value(t,missing,Error.Unauthorized)
    directory.reader,directory.duplicate=true,true
    _,duplicate:=team_reenroll(snapshot,b.accounts)
    testing.expect_value(t,duplicate,Error.Conflict)
    directory.duplicate=false
    doc,e:=team_reenroll(snapshot,b.accounts)
    if !testing.expect_value(t,e,Error.None) {return}
    restored,re:=team_of_bytes(snapshot)
    testing.expect(t,re==.None && restored.members[0].user=={} && restored.members[1].user=={})
    enrolled,ee:=team_of_bytes(doc)
    testing.expect(t,ee==.None && enrolled.members[0].user!=enrolled.members[1].user)
    linked,link_error:=team_read(b,team)
    testing.expect(t,link_error==.None && team_repo_role(&linked,game,second)==.Admin)
    directory.duplicate=true
    _,conflict:=team_read(b,team)
    testing.expect_value(t,conflict,Error.Conflict)
    directory.duplicate=false
    _,v,ve:=team_load(b,team,context.temp_allocator)
    testing.expect_value(t,ve,Error.None)
    testing.expect_value(t,team_save(b,&enrolled,v,context.temp_allocator),Error.None)
    o,oe:=team_read(b,team)
    testing.expect(t,oe==.None && team_repo_role(&o,game,second)==.Admin &&
                   team_repo_role(&o,game,reader)==.None)
    testing.expect_value(t,member_remove(b,team,second,a,4),Error.Last_Admin)
    testing.expect_value(t,member_set(b,team,second,{key=second,name="Alex",device="C",role=.Reader},4),
                         Error.Last_Admin)
    for k in ([2]kai.Key{a,second}) {
        testing.expect_value(t,head_set(b,team,game,k,{0=k[0]},5),Error.None)
    }
    _,held:=lock_set(b,team,game,a,{kind=.Taken,path="x",holders={a}},6)
    testing.expect_value(t,held,Error.None)
    _,denied:=lock_set(b,team,game,second,{kind=.Taken,path="x",holders={second}},7)
    testing.expect_value(t,denied,Error.Locked)
    refs,_,read:=refs_load(b,team,game,context.temp_allocator)
    testing.expect(t,read==.None && len(refs.heads)==2 && refs.heads[0].key==a &&
                   refs.heads[1].key==second && refs.locks[0].by==a)
    directory.revoked=true
    testing.expect(t,team_repo_role(&o,game,a)==.None && team_repo_role(&o,game,second)==.Admin)
}
