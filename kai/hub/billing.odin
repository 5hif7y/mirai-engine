package hub

import "core:crypto"
import "core:crypto/hmac"
import "core:encoding/base64"
import "core:encoding/json"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:third_party/sqlite"

Billing_Config :: struct {
    webhook_secret,pro_product_id,organization_id,access_token:string,
    embed_origins:string,
    sandbox:bool,
    grace_seconds:i64,
}

BILLING_BODY_MAX :: 64<<10
BILLING_PATH :: "/api/v1/billing/webhooks/polar"

@(private)
Billing_Event :: struct {
    org:kai.Org_Id,
    id,name,customer,subscription,order:string,
    status:kai.Billing_Status,
    at:i64, // Unix nanoseconds preserve ordering of updates within a second.
    period_end:i64,
    plan:authority.Plan,
}

@(private)
Entitlement :: struct {
    plan:authority.Plan,
    status:kai.Billing_Status,
    period_end,grace_until,last_event_at:i64,
}

@(private)
billing_until :: proc(x:Entitlement,grace:i64) -> i64 {
    #partial switch x.status {
    case .Operator: if x.plan==.Pro {return max(i64)}
    case .Active:
        if x.period_end==0 {return 0}
        return x.period_end+max(grace,86400)
    case .Past_Due: return x.grace_until
    case .Cancelled: return x.period_end
    }
    return 0
}

@(private)
billing_apply :: proc(db:^sqlite.Db,ev:Billing_Event,now,grace:i64) -> authority.Error {
    id:=([16]u8)(ev.org)
    if ev.status==.Operator {
        return sql_run(db,"INSERT OR REPLACE INTO org_entitlements VALUES(?,?,?,?)",
                       id,i64(ev.plan),ev.at,now)
    }
    sql_run(db,`INSERT INTO billing_events VALUES(?,?,?,?,?)
        ON CONFLICT(event_id) DO NOTHING`,ev.id,id,ev.name,ev.at,now) or_return
    if (sql_scalar(db,"SELECT changes()") or_return)==0 {return .None}

    // A full refund can arrive before creation or after a newer subscription snapshot.
    // Store it even on first delivery, so a late activation cannot restore access.
    until:=i64(0)
    if ev.status==.Past_Due {until=ev.at/1e9+grace}
    {
        s:=sql_prepare(db,`SELECT status,grace_until,last_event_at,customer_id
            FROM org_subscriptions WHERE org_id=? AND subscription_id=?`,
            id,ev.subscription) or_return
        defer sqlite.finalize(s)
        if sql_row(s) or_return {
            status:=kai.Billing_Status(sqlite.column_int64(s,0))
            last:=sqlite.column_int64(s,2)
            if ev.customer!=sql_text(s,3) {return .Unauthorized}
            // On equal event timestamps, the more restrictive status wins.
            if status==.Refunded || ev.status!=.Refunded &&
               (ev.at<last || ev.at==last && ev.status<=status) {return .None}
            if status==.Past_Due && ev.status==.Past_Due {until=sqlite.column_int64(s,1)}
        }
    }
    return sql_run(db,`INSERT INTO org_subscriptions VALUES(?,?,?,?,?,?,?,?,?)
        ON CONFLICT(org_id,subscription_id) DO UPDATE SET status=excluded.status,
        order_id=coalesce(nullif(excluded.order_id,''),order_id),period_end=excluded.period_end,
        grace_until=excluded.grace_until,last_event_at=max(last_event_at,excluded.last_event_at),
        updated_at=excluded.updated_at`,
        id,ev.subscription,ev.order,i64(ev.status),ev.customer,ev.period_end,until,ev.at,now)
}

