package hub

import "core:crypto/hmac"
import "core:encoding/base64"
import "core:encoding/json"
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
BILLING_TEST :: Billing_Config{
    webhook_secret="whsec_MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=",
    organization_id="7cd6a4cc-c0c9-49e8-bfca-975f82eccb2c",
    pro_product_id="4509646a-0d6d-40b6-a0a4-07533ecca792",
    access_token="test-token",
    sandbox=true,
    grace_seconds=10,
}

@(private)
billing_payload :: proc(sv:^Server,org:kai.Org_Id,name,state:string,second:int,sub:=10) -> string {
    cfg:=sv.options.billing
    meta:=fmt.tprintf(`{{"kai_org":"%s","kai_binding":"%s"}}`,id_text(org),billing_binding(sv,org))
    fields:=fmt.tprintf(`"metadata":%s,"id":"sub-%d","cancel_at_period_end":%t,`+
        `"current_period_end":"2090-01-0%dT00:00:00.000000Z"`,
        meta,sub,name=="subscription.canceled",name=="order.paid"?3:2)
    if name=="order.refunded" || name=="order.paid" {
        fields=fmt.tprintf(`"id":"order-%d","subscription_id":"sub-%d","metadata":{{}},`+
            `"paid":true,"subscription":{{%s,"customer_id":"payer","product_id":"%s",`+
            `"status":"active"}}`,sub,sub,fields,cfg.pro_product_id)
    }
    return fmt.tprintf(`{{"type":"%s","timestamp":"2090-01-01T00:00:%02d.123456Z",`+
        `"api_version":"2026-10","data":{{%s,"customer_id":"payer","status":"%s",`+
        `"product_id":"%s","product":{{"id":"%s","organization_id":"%s"}}}}}}`,
        name,second,fields,state,cfg.pro_product_id,cfg.pro_product_id,cfg.organization_id)
}

@(private)
billing_sign :: proc(body,id:string,at:i64) -> Billing_Delivery {
    mac:[32]u8
    msg:=fmt.tprintf("%s.%d.%s",id,at,body)
    key:=string("0123456789abcdef0123456789abcdef")
    hmac.sum(.SHA256,mac[:],transmute([]u8)msg,transmute([]u8)key)
    encoded,_:=base64.encode(mac[:],allocator=context.temp_allocator)
    return {id,fmt.tprintf("%d",at),fmt.tprintf("v1,%s",encoded)}
}

@(test)
billing_standard_webhooks_signature :: proc(t:^testing.T) {
    key:=billing_webhook_key(BILLING_TEST.webhook_secret)
    d:=Billing_Delivery{"evt_1","1735740000","v1,80MgjDTgCu3poGp34F7X1a6m9ZKCwt4P+01z6O7cS0I="}
    body:=transmute([]u8)string("{}")
    for offset in ([5]i64{-301,-300,0,300,301}) {
        testing.expect_value(t,billing_verified(d,body,key,1735740000+offset),abs(offset)<=300)
    }
    for value in ([3]string{"","whsec_abc=","whsec_*******************************="}) {
        testing.expect(t,billing_webhook_key(value)==nil)
    }
    raw:=string("0123456789abcdef0123456789abcdef")
    testing.expect(t,billing_webhook_key(raw)==nil)
    testing.expect(t,billing_verified(d,body,billing_webhook_key(raw,true),1735740000))
    d.id="evt_2"
    testing.expect(t,!billing_verified(d,body,key,1735740000))
    d.id="evt_1"
    d.timestamp="1735740001"
    testing.expect(t,!billing_verified(d,body,key,1735740000))
}

