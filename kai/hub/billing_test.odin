package hub

import "core:crypto/hmac"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:kai/remote"
import "mirai:std/base"
import "mirai:store"

@(private)
billing_payload :: proc(org:kai.Org_Id,id,name,state:string,second:int,variant:=42) -> string {
    return fmt.tprintf(`{{"meta":{{"event_name":"%s","webhook_id":"%s",`+
        `"custom_data":{{"org_id":"%s"}}}},"data":{{"id":"sub","attributes":{{`+
        `"variant_id":%d,"customer_id":9,"status":"%s","renews_at":null,`+
        `"ends_at":"2026-01-02T00:00:00Z","updated_at":"2026-01-01T00:00:%02d.123Z"}}}}}}`,
        name,id,id_text(org),variant,state,second)
}

@(private)
billing_sign :: proc(body:string) -> string {
    mac:[32]u8
    hmac.sum(.SHA256,mac[:],transmute([]u8)body,transmute([]u8)string("test-secret"))
    return id_text(mac)
}

@(test)
billing_http_only_accepts_signed_bounded_events :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-http")
    cfg:=Billing_Config{webhook_secret="test-secret",pro_variant_id="42"}
    if !rig_start(t,&sv,folder,{http_addr="127.0.0.1:0",billing=cfg}) {return}
    defer server_stop(&sv)
    a:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"admin") {return}
    defer machine_close(&a)
    org,_,_:=rig_org(t,&a)
    body:=billing_payload(org,"evt","subscription_created","active",1)
    wrong:=billing_payload(org,"evt","subscription_created","active",1,43)
    header :: proc(body:string) -> string {
        return fmt.tprintf("X-Signature: %s\r\n",billing_sign(body))
    }
    for c in ([]struct {text,headers:string,code:int}{
        {body,"",403},{body,header(wrong),403},{wrong,header(wrong),403},
        {"{",header("{"),400},{body,"Transfer-Encoding: chunked\r\n",400},
        {body,"Content-Length: 0\r\n",400},{body,"Content-Length: 65537\r\n",400},
    }) {play_request(t,&sv,BILLING_PATH,c.text,c.code,c.headers)}
    play_request(t,&sv,"/api/v1/play/abc",body,400,header(body))
    play_request(t,&sv,BILLING_PATH,"",404)
    oversized:=make([]u8,BILLING_BODY_MAX+1,context.temp_allocator)
    testing.expect_value(t,billing_webhook(&sv,"",oversized,1),400)
    blank:Server
    testing.expect_value(t,billing_webhook(&blank,"",oversized,1),404)
    before,_:=remote.org_plan_get(&a.l,org)
    testing.expect_value(t,before.plan,u8(authority.Plan.Free))
    for _ in 0..<2 {play_request(t,&sv,BILLING_PATH,body,200,header(body))}
    after,e:=remote.org_plan_get(&a.l,org)
    testing.expect(t,e==.None && after.plan==1 && after.billing_status==.Active)
    n,_:=sql_scalar(sv.accounts.db,"SELECT count(*) FROM billing_events")
    testing.expect_value(t,n,1)
}

@(test)
billing_orders_retries_and_expires_at_the_boundary :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-transitions")
    cfg:=Billing_Config{webhook_secret="test-secret",pro_variant_id="42",grace_seconds=10}
    if !rig_start(t,&sv,folder,{billing=cfg}) {return}
    defer server_stop(&sv)
    a:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"admin") {return}
    defer machine_close(&a)
    org,_,_:=rig_org(t,&a)
    start,_:=time.rfc3339_to_time_utc("2026-01-01T00:00:00Z")
    for c in ([]struct {
        id,name,state:string,stamp:int,offset:i64,plan:authority.Plan,status:kai.Billing_Status,
    }{
        {"a","subscription_created","on_trial",1,1,.Pro,.Active},
        {"b","subscription_payment_failed","past_due",3,3,.Pro,.Past_Due},
        {"b","subscription_payment_failed","past_due",3,8,.Pro,.Past_Due},
        {"c","subscription_updated","active",2,9,.Pro,.Past_Due},
        {"d","subscription_updated","past_due",4,12,.Pro,.Past_Due},
        {"","","",0,13,.Free,.Past_Due},
        {"e","subscription_payment_success","active",5,14,.Pro,.Active},
        {"f","subscription_cancelled","cancelled",6,86399,.Pro,.Cancelled},
        {"","","",0,86400,.Free,.Cancelled},
        {"g","subscription_resumed","active",7,86401,.Pro,.Active},
        {"h","order_refunded","refunded",6,86402,.Free,.Refunded},
        {"i","subscription_updated","active",7,86403,.Free,.Refunded},
        {"j","subscription_created","active",8,86404,.Pro,.Active},
        {"","subscription_expired","expired",9,86405,.Free,.Expired},
    }) {
        now:=time.to_unix_seconds(start)+c.offset
        if c.name!="" {
            body:=billing_payload(org,c.id,c.name,c.state,c.stamp)
            code:=billing_webhook(&sv,billing_sign(body),transmute([]u8)body,now)
            if !testing.expectf(t,code==200,"event %s returned %d for %s",c.id,code,body) {return}
        }
        o,_:=authority.org_read(sv.backing,org)
        x,e:=billing_reconcile_org(&sv,&o,now)
        read,_:=authority.org_read(sv.backing,org)
        testing.expectf(t,e==.None && x.status==c.status && read.plan==c.plan,
                        "%v produced %v, %v",c,x,read.plan)
    }
}