// SQLite owns the verified state. Never hold accounts.lock during org reads or
// writes, since the authority resolves account memberships through that lock.
@(private)
billing_record :: proc(a:^Accounts,o:^authority.Org,event:^Billing_Event,now,grace:i64) ->
    (x:Entitlement,error:authority.Error) {
    sync.mutex_lock(&a.lock)
    defer sync.mutex_unlock(&a.lock)
    db:=a.db
    id:=([16]u8)(o.id)
    if event!=nil {sql_run(db,"BEGIN IMMEDIATE") or_return}
    defer {if event!=nil && error!=.None {sql_run(db,"ROLLBACK")}}
    if event!=nil {billing_apply(db,event^,now,grace) or_return}
    {
        s:=sql_prepare(db,`SELECT plan,?,0,0,last_event_at FROM org_entitlements WHERE org_id=?
            UNION ALL SELECT 0,status,period_end,grace_until,last_event_at
            FROM org_subscriptions WHERE org_id=?`,i64(kai.Billing_Status.Operator),id,id) or_return
        defer sqlite.finalize(s)
        // Relay access lasts through the longest grant. After lapse report the latest event.
        best:=i64(0)
        for sql_row(s) or_return {
            plan,status:=sqlite.column_int64(s,0),sqlite.column_int64(s,1)
            if plan<0 || plan>i64(max(authority.Plan)) ||
               status<1 || status>i64(max(kai.Billing_Status)) {return {},.Corrupt}
            row:=Entitlement{authority.Plan(plan),kai.Billing_Status(status),
                sqlite.column_int64(s,2),sqlite.column_int64(s,3),sqlite.column_int64(s,4)}
            until:=billing_until(row,grace)
            if until>now {row.plan=.Pro} else {until=0}
            if until>best || until==best && row.last_event_at>x.last_event_at {
                x,best=row,until
            }
        }
    }
    if event!=nil {sql_run(db,"COMMIT") or_return}
    return
}

// Serialize a committed entitlement with its authority projection. A retry,
// read or sweep repairs an interrupted document write.
@(private)
billing_reconcile_org :: proc(sv:^Server,o:^authority.Org,now:i64,event:^Billing_Event=nil) ->
    (x:Entitlement,error:authority.Error) {
    sync.mutex_lock(&sv.billing_lock)
    defer sync.mutex_unlock(&sv.billing_lock)
    if event!=nil {o^=authority.org_read(sv.backing,event.org) or_return}
    x=billing_record(&sv.accounts,o,event,now,sv.options.billing.grace_seconds) or_return
    sync.mutex_lock(&sv.lock)
    if stores:=sv.orgs[o.id];stores!=nil {
        stores.relay_until=x.plan==.Pro?billing_until(x,sv.options.billing.grace_seconds):0
        if x.plan==.Free && stores.relay_active {relay_disable(sv,o.id,stores)}
    }
    sync.mutex_unlock(&sv.lock)
    if o.plan!=x.plan {
        authority.plan_set(sv.backing,o.id,x.plan,now*1e9) or_return
        o.plan=x.plan
        server_event(sv,o.id,.Org,{})
    }
    return
}

@(private)
billing_effective_plan :: proc(sv:^Server,o:^authority.Org,now:i64) ->
    (plan:authority.Plan,error:authority.Error) {
    x:=billing_reconcile_org(sv,o,now) or_return
    return x.plan,.None
}

@(private)
Billing_Delivery :: struct {id,timestamp,signature:string}

@(private)
billing_webhook_key :: proc(secret:string,sandbox:=false) -> []u8 {
    // Polar CLI signs forwarded sandbox deliveries with a raw ASCII key.
    if sandbox && len(secret)==32 {
        id:[16]u8
        if kai.hex_parse(secret,id[:]) {return transmute([]u8)secret}
    }
    prefix :: "whsec_"
    if !strings.has_prefix(secret,prefix) || len(secret)>len(prefix)+88 {return nil}
    key,err:=base64.decode(secret[len(prefix):],allocator=context.temp_allocator,options={.Strict})
    if err!=nil || len(key)<24 || len(key)>64 {return nil}
    return key
}

@(private)
billing_verified :: proc(d:Billing_Delivery,body,key:[]u8,now:i64) -> bool {
    if len(d.id)==0 || len(d.id)>256 || len(d.timestamp)==0 || len(d.timestamp)>12 ||
       len(key)==0 {return false}
    for c in d.id {if c<'!' || c>'~' || c=='.' {return false}}
    at:=i64(0)
    for c in d.timestamp {
        if c<'0' || c>'9' {return false}
        at=at*10+i64(c-'0')
    }
    if now<at-300 || now>at+300 {return false}

    ctx:hmac.Context
    hmac.init(&ctx,.SHA256,key)
    for part in ([4]string{d.id,".",d.timestamp,"."}) {hmac.update(&ctx,transmute([]u8)part)}
    hmac.update(&ctx,body)
    mac:[32]u8
    hmac.final(&ctx,mac[:])
    encoded:[44]u8
    expected,err:=base64.encode_into_buf(encoded[:],mac[:])
    if err!=nil {return false}
    remaining:=d.signature
    for sig in strings.split_iterator(&remaining," ") {
        if len(sig)==len(expected)+3 && strings.has_prefix(sig,"v1,") &&
           crypto.compare_constant_time(expected,transmute([]u8)sig[3:])==1 {return true}
    }
    return false
}