@(test)
billing_http_only_accepts_signed_bounded_events :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-http")
    if !rig_start(t,&sv,folder,{http_addr="127.0.0.1:0",billing=BILLING_TEST}) {return}
    defer server_stop(&sv)
    a:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"admin") {return}
    defer machine_close(&a)
    org,_,_:=rig_org(t,&a)
    body:=billing_payload(&sv,org,"subscription.created","active",1)
    ignored:=`{"type":"order.created"}`
    missing:=billing_payload(&sv,{0=9},"subscription.created","active",1)
    header :: proc(body:string,offset:=0) -> string {
        d:=billing_sign(body,"evt",time.to_unix_seconds(time.now())+i64(offset))
        return fmt.tprintf("webhook-id: %s\r\nWebhook-Timestamp: %s\r\n"+
            "webhook-signature: v2,abc v1,def %s\r\n",d.id,d.timestamp,d.signature)
    }
    for c in ([]struct {text,headers:string,code:int}{
        {body,"",403},{body,header(ignored),403},{body,header(body,-600),403},
        {body,header(body,600),403},{ignored,header(ignored),200},{missing,header(missing),404},
        {"{",header("{"),400},{body,"Transfer-Encoding: chunked\r\n",400},
        {body,"Content-Length: 0\r\n",400},{body,"Content-Length: 65537\r\n",400},
    }) {play_request(t,&sv,BILLING_PATH,c.text,c.code,c.headers)}
    for field in ([3]string{"Webhook-Id","Webhook-Timestamp","Webhook-Signature"}) {
        play_request(t,&sv,BILLING_PATH,body,400,fmt.tprintf("%s%s: x\r\n",header(body),field))
    }
    for c in ([]struct {from,to:string,code:int}{
        {BILLING_TEST.pro_product_id,"another-product",200},
        {BILLING_TEST.organization_id,"another-store",200},
        {"kai_org","custom_field",200},
        {billing_binding(&sv,org),billing_binding(&sv,{0=9}),200},
        {"current_period_end","invalid",400},
        {"123456Z","bad-date",400},
        {"2026-10","other-version",400},
    }) {
        other,_:=strings.replace_all(body,c.from,c.to,context.temp_allocator)
        play_request(t,&sv,BILLING_PATH,other,c.code,header(other))
    }
    play_request(t,&sv,"/api/v1/play/abc",body,400,header(body))
    play_request(t,&sv,BILLING_PATH,"",404)
    oversized:=make([]u8,BILLING_BODY_MAX+1,context.temp_allocator)
    testing.expect_value(t,billing_webhook(&sv,{},oversized,1),400)
    blank:Server
    testing.expect_value(t,billing_webhook(&blank,{},oversized,1),404)
    before,_:=remote.org_plan_get(&a.l,org)
    testing.expect_value(t,before.plan,u8(authority.Plan.Free))
    for _ in 0..<2 {play_request(t,&sv,BILLING_PATH,body,200,header(body))}
    retry:=billing_payload(&sv,org,"subscription.revoked","canceled",2)
    play_request(t,&sv,BILLING_PATH,retry,200,header(retry))
    after,e:=remote.org_plan_get(&a.l,org)
    testing.expect(t,e==.None && after.plan==1 && after.billing_status==.Active)
    n,_:=sql_scalar(sv.accounts.db,"SELECT count(*) FROM billing_events")
    testing.expect_value(t,n,1)
}

