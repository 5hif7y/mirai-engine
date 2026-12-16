package hub

import "core:crypto"
import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"

@(private)
BILLING_LOGIN :: "/api/v1/billing/login"
@(private)
BILLING_CHECKOUT :: "/api/v1/billing/checkout"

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
        Choice :: struct {id,name:string,pro:bool}
        choices,me:=make([]Choice,len(ids),context.temp_allocator)
        if me!=nil {return 503}
        n:=0
        for id in ids {
            org,oe:=authority.org_read(sv.backing,id)
            if oe!=.None {return 503}
            if role,_:=authority.org_role(&org,key);role!=.Admin {continue}
            plan,pe:=billing_effective_plan(sv,&org,time.to_unix_seconds(current))
            if pe!=.None {return 503}
            choices[n]={id_text(id),org.name,plan==.Pro}
            n+=1
        }
        Login :: struct {ticket:string,orgs:[]Choice,sandbox:bool}
        return http_json(j,Login{id_text(ticket),choices[:n],sv.options.billing.sandbox})
    }
    ticket:[32]u8
    org:kai.Org_Id
    if len(body)!=96 || !kai.hex_parse(body[:64],ticket[:]) ||
       !kai.hex_parse(body[64:],org[:]) || org=={} {return 400}
    key:=billing_consume(h,ticket,now)
    if !billing_member(sv,key) {return 403}
    url,e:=billing_checkout_url(sv,key,org)
    if e==.Exists {return 409}
    if e==.Unauthorized || e==.Missing {return 403}
    if e!=.None {return 503}
    return http_json(j,struct {url:string}{url})
}
