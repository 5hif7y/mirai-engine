package service

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:kai/hub"
import "mirai:kai/remote"
import "mirai:online"
import "mirai:std/base"
import "mirai:third_party/sqlite"

// What accounts.db of version 2 had besides the accounts, with a subscription.
@(private="file")
OLD_PLANS :: `CREATE TABLE org_entitlements(
 org_id BLOB PRIMARY KEY NOT NULL CHECK(length(org_id)=16), plan INTEGER NOT NULL,
 last_event_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
CREATE TABLE org_subscriptions(
 org_id BLOB NOT NULL CHECK(length(org_id)=16), subscription_id TEXT NOT NULL,
 order_id TEXT NOT NULL, status INTEGER NOT NULL, customer_id TEXT NOT NULL,
 period_end INTEGER NOT NULL, grace_until INTEGER NOT NULL, last_event_at INTEGER NOT NULL,
 updated_at INTEGER NOT NULL, PRIMARY KEY(org_id,subscription_id));
CREATE TABLE billing_events(
 event_id TEXT PRIMARY KEY NOT NULL, org_id BLOB NOT NULL, event_name TEXT NOT NULL,
 event_time INTEGER NOT NULL, processed_at INTEGER NOT NULL);
INSERT INTO org_entitlements VALUES(zeroblob(16),1,2,3);
INSERT INTO org_subscriptions VALUES(zeroblob(16),'sub-paid','order-paid',1,'customer-paid',1,2,3,4);
INSERT INTO billing_events VALUES('event-paid',zeroblob(16),'subscription.active',1,2);
PRAGMA user_version=2;`

// The accounts of the version before open after one --migrate with the server's
// own documents, without its plans and payments; neither changes while
// something has them open.
@(test)
accounts_of_the_version_before_migrate_with_the_server :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"online-migrate")
    root:=hub.rig_root(folder)
    sv:Rig
    if !rig_start(t,&sv,folder) {return}
    running:=true
    defer if running {rig_stop(&sv)}
    a,b:hub.Machine
    if !hub.machine_open(t,&a,rig_name(&sv),folder,"ana") {return}
    defer hub.machine_close(&a)
    team,_,_:=hub.rig_team(t,&a)
    if !hub.machine_open(t,&b,rig_name(&sv),folder,"ben") {return}
    defer hub.machine_close(&b)
    ana,_:=online.account_register(&a.l,"ana","Ana","desk")
    ben,_:=online.account_register(&b.l,"ben","Ben","laptop")
    testing.expect_value(t,online.friend_request(&a.l,"@ben"),kai.Error.None)
    testing.expect_value(t,online.friend_respond(&b.l,ana.user,true),kai.Error.None)
    rig_stop(&sv)
    running=false

    // Its folder as the version before kept it: the plan of the team after the head and the id.
    f:=hub.Folder{root=strings.concatenate({root,"/state"},context.temp_allocator)}
    docs:=hub.folder_backing(&f)
    name:=strings.concatenate({"org/",hub.id_text(team)},context.temp_allocator)
    kept,version,ge:=docs.get(docs.data,name,context.temp_allocator)
    if !testing.expect_value(t,ge,authority.Error.None) {return}
    old:=make([dynamic]u8,context.temp_allocator)
    append(&old,..kept)
    inject_at(&old,24,1)
    old[6]=5
    _,pe:=docs.put(docs.data,name,old[:],version)
    testing.expect_value(t,pe,authority.Error.None)
    accounts:=strings.concatenate({root,"/accounts.db"},context.temp_allocator)
    db:^sqlite.Db
    testing.expect_value(t,sqlite.open_v2(strings.clone_to_cstring(accounts,context.temp_allocator),&db,
                                          sqlite.OPEN_READWRITE,nil),sqlite.OK)
    testing.expect_value(t,sqlite.exec(db,OLD_PLANS,nil,nil,nil),sqlite.OK)
    sv.config={}
    why,ok:=hub.server_start(&sv.own,{root=root,host="127.0.0.1",port=-1,extension=extension(&sv.v)})
    testing.expect(t,!ok && strings.contains(why,"--migrate"))
    v:Service
    testing.expect(t,strings.contains(hub.server_migrate(root,extension(&v)),"in use"))
    now,_,_:=docs.get(docs.data,name,context.temp_allocator)
    testing.expect(t,string(now)==string(old[:]),"neither changed")
    sqlite.close_v2(db)

    for _ in 0..<2 {testing.expect_value(t,hub.serve_command({"--migrate","--root",root},"",extension(&v)),0)}
    now,_,_=docs.get(docs.data,name,context.temp_allocator)
    testing.expect(t,string(now)==string(kept))
    bytes,re:=os.read_entire_file(accounts,context.temp_allocator)
    testing.expect(t,re==nil && !strings.contains(string(bytes),"-paid"),"no payment is left in the file")
    rig_verify_clean(t,folder)

    remote.session_close(&a.l)
    if !rig_start(t,&sv,folder) {return}
    running=true
    testing.expect_value(t,remote.session_open(&a.l,rig_name(&sv),a.identity),kai.Error.None)
    account,ae:=online.account_me(&a.l)
    testing.expect(t,ae==.None && account.handle=="ana")
    friends,le:=online.friend_list(&a.l)
    testing.expect(t,le==.None && len(friends)==1 && friends[0].user==ben.user && friends[0].status==.Accepted)
}