@(test)
billing_orders_retries_and_expires_at_the_boundary :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-transitions")
    if !rig_start(t,&sv,folder,{billing=BILLING_TEST}) {return}
    defer server_stop(&sv)
    a:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"admin") {return}
    defer machine_close(&a)
    org,_,_:=rig_org(t,&a)
    start,_:=time.rfc3339_to_time_utc("2090-01-01T00:00:00Z")
    for c in ([]struct {
        id,name,state:string,stamp:int,offset:i64,plan:authority.Plan,status:kai.Billing_Status,
    }{
        {"unknown","subscription.created","incomplete",1,0,.Free,.None},
        {"trial","subscription.created","trialing",1,0,.Free,.None},
        {"cycle","subscription.cycled","active",1,0,.Free,.None},
        {"a","subscription.created","active",1,1,.Pro,.Active},
        {"b","subscription.past_due","past_due",3,6,.Pro,.Past_Due},
        {"b","subscription.past_due","past_due",3,8,.Pro,.Past_Due},
        {"c","subscription.updated","active",2,9,.Pro,.Past_Due},
        {"d","subscription.updated","past_due",4,12,.Pro,.Past_Due},
        {"","","",0,13,.Free,.Past_Due},
        {"e","subscription.active","active",5,14,.Pro,.Active},
        {"f","subscription.canceled","active",6,86399,.Pro,.Cancelled},
        {"","","",0,86400,.Free,.Cancelled},
        {"g","subscription.uncanceled","active",7,86401,.Pro,.Active},
        {"pause","subscription.paused","paused",8,86402,.Free,.Expired},
        {"resume","subscription.resumed","active",9,86403,.Pro,.Active},
        {"renew","order.paid","paid",10,86404,.Pro,.Active},
        {"","","",0,172800,.Pro,.Active},
        {"","","",0,259200,.Free,.Active},
        {"ended","subscription.revoked","unpaid",11,259201,.Free,.Expired},
        {"tie","subscription.updated","active",11,259202,.Free,.Expired},
    }) {
        now:=time.to_unix_seconds(start)+c.offset
        if c.name!="" {
            body:=billing_payload(&sv,org,c.name,c.state,c.stamp)
            code:=billing_webhook(&sv,billing_sign(body,c.id,now),transmute([]u8)body,now)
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
billing_grants_are_independent :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-grants")
    if !rig_start(t,&sv,folder,{billing=BILLING_TEST}) {return}
    defer server_stop(&sv)
    a:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"admin") {return}
    defer machine_close(&a)
    org,_,_:=rig_org(t,&a)
    start,_:=time.rfc3339_to_time_utc("2090-01-01T00:00:00Z")
    now:=time.to_unix_seconds(start)
    for c,i in ([]struct {sub:int,name,state:string,stamp:int,plan:authority.Plan}{
        {10,"subscription.created","active",1,.Pro},
        {11,"subscription.active","active",2,.Pro},
        {11,"subscription.canceled","canceled",3,.Pro},
        {11,"subscription.revoked","canceled",4,.Pro},
        {11,"order.refunded","refunded",2,.Pro},
        {11,"subscription.updated","active",5,.Pro},
        {10,"order.refunded","partially_refunded",6,.Pro},
        {10,"subscription.updated","active",9,.Pro},
        {10,"order.refunded","refunded",7,.Free},
        {10,"subscription.updated","active",8,.Free},
        {12,"order.refunded","refunded",3,.Free},
        {12,"subscription.created","active",1,.Free},
        {13,"subscription.created","active",4,.Pro},
        {13,"subscription.canceled","active",5,.Pro},
        {13,"subscription.updated","canceled",6,.Free},
    }) {
        body:=billing_payload(&sv,org,c.name,c.state,c.stamp,c.sub)
        d:=billing_sign(body,fmt.tprintf("id-%d",i),now)
        code:=billing_webhook(&sv,d,transmute([]u8)body,now)
        o,e:=authority.org_read(sv.backing,org)
        testing.expectf(t,code==200 && e==.None && o.plan==c.plan,
                        "%v returned %d, plan %v",c,code,o.plan)
    }
    o,_:=authority.org_read(sv.backing,org)
    plan,_:=billing_effective_plan(&sv,&o,now+86400)
    testing.expect_value(t,plan,authority.Plan.Free)
    testing.expect_value(t,remote.org_plan_set(&a.l,org,.Pro,sv.operator),kai.Error.None)
    body:=billing_payload(&sv,org,"subscription.revoked","canceled",7,sub=13)
    d:=billing_sign(body,"op",now)
    testing.expect_value(t,billing_webhook(&sv,d,transmute([]u8)body,now),200)
    info,e:=remote.org_plan_get(&a.l,org)
    testing.expect(t,e==.None && info.plan==1 && info.billing_status==.Operator)
}

@(test)
billing_operator_downgrade_keeps_peer_discovery_and_source_export :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-storage")
    if !rig_start(t,&sv,folder,{free_quota=128}) {return}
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
    _,ae:=remote.org_checkout(&a.l,org)
    testing.expect_value(t,ae,kai.Error.Missing)
    _,ae=remote.org_checkout(&b.l,org)
    testing.expect_value(t,ae,kai.Error.Unauthorized)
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
        reader,re:=remote.org_plan_get(&b.l,org)
        testing.expect(t,re==.None && reader==x,"members share the org plan, usage and limits")
        testing.expect(t,x.billing_status==.Operator && x.repo_limit==100<<30 &&
                         x.cache_limit==20<<30 && x.cache_bytes>0)
        change:=rig_change(t,&a.s,&a.identity,{{"readme","preserved"}})
        testing.expect_value(t,remote.push_head(&a.l,&a.s,org,repo,change,nil),kai.Error.None)
        used,known:=org_holds(&sv,org,.Repos)
        if !testing.expect(t,known && used>0) {return}
        server_wrote(&sv,org,.Repos,sv.options.pro_quota-used)
        _,move:=remote.bookmark_move(&a.l,org,repo,"main",{},change)
        testing.expect_value(t,move,kai.Error.None)
        testing.expect_value(t,server_sweep(&sv).outputs,0)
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

