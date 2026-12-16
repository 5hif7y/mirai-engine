package hub

import "core:crypto"
import "core:crypto/hmac"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:third_party/sqlite"

@(private)
BILLING_LOGIN :: "/api/v1/billing/login"
@(private)
BILLING_CHECKOUT :: "/api/v1/billing/checkout"
@(private)
BILLING_CANCEL :: "/api/v1/billing/cancel"

@(private)
Web_Billing :: struct {
    started:i64, // Only proofs made since this listener started can be redeemed.
    slots:[512]struct {
        key:kai.Key,
        nonce:[16]u8,
        ticket:[32]u8,
        expires:i64,
    },
}

// Keep a spent nonce until the signed code expires, even after checkout or a failed request.
@(private)
billing_redeem :: proc(h:^Play_Http,key:kai.Key,nonce:[16]u8,stamp,now:i64) ->
    (ticket:[32]u8,status:int) {
    sync.mutex_lock(&h.lock)
    defer sync.mutex_unlock(&h.lock)
    free_slot:=-1
    for x,i in h.billing.slots {
        if x.expires<=now {free_slot=i;continue}
        if x.key==key && x.nonce==nonce {return {},403}
    }
    if free_slot<0 {return {},429}
    crypto.rand_bytes(ticket[:])
    if ticket=={} {return {},503}
    h.billing.slots[free_slot]={key,nonce,ticket,stamp+i64(kai.BILLING_CODE_TTL)}
    return ticket,200
}

@(private)
billing_consume :: proc(h:^Play_Http,ticket:[32]u8,now:i64) -> kai.Key {
    if ticket=={} {return {}}
    sync.mutex_lock(&h.lock)
    defer sync.mutex_unlock(&h.lock)
    for &x in h.billing.slots {
        if x.expires>now && x.ticket==ticket {
            x.ticket={}
            return x.key
        }
    }
    return {}
}

@(private)
billing_member :: proc(sv:^Server,key:kai.Key) -> bool {
    if key=={} {return false}
    user,revoked:=authority.resolve(sv.backing.accounts,key)
    return user!={} && !revoked
}

@(private)
Renewal :: struct {ref,state:string,period_end:i64}

@(private)
Billing_Choice :: struct {id,name:string,pro:bool,renewals:[]Renewal}

// Only signed webhook rows can select the remote subscription. Bind the selection to
// this login and snapshot so a stale confirmation cannot affect a replacement plan.
@(private)
billing_renewals :: proc(a:^Accounts,org:kai.Org_Id,ticket:[32]u8,now:i64,
                         selection:="",target:^string=nil) ->
    (result:[]Renewal,error:authority.Error) {
    ticket:=ticket
    sync.mutex_lock(&a.lock)
    defer sync.mutex_unlock(&a.lock)
    s:=sql_prepare(a.db,`SELECT subscription_id,status,period_end,last_event_at
        FROM org_subscriptions WHERE org_id=? ORDER BY subscription_id`,([16]u8)(org)) or_return
    defer sqlite.finalize(s)
    rows:=make([dynamic]Renewal,context.temp_allocator)
    for sql_row(s) or_return {
        id:=sql_text(s,0)
        end:=sqlite.column_int64(s,2)
        row:=Renewal{period_end=end}
        #partial switch kai.Billing_Status(sqlite.column_int64(s,1)) {
        case .Active: row.state="active"
        case .Past_Due: row.state="past_due"
        case .Cancelled:
            if end<=now {continue}
            row.state="cancelled"
        case: continue
        }
        if row.state!="cancelled" && billing_uuid(id) {
            msg:=fmt.tprintf("%s/%s/%d",id_text(org),id,sqlite.column_int64(s,3))
            mac:[32]u8
            hmac.sum(.SHA256,mac[:],transmute([]u8)msg,ticket[:])
            row.ref=id_text(mac)
            if target!=nil && row.ref==selection {
                value,me:=strings.clone(id,context.temp_allocator)
                if me!=nil {return nil,.Out_Of_Memory}
                target^=value
                break
            }
        }
        if target==nil {
            if _,me:=append(&rows,row);me!=nil {return nil,.Out_Of_Memory}
        }
    }
    return rows[:],.None
}