@(private)
billing_date :: proc(v:json.Value) -> (time.Time,bool) {
    if v==nil {return {},true}
    if _,null:=v.(json.Null);null {return {},true}
    s,_:=v.(string)
    if len(s)<20 || len(s)>30 || s[10]!='T' || s[len(s)-1]!='Z' {return {},false}
    // Preserve up to nine fractional digits for comparing events within a second.
    whole:[20]u8
    copy(whole[:19],s[:19])
    whole[19]='Z'
    at,n:=time.rfc3339_to_time_utc(string(whole[:]))
    if n!=20 || at._nsec<=0 {return {},false}
    if len(s)>20 {
        if len(s)<22 || s[19]!='.' {return {},false}
        scale:=i64(100_000_000)
        for d in s[20:len(s)-1] {
            if d<'0' || d>'9' {return {},false}
            at._nsec+=i64(d-'0')*scale
            scale/=10
        }
    }
    return at,at._nsec>0
}

@(private)
billing_parse :: proc(sv:^Server,body:[]u8) -> (ev:Billing_Event,status:int) {
    cfg:=sv.options.billing
    value,e:=json.parse(body,.JSON,true,context.temp_allocator)
    if e!=nil || strings.contains(string(body),"\x00") {return {},400}
    root,_:=value.(json.Object)
    ev.name,_=root["type"].(string)
    switch ev.name {
    case "": return {},400
    case "subscription.created","subscription.updated","subscription.active",
         "subscription.canceled","subscription.uncanceled",
         "subscription.revoked","subscription.past_due","subscription.paused",
         "subscription.resumed","order.refunded","order.paid":
    // subscription.cycled fires before the renewal payment has been attempted.
    case: return {},200
    }
    if version,ok:=root["api_version"].(string);ok && version!="2026-10" {return {},400}

    data,_:=root["data"].(json.Object)
    product,_:=data["product"].(json.Object)
    product_id,_:=data["product_id"].(string)
    nested_id,_:=product["id"].(string)
    organization,_:=product["organization_id"].(string)
    if product_id!=cfg.pro_product_id || nested_id!=product_id ||
       organization!=cfg.organization_id {return {},200}
    ev.customer,_=data["customer_id"].(string)
    ev.subscription,_=data["id"].(string)
    state,_:=data["status"].(string)
    if ev.name=="order.refunded" || ev.name=="order.paid" {
        refund:=ev.name=="order.refunded"
        paid,_:=data["paid"].(bool)
        if refund && state!="refunded" || !refund && (state!="paid" || !paid) {return {},200}
        ev.order=ev.subscription
        ev.subscription,_=data["subscription_id"].(string)
        if ev.order=="" || len(ev.order)>256 {return {},400}
        // Only a subscription snapshot can establish access and its paid period.
        if sub,ok:=data["subscription"].(json.Object);ok {
            id,_:=sub["id"].(string)
            customer,_:=sub["customer_id"].(string)
            sku,_:=sub["product_id"].(string)
            if id!=ev.subscription || customer!=ev.customer || sku!=product_id {return {},400}
            data=sub
            state,_=data["status"].(string)
        } else if !refund {return {},200}
        if refund {ev.status=.Refunded}
    }
    meta,_:=data["metadata"].(json.Object)
    if ev.subscription=="" || len(ev.subscription)>256 ||
       ev.customer=="" || len(ev.customer)>256 {return {},400}
    org,_:=meta["kai_org"].(string)
    binding,_:=meta["kai_binding"].(string)
    if !kai.hex_parse(org,ev.org[:]) || ev.org=={} || len(binding)!=64 {return {},200}
    expected:=billing_binding(sv,ev.org)
    if crypto.compare_constant_time(transmute([]u8)expected,transmute([]u8)binding)!=1 {
        return {},200
    }
    at,ok:=billing_date(root["timestamp"])
    if !ok || at=={} {return {},400}
    ev.at=at._nsec
    if ev.status==.Refunded {return ev,200}

    period,p:=billing_date(data["current_period_end"])
    ends,a:=billing_date(data["ends_at"])
    ended,b:=billing_date(data["ended_at"])
    if !p || !a || !b {return {},400}
    ev.period_end=time.to_unix_seconds(period)
    if ends!={} {ev.period_end=min(ev.period_end,time.to_unix_seconds(ends))}
    cancel,_:=data["cancel_at_period_end"].(bool)
    pause,_:=data["pause_at_period_end"].(bool)
    switch {
    case ended!={} || ev.name=="subscription.revoked" || ev.name=="subscription.paused" ||
         state=="unpaid" || state=="incomplete_expired" || state=="paused" || state=="trial_ended":
        ev.status=.Expired
    case state=="incomplete" || state=="trialing": return {},200
    case state=="past_due": ev.status=.Past_Due
    case state=="canceled" && !cancel:
        ev.status=.Expired
    case state=="active" || state=="canceled":
        if ev.period_end<=0 {return {},400}
        ev.status=.Active
        if ev.name=="subscription.canceled" || cancel || pause || ends!={} {
            ev.status=.Cancelled
        }
    case: return {},400
    }
    return ev,200
}