@(test)
billing_checkout_settings_and_url :: proc(t:^testing.T) {
    site:=BILLING_TEST
    site.embed_origins="https://example.org,https://127.0.0.1:4433"
    for c in ([]struct {origin:string,ok:bool}{
        {"https://example.org",true},{"https://127.0.0.1:4433",true},
        {"http://example.org",false},{"https://example.org.evil",false},
        {"https://example.org/path",false},{"",false},
    }) {testing.expect_value(t,billing_embed_allowed(site,c.origin),c.ok)}
    local :: "127.0.0.1:9876"
    cfg:=BILLING_TEST
    testing.expect(t,billing_config_valid({},""))
    testing.expect(t,!billing_config_valid(cfg,""))
    testing.expect(t,billing_config_valid(cfg,local))
    cfg.webhook_secret="0123456789abcdef0123456789abcdef"
    testing.expect(t,!billing_config_valid(cfg,"0.0.0.0:9876"))
    testing.expect(t,billing_config_valid(cfg,local))
    cfg.sandbox=false
    testing.expect(t,!billing_config_valid(cfg,local))
    cfg=BILLING_TEST
    cfg.access_token="secret\nHeader: unexpected"
    testing.expect(t,!billing_config_valid(cfg,local))
    cfg=BILLING_TEST
    cfg.pro_product_id="invalid"
    testing.expect(t,!billing_config_valid(cfg,local))

    for c in ([]struct{url:string,ok:bool}{
        {"https://polar.sh/checkout/example",true},
        {"https://sandbox.polar.sh/checkout/example",true},
        {"https://polar.sh.evil.test/checkout/example",false},
        {"https://polar.sh@example.org/",false},
        {"https://polar.sh/checkout/example\n",false},
        {"http://sandbox.polar.sh/checkout/example",false},
    }) {testing.expect_value(t,kai.checkout_url_valid(c.url),c.ok)}
}

@(test)
billing_web_device_and_checkout_are_single_use :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-web")
    if !rig_start(t,&sv,folder,{http_addr="127.0.0.1:0",billing=BILLING_TEST}) {return}
    defer server_stop(&sv)
    a,b:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"admin") {return}
    defer machine_close(&a)
    if !machine_open(t,&b,rig_name(&sv),folder,"other") {return}
    defer machine_close(&b)
    headers :: "X-Kai-Billing: 1\r\n"
    buf:[kai.BILLING_CODE_SIZE]u8
    code:=kai.billing_code(&a.identity,sv.identity.key,time.now(),&buf)
    play_request(t,&sv,BILLING_LOGIN,code,403,headers)
    _,e:=remote.account_register(&a.l,"alice","Alice","PC")
    if !testing.expect_value(t,e,kai.Error.None) {return}
    org,_,_:=rig_org(t,&a)
    other:=kai.random_id(kai.Org_Id)
    testing.expect_value(t,remote.org_create(&b.l,other,"Elsewhere","B","PC",sv.operator),
                         kai.Error.None)
    for c in ([]struct {server:kai.Key,at:time.Time}{
        {b.identity.key,time.now()},
        {sv.identity.key,time.time_add(time.now(),-kai.BILLING_CODE_TTL)},
        {sv.identity.key,time.time_add(time.now(),time.Minute)},
    }) {
        body:=kai.billing_code(&a.identity,c.server,c.at,&buf)
        play_request(t,&sv,BILLING_LOGIN,body,403,headers)
    }
    code=kai.billing_code(&a.identity,sv.identity.key,time.now(),&buf)
    play_request(t,&sv,BILLING_LOGIN,code,400)
    play_request(t,&sv,BILLING_LOGIN,code,400,headers+headers)
    play_request(t,&sv,BILLING_LOGIN,fmt.tprintf("%s0",code),400,headers)
    buf[200]=buf[200]=='0'?'1':'0'
    play_request(t,&sv,BILLING_LOGIN,code,403,headers)
    for i in 0..<3 {
        code=kai.billing_code(&a.identity,sv.identity.key,time.now(),&buf)
        data:=play_request(t,&sv,BILLING_LOGIN,code,200,headers)
        play_request(t,&sv,BILLING_LOGIN,code,403,headers)
        info:struct {ticket:string,orgs:[]Billing_Choice,sandbox:bool}
        if !testing.expect(t,json.unmarshal(transmute([]u8)data,&info,
            allocator=context.temp_allocator)==nil && len(info.ticket)==64 &&
            len(info.orgs)==1 && info.sandbox) {return}
        testing.expect(t,info.orgs[0].id==id_text(org) && info.orgs[0].name=="studio" &&
                       info.orgs[0].pro==(i==2))
        if i==1 {
            testing.expect_value(t,remote.org_plan_set(&a.l,org,.Pro,sv.operator),kai.Error.None)
        }
        request:=fmt.tprintf("%s%s",info.ticket,id_text(i==0?other:org))
        play_request(t,&sv,BILLING_CHECKOUT,request,i==0?403:409,headers)
        play_request(t,&sv,BILLING_CHECKOUT,request,403,headers)
    }
}

