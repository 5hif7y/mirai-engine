package hub

import "core:crypto"
import "core:crypto/hmac"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:third_party/sqlite"

Billing_Config :: struct {
    webhook_secret,pro_variant_id,checkout_url:string,
    grace_seconds:i64,
}

BILLING_BODY_MAX :: 64<<10
BILLING_PATH :: "/api/v1/billing/webhooks/lemonsqueezy"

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
        if x.period_end==0 {return max(i64)}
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

    // Refunds are final, even when delivered behind a newer subscription update.
    if ev.status==.Refunded {
        return sql_run(db,`UPDATE org_subscriptions SET status=?,grace_until=0,
            last_event_at=max(last_event_at,?),updated_at=? WHERE org_id=? AND
            ((?<>'' AND subscription_id=?) OR (?<>'' AND order_id=?))`,
            i64(ev.status),ev.at,now,id,ev.subscription,ev.subscription,ev.order,ev.order)
    }
    period,until:=ev.period_end,i64(0)
    if ev.status==.Past_Due {until=now+grace}
    {
        s:=sql_prepare(db,`SELECT status,period_end,grace_until,last_event_at
            FROM org_subscriptions WHERE org_id=? AND subscription_id=?`,
            id,ev.subscription) or_return
        defer sqlite.finalize(s)
        if sql_row(s) or_return {
            status:=kai.Billing_Status(sqlite.column_int64(s,0))
            last:=sqlite.column_int64(s,3)
            if status==.Refunded || ev.at<last || status==.Expired && ev.at==last {
                return .None
            }
            if status==.Past_Due && ev.status==.Past_Due {until=sqlite.column_int64(s,2)}
            if ev.order=="" && period==0 {period=sqlite.column_int64(s,1)}
        } else if ev.order=="" {
            // Invoices carry no variant and cannot establish a subscription.
            return .None
        }
    }
    return sql_run(db,`INSERT INTO org_subscriptions VALUES(?,?,?,?,?,?,?,?,?)
        ON CONFLICT(org_id,subscription_id) DO UPDATE SET status=excluded.status,
        period_end=excluded.period_end,grace_until=excluded.grace_until,
        last_event_at=excluded.last_event_at,updated_at=excluded.updated_at`,
        id,ev.subscription,ev.order,i64(ev.status),ev.customer,period,until,ev.at,now)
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
billing_checkout_url :: proc(sv:^Server,se:^Caller,org:kai.Org_Id) ->
    (link:string,error:authority.Error) {
    o:=authority.org_read(sv.backing,org) or_return
    if role,_:=authority.org_role(&o,se.key);role<.Admin {return "",.Unauthorized}
    url:=sv.options.billing.checkout_url
    if url=="" {return "",.Missing}
    sep:=strings.contains(url,"?")?"&":"?"
    return fmt.tprintf("%s%scheckout[custom][org_id]=%s",url,sep,id_text(org)),.None
}

@(private)
billing_id :: proc(v:json.Value) -> string {
    #partial switch n in v {
    case string: return n
    case i64: if n>0 {return fmt.tprintf("%d",n)}
    }
    return ""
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
billing_parse :: proc(body:[]u8,variant,fallback:string) -> (ev:Billing_Event,status:int) {
    value,e:=json.parse(body,.JSON,true,context.temp_allocator)
    if e!=nil || strings.contains(string(body),"\x00") {return {},400}
    root,_:=value.(json.Object)
    meta,_:=root["meta"].(json.Object)
    custom,_:=meta["custom_data"].(json.Object)
    data,_:=root["data"].(json.Object)
    attr,_:=data["attributes"].(json.Object)
    ev.name,_=meta["event_name"].(string)
    kind,_:=data["type"].(string)
    state,_:=attr["status"].(string)
    switch ev.name {
    case "": return {},400
    case "order_refunded":
        if kind!="orders" {return {},400}
        item,_:=attr["first_order_item"].(json.Object)
        product:=billing_id(item["variant_id"])
        if product=="" {product=billing_id(attr["variant_id"])}
        if product!=variant || state!="refunded" {return {},200}
        ev.order=billing_id(data["id"])
        if ev.order=="" {return {},400}
        ev.status=.Refunded
    case "subscription_payment_success","subscription_payment_failed",
         "subscription_payment_refunded":
        if kind!="subscription-invoices" {return {},400}
        ev.subscription=billing_id(attr["subscription_id"])
        if ev.subscription=="" {return {},400}
        switch ev.name {
        case "subscription_payment_success": ev.status=.Active
        case "subscription_payment_failed": ev.status=.Past_Due
        case "subscription_payment_refunded":
            if state!="refunded" {return {},200}
            ev.status=.Refunded
        }
    case "subscription_created","subscription_updated","subscription_cancelled",
         "subscription_resumed","subscription_expired","subscription_paused",
         "subscription_unpaused":
        if kind!="subscriptions" {return {},400}
        if billing_id(attr["variant_id"])!=variant {return {},200}
        ev.subscription=billing_id(data["id"])
        ev.order=billing_id(attr["order_id"])
        ev.customer=billing_id(attr["customer_id"])
        if ev.subscription=="" || ev.order=="" || ev.customer=="" {return {},400}
        switch ev.name {
        case "subscription_expired": ev.status=.Expired
        case "subscription_cancelled","subscription_paused": ev.status=.Cancelled
        case:
            switch state {
            case "active","on_trial": ev.status=.Active
            case "cancelled","paused": ev.status=.Cancelled
            case "past_due": ev.status=.Past_Due
            case "expired","unpaid": ev.status=.Expired
            case: return {},400
            }
        }
    case: return {},200
    }
    org,_:=custom["org_id"].(string)
    ev.id=billing_id(meta["webhook_id"])
    if ev.id=="" {ev.id=billing_id(meta["event_id"])}
    if ev.id=="" {ev.id=fallback}
    updated,u:=billing_date(attr["updated_at"])
    ends,a:=billing_date(attr["ends_at"])
    renews,b:=billing_date(attr["renews_at"])
    if !u || updated=={} || !a || !b || !kai.hex_parse(org,ev.org[:]) ||
       ev.org=={} || len(ev.id)>256 {return {},400}
    ev.at=updated._nsec
    ev.period_end=time.to_unix_seconds(ends!={}?ends:renews)
    return ev,200
}

@(private)
billing_webhook :: proc(sv:^Server,signature:string,body:[]u8,now:i64) -> int {
    cfg:=sv.options.billing
    if cfg.webhook_secret=="" || cfg.pro_variant_id=="" {return 404}
    if len(body)==0 || len(body)>BILLING_BODY_MAX {return 400}
    mac,got:[32]u8
    hmac.sum(.SHA256,mac[:],body,transmute([]u8)cfg.webhook_secret)
    if !kai.hex_parse(signature,got[:]) || crypto.compare_constant_time(mac[:],got[:])!=1 {
        return 403
    }
    ev,status:=billing_parse(body,cfg.pro_variant_id,id_text(mac))
    if status!=200 || ev.status==.None {return status}
    sync.rw_mutex_shared_lock(&sv.fence)
    defer sync.rw_mutex_shared_unlock(&sv.fence)
    o:authority.Org
    _,e:=billing_reconcile_org(sv,&o,now,&ev)
    if e==.Missing {return 404}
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