@(private)
billing_webhook :: proc(sv:^Server,d:Billing_Delivery,body:[]u8,now:i64) -> int {
    cfg:=sv.options.billing
    if cfg.webhook_secret=="" || cfg.pro_product_id=="" || cfg.organization_id=="" {return 404}
    if len(body)==0 || len(body)>BILLING_BODY_MAX {return 400}
    key:=billing_webhook_key(cfg.webhook_secret,cfg.sandbox)
    if !billing_verified(d,body,key,now) {return 403}
    ev,status:=billing_parse(sv,body)
    if status!=200 || ev.status==.None {return status}
    ev.id=d.id
    sync.rw_mutex_shared_lock(&sv.fence)
    defer sync.rw_mutex_shared_unlock(&sv.fence)
    o:authority.Org
    _,e:=billing_reconcile_org(sv,&o,now,&ev)
    if e==.Missing {return 404}
    if e==.Unauthorized {return 403}
    return e==.None?200:503
}

@(private)
request_plan :: proc(se:^Caller,kind:kai.Msg,id:u32,org:kai.Org_Id,r:^kai.Reader) -> bool {
    sv:=se.sv
    now:=time.to_unix_seconds(time.now())
    if kind==.Org_Plan_Set {
        plan:=kai.read_value(r,authority.Plan)
        secret:=kai.read_value(r,[32]u8)
        if !whole(r) || plan>max(authority.Plan) {return false}
        if !is_operator(sv,secret) {return settle(se,id,.Unauthorized)}
        event:=Billing_Event{org=org,plan=plan,status=.Operator,at=now*1e9}
        o:authority.Org
        _,e:=billing_reconcile_org(sv,&o,now,&event)
        return settle(se,id,e)
    }
    if !whole(r) {return false}
    o,e:=authority.org_read(sv.backing,org)
    if e!=.None {return settle(se,id,e)}
    if _,member:=authority.org_role(&o,se.key);!member {return settle(se,id,.Unauthorized)}
    x,be:=billing_reconcile_org(sv,&o,now)
    if be!=.None {return settle(se,id,be)}
    repos,a:=org_holds(sv,org,.Repos)
    cache,b:=org_holds(sv,org,.Cache)
    if !a || !b {return settle(se,id,.Io)}
    info:=kai.Plan_Info{plan=u8(x.plan),billing_status=x.status,period_end=i64le(x.period_end),
        grace_until=i64le(x.grace_until),repo_bytes=i64le(repos),cache_bytes=i64le(cache),
        repo_limit=i64le(repo_limit(sv,&o))}
    if x.plan==.Pro {
        info.cache_limit=i64le(sv.options.pro_cache_quota)
        if sv.options.relay_enabled {info.relay_limit=i64le(sv.options.pro_relay_quota)}
    }
    sync.mutex_lock(&sv.lock)
    info.relay_bytes=i64le(relay_usage(sv.orgs[org],now))
    sync.mutex_unlock(&sv.lock)
    return answer(se,id,mem.ptr_to_bytes(&info))
}