@(test)
billing_operator_downgrade_keeps_peer_discovery_and_source_export :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-storage")
    if !rig_start(t,&sv,folder,{free_quota=128,billing={checkout_url="https://example.org"}}) {
        return
    }
    defer server_stop(&sv)
    a,b:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"admin") {return}
    defer machine_close(&a)
    org,repo,_:=rig_org(t,&a)
    if !machine_open(t,&b,rig_name(&sv),folder,"reader") {return}
    defer machine_close(&b)
    _,err:=remote.org_plan_get(&b.l,org)
    testing.expect_value(t,err,kai.Error.Unauthorized)
    testing.expect_value(t,remote.member_set(&a.l,org,{key=b.identity.key,role=.Reader,
        name="Ben",device="desk"}),kai.Error.None)
    url,ae:=billing_checkout_url(&sv,&Caller{key=a.identity.key},org)
    testing.expect(t,ae==.None && strings.contains(url,id_text(org)))
    _,ae=billing_checkout_url(&sv,&Caller{key=b.identity.key},org)
    testing.expect_value(t,ae,authority.Error.Unauthorized)
    testing.expect_value(t,remote.org_plan_set(&a.l,org,.Pro,{}),kai.Error.Unauthorized)
    info,e:=remote.org_plan_get(&b.l,org)
    testing.expect(t,e==.None && info.plan==0 && info.repo_limit==128 && info.cache_limit==0)
    key:=store.Hash{0=1}
    testing.expect_value(t,remote.watch(&a.l,org),kai.Error.None)
    testing.expect_value(t,remote.cache_holds(&a.l,org,key),kai.Error.None)
    peers:[kai.SOURCES_MAX]kai.Cache_Source
    count,ce:=remote.cache_sources(&b.l,org,key,false,&peers)
    testing.expect(t,ce==.None && count==1 && peers[0].key==a.identity.key)
    output,_:=store.put(&a.s,{1,2,3})
    store.commit(&a.s)
    chunks:=make([dynamic]store.Hash,context.temp_allocator)
    kai.object_chunks(&a.s,output,kai.scratch_make(),nil,&chunks)
    for plan in ([3]authority.Plan{.Free,.Pro,.Free}) {
        testing.expect_value(t,remote.org_plan_set(&a.l,org,plan,sv.operator),kai.Error.None)
        put:=remote.put(&a.l,&a.s,org,kai.CACHE,chunks[:])
        _,set:=remote.cache_put(&a.l,org,key,output)
        if plan==.Free {
            testing.expect(t,put==.No_Space && set==.No_Space && a.l.refusal==.Quota)
            continue
        }
        testing.expect(t,put==.None && set==.None)
        x,_:=remote.org_plan_get(&a.l,org)
        testing.expect(t,x.billing_status==.Operator && x.repo_limit==100<<30 &&
                         x.cache_limit==20<<30 && x.cache_bytes>0)
        change:=rig_change(t,&a.s,&a.identity,{{"readme","preserved"}})
        testing.expect_value(t,remote.push_head(&a.l,&a.s,org,repo,change,nil),kai.Error.None)
        _,move:=remote.bookmark_move(&a.l,org,repo,"main",{},change)
        testing.expect_value(t,move,kai.Error.None)
    }
    swept:=server_sweep(&sv)
    testing.expect_value(t,swept.outputs,1)
    stats,stats_err:=remote.cache_stats(&b.l,org)
    testing.expect(t,stats_err==.None && stats.entries==0)
    refs,_,re:=remote.refs_read(&b.l,org,repo)
    if !testing.expect(t,re==.None && len(refs.bookmarks)==1) {return}
    rev:=refs.bookmarks[0].target
    _,he:=remote.head_set(&a.l,org,repo,rev)
    testing.expect_value(t,he,kai.Error.No_Space)
    _,me:=remote.bookmark_move(&a.l,org,repo,"other",{},rev)
    testing.expect_value(t,me,kai.Error.No_Space)
    testing.expect_value(t,remote.put(&a.l,&a.s,org,repo,chunks[:]),kai.Error.No_Space)
    _,missing:=remote.missing(&b.l,org,repo,chunks[:])
    testing.expect_value(t,missing,kai.Error.None)
    dest:=fmt.tprintf("%s/export",folder)
    os.make_directory(dest)
    exported:kai.Tree_Export
    defer kai.export_free(&exported)
    testing.expect_value(t,remote.export_revision(&b.l,&b.s,org,repo,rev,dest,nil,&exported),
                         kai.Error.None)
    file,read:=os.read_entire_file(fmt.tprintf("%s/readme",dest),context.temp_allocator)
    testing.expect(t,read==nil && string(file)=="preserved")
    testing.expect_value(t,remote.repo_remove(&a.l,org,repo),kai.Error.None)
}