@(test)
billing_renewal_selection_tracks_verified_subscription :: proc(t:^testing.T) {
    sv:Server
    folder:=base.test_folder(t,"billing-renewal")
    if !rig_start(t,&sv,folder,{http_addr="127.0.0.1:0",billing=BILLING_TEST}) {return}
    defer server_stop(&sv)
    a:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"admin") {return}
    defer machine_close(&a)
    _,err:=remote.account_register(&a.l,"alice","Alice","PC")
    if !testing.expect_value(t,err,kai.Error.None) {return}
    org,_,_:=rig_org(t,&a)
    o,_:=authority.org_read(sv.backing,org)
    sub :: "23123456-0123-4567-89ab-0123456789ab"
    now:=time.to_unix_seconds(time.now())
    ev:=Billing_Event{org=org,subscription=sub,customer="buyer",status=.Active,
                      period_end=now+3600,at=now*1e9,id="active",name="subscription.active"}
    _,e:=billing_reconcile_org(&sv,&o,now,&ev)
    testing.expect_value(t,e,authority.Error.None)
    headers :: "X-Kai-Billing: 1\r\n"
    buf:[kai.BILLING_CODE_SIZE]u8
    code:=kai.billing_code(&a.identity,sv.identity.key,time.now(),&buf)
    data:=play_request(t,&sv,BILLING_LOGIN,code,200,headers)
    testing.expect(t,!strings.contains(data,sub) && !strings.contains(data,"buyer"))
    info:struct {ticket:string,orgs:[]Billing_Choice,sandbox:bool}
    if !testing.expect(t,json.unmarshal(transmute([]u8)data,&info,
        allocator=context.temp_allocator)==nil && len(info.orgs)==1 &&
        len(info.orgs[0].renewals)==1) {return}
    row:=info.orgs[0].renewals[0]
    testing.expect(t,row.state=="active" && len(row.ref)==64 && row.period_end==now+3600)
    ticket:[32]u8
    testing.expect(t,kai.hex_parse(info.ticket,ticket[:]))
    selected:string
    _,e=billing_renewals(&sv.accounts,org,{},now,row.ref,&selected)
    testing.expect(t,e==.None && selected=="")
    _,e=billing_renewals(&sv.accounts,org,ticket,now,row.ref,&selected)
    testing.expect(t,e==.None && selected==sub)
    request:=fmt.tprintf("%s%s%s",info.ticket,id_text(org),row.ref)
    play_request(t,&sv,BILLING_CANCEL,request,400)
    play_request(t,&sv,BILLING_CANCEL,request[:96],400,headers)
    ev.id,ev.name,ev.at,ev.status="stop","subscription.canceled",ev.at+1,.Cancelled
    _,e=billing_reconcile_org(&sv,&o,now,&ev)
    testing.expect(t,e==.None && o.plan==.Pro)
    play_request(t,&sv,BILLING_CANCEL,request,409,headers)
    play_request(t,&sv,BILLING_CANCEL,request,403,headers)
    rows,re:=billing_renewals(&sv.accounts,org,ticket,now)
    testing.expect(t,re==.None && len(rows)==1 && rows[0].state=="cancelled" && rows[0].ref=="")
    rows,re=billing_renewals(&sv.accounts,org,ticket,now+3600)
    testing.expect(t,re==.None && len(rows)==0)
    for expected in ([]bool{false,true}) {
        reply:=fmt.tprintf(`{{"id":"%s","product_id":"%s","cancel_at_period_end":%t}}`,
                           sub,BILLING_TEST.pro_product_id,expected)
        value,je:=json.parse(transmute([]u8)reply,.JSON,true,context.temp_allocator)
        obj,_:=value.(json.Object)
        testing.expect(t,je==nil && billing_cancelled(obj,sub,BILLING_TEST.pro_product_id)==expected)
        testing.expect(t,!billing_cancelled(obj,sub,"other") &&
                       !billing_cancelled(obj,"other",BILLING_TEST.pro_product_id))
    }
}