@(private)
billing_cancelled :: proc(obj:json.Object,subscription,product:string) -> bool {
    id,_:=obj["id"].(string)
    sku,_:=obj["product_id"].(string)
    scheduled,_:=obj["cancel_at_period_end"].(bool)
    return id==subscription && sku==product && scheduled
}

@(private)
billing_cancel :: proc(j:^Service_Job,key:kai.Key,org:kai.Org_Id,ticket:[32]u8,
                       selection:string,now:i64) -> int {
    sv:=j.sv
    o,e:=authority.org_read(sv.backing,org)
    if e!=.None {return 403}
    if role,_:=authority.org_role(&o,key);role!=.Admin {return 403}
    id:string
    _,re:=billing_renewals(&sv.accounts,org,ticket,now,selection,&id)
    if re!=.None {return 503}
    if id=="" {return 409}
    cfg:=sv.options.billing
    obj,pe:=billing_api(cfg,"PATCH",fmt.tprintf("subscriptions/%s",id),
                        `{"cancel_at_period_end":true}`)
    if pe!=.None || !billing_cancelled(obj,id,cfg.pro_product_id) {return 503}
    // The signed webhook remains the sole writer of subscription state.
    return http_json(j,struct {scheduled:bool}{true})
}

@(private)
billing_http :: proc(j:^Service_Job,q:Http_Request) -> int {
    sv:=j.sv
    if sv.options.billing.access_token=="" {return 503}
    sync.rw_mutex_shared_lock(&sv.fence)
    defer sync.rw_mutex_shared_unlock(&sv.fence)
    current:=time.now()
    now:=time.to_unix_nanoseconds(current)
    h:=&sv.http
    body:=string(q.body)
    if q.path==BILLING_LOGIN {
        key,stamp,nonce,valid:=kai.billing_proof(body,sv.identity.key,h.billing.started,now)
        if !valid || !billing_member(sv,key) {return 403}
        ticket,status:=billing_redeem(h,key,nonce,stamp,now)
        if status!=200 {return status}
        ids,e:=authority.orgs_list(sv.backing)
        if e!=.None {return 503}
        choices,me:=make([]Billing_Choice,len(ids),context.temp_allocator)
        if me!=nil {return 503}
        n:=0
        for id in ids {
            org,oe:=authority.org_read(sv.backing,id)
            if oe!=.None {return 503}
            if role,_:=authority.org_role(&org,key);role!=.Admin {continue}
            plan,pe:=billing_effective_plan(sv,&org,time.to_unix_seconds(current))
            if pe!=.None {return 503}
            rows,re:=billing_renewals(&sv.accounts,id,ticket,time.to_unix_seconds(current))
            if re!=.None {return 503}
            choices[n]={id_text(id),org.name,plan==.Pro,rows}
            n+=1
        }
        Login :: struct {ticket:string,orgs:[]Billing_Choice,sandbox:bool}
        return http_json(j,Login{id_text(ticket),choices[:n],sv.options.billing.sandbox})
    }
    ticket:[32]u8
    org:kai.Org_Id
    if len(body)!=(q.path==BILLING_CANCEL?160:96) || !kai.hex_parse(body[:64],ticket[:]) ||
       !kai.hex_parse(body[64:96],org[:]) || org=={} {return 400}
    key:=billing_consume(h,ticket,now)
    if !billing_member(sv,key) {return 403}
    if q.path==BILLING_CANCEL {
        return billing_cancel(j,key,org,ticket,body[96:],time.to_unix_seconds(current))
    }
    url,e:=billing_checkout_url(sv,key,org,q.embed_origin)
    if e==.Exists {return 409}
    if e==.Unauthorized || e==.Missing {return 403}
    if e!=.None {return 503}
    return http_json(j,struct {url:string}{url})
}
