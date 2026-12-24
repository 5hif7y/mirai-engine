package hub

import "core:crypto"
import "core:fmt"
import "core:strings"
import "core:testing"
import "mirai:kai"
import "mirai:kai/remote"
import "mirai:std/base"
import "mirai:store"

// A server open to anyone gives one free team to a device key and
// OPEN_PER_ADDRESS_DAY a day to an address, and the team's document keeps who
// made it across a restart; a team made with the operator's secret is bounded
// by neither. --quota bounds what every team stores.
@(test)
open_server_bounds_free_teams_per_key_and_address :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-server-open")
    options:=Server_Options{root=strings.concatenate({folder,"/server"},context.temp_allocator),host="127.0.0.1",port=-1,open=true,
        quota=256<<10,guests=SERVER_CONNECTIONS,guests_per_address=SERVER_CONNECTIONS}
    sv:Server
    if why,ok:=server_start(&sv,options);!testing.expectf(t,ok,"the server starts: %s",why) {return}
    running:=true
    defer if running {server_stop(&sv)}
    server:=server_name(&sv,fmt.tprintf("127.0.0.1:%d",sv.port))
    Device :: struct {l:remote.Session,identity:kai.Identity,team:kai.Team_Id}
    devices:[5]Device
    for &d in devices {
        d.identity=kai.identity_make()
        d.team=kai.random_id(kai.Team_Id)
        testing.expect_value(t,remote.session_open(&d.l,server,d.identity),kai.Error.None)
    }
    defer for &d in devices {remote.session_close(&d.l)}
    testing.expect_value(t,remote.team_create(&devices[0].l,devices[0].team,"first","ana","desk",{}),kai.Error.None)
    testing.expect_value(t,remote.team_create(&devices[0].l,kai.random_id(kai.Team_Id),"second","ana","desk",{}),kai.Error.Unauthorized)
    testing.expect(t,strings.contains(remote.session_why(&devices[0].l,.Unauthorized),"one free team to a device"),"the refusal says why")
    testing.expect_value(t,remote.team_create(&devices[1].l,devices[1].team,"b","bo","desk",{}),kai.Error.None)
    testing.expect_value(t,remote.team_create(&devices[2].l,devices[2].team,"c","cy","desk",{}),kai.Error.None)
    testing.expect_value(t,remote.team_create(&devices[3].l,devices[3].team,"d","di","desk",{}),kai.Error.Unauthorized)
    testing.expect(t,strings.contains(remote.session_why(&devices[3].l,.Unauthorized),"today"),"an address past its day is told to wait")
    testing.expect_value(t,remote.team_create(&devices[3].l,devices[3].team,"d","di","desk",sv.operator),kai.Error.None)

    // Who made a team does not change what it stores.
    s,se:=store.open(strings.concatenate({folder,"/machine"},context.temp_allocator))
    if !testing.expect_value(t,se,store.Error.None) {return}
    defer store.close(&s)
    bytes:=make([]u8,512<<10,context.temp_allocator)
    crypto.rand_bytes(bytes)
    for at in ([2]int{0,3}) {
        d:=&devices[at]
        repo:=kai.random_id(kai.Repo_Id)
        testing.expect_value(t,remote.repo_set(&d.l,d.team,{id=repo,name="game"}),kai.Error.None)
        file,_:=store.put(&s,bytes)
        tree,_:=kai.tree_build(&s,{{path="big.bin",kind=.File,address=file,size=u64(len(bytes))}})
        commit:=kai.Commit{id=kai.random_id(kai.Commit_Id),tree=tree,author=d.identity.key,created=1,written=1,description="work"}
        revision,_:=kai.commit_put(&s,&commit,&d.identity)
        store.commit(&s)
        e:=remote.push_head(&d.l,&s,d.team,repo,revision,nil)
        testing.expectf(t,e==.No_Space,"device %d pushes %d KiB: %v",at,len(bytes)>>10,e)
    }

    // A day later the address makes teams again; the device that has one does not.
    testing.expect_value(t,remote.team_create(&devices[4].l,devices[4].team,"e","ed","desk",{}),kai.Error.Unauthorized)
    for &x in sv.open.made {x.at-=DAY_NS}
    testing.expect_value(t,remote.team_create(&devices[4].l,devices[4].team,"e","ed","desk",{}),kai.Error.None)
    testing.expect_value(t,remote.team_create(&devices[1].l,kai.random_id(kai.Team_Id),"b2","bo","desk",{}),kai.Error.Unauthorized)

    // Another process on the same folder gives a device no second free team
    // and bounds the free ones still.
    port:=sv.port
    server_stop(&sv)
    running=false
    options.port=port
    if why,ok:=server_start(&sv,options);!testing.expectf(t,ok,"the server starts again: %s",why) {return}
    running=true
    remote.session_close(&devices[0].l)
    testing.expect_value(t,remote.session_open(&devices[0].l,server,devices[0].identity),kai.Error.None)
    testing.expect_value(t,remote.team_create(&devices[0].l,kai.random_id(kai.Team_Id),"again","ana","desk",{}),kai.Error.Unauthorized)
}
