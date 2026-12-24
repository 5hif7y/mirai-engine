package online

import "core:mem"
import cnet "core:net"
import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/remote"
import wire "mirai:net"

LIVE_PUNCH :: "KAI8H"   // what one end sends the other's candidates, so its router lets the other's datagrams in
LIVE_PROBES :: 3        // datagrams to the echo, ECHO_EVERY apart, until it answers
ECHO_EVERY :: 150*time.Millisecond
ECHO_WAIT :: time.Second // past this with no answer, the network keeps UDP from the server

// A candidate as an address of net.
live_address :: proc(c:kai.Session_Candidate) -> wire.Address {
    if c.port==0 {return {}}
    endpoint:=cnet.Endpoint{address=transmute(cnet.IP6_Address)c.ip,port=int(c.port)}
    return wire.address_from_endpoint(endpoint)
}

// An address of net as a candidate; none for what is not IPv4 or IPv6.
live_candidate :: proc(address:wire.Address) -> (c:kai.Session_Candidate) {
    a:=address
    #partial switch a.kind {
    case .IP4:
        c.ip[10],c.ip[11]=0xff,0xff
        copy(c.ip[12:],a.ip[:4])
    case .IP6: c.ip=a.ip
    case: return
    }
    c.port=u16le(a.port)
    return
}

// The UDP of one end of a live session: the transport its net.Host runs on.
// The worker of that host reads it; the editor's thread sends through it.
Live_Udp :: struct {
    inner:wire.Transport,
    token:[kai.ECHO_TOKEN]u8, // of the echo asked now; under lock
    echoed:bool,              // the echo answered it; under lock
    relay:^Relay,             // under lock, absent on direct sessions
    relayed:Relay_Stats,      // under lock
    drained:sync.Cond,        // queued notices were handed to TCP
    lock:sync.Mutex,
}

live_transport :: proc(lu:^Live_Udp,inner:wire.Transport) -> wire.Transport {
    lu.inner=inner
    return {lu,live_send,live_receive,live_wait,live_wake}
}

@(private)
live_send :: proc(data:rawptr,batch:[]wire.Datagram) -> int {
    lu:=(^Live_Udp)(data)
    start,sent:=0,0
    for d,i in batch {
        if d.address.kind!=.Relay {continue}
        if i>start {sent+=lu.inner.send(lu.inner.data,batch[start:i])}
        if relay_send(lu,d) {sent+=1}
        start=i+1
    }
    if start<len(batch) {sent+=lu.inner.send(lu.inner.data,batch[start:])}
    return sent
}

// Takes the echo's answers and the punches of the other end out of what
// arrived: neither is a datagram of the session.
@(private)
live_receive :: proc(data:rawptr,batch:[]wire.Datagram) -> int {
    lu:=(^Live_Udp)(data)
    // A full relay queue must leave room for direct peers on every poll.
    first:=relay_receive(lu,batch[:(len(batch)+1)/2])
    n:=0
    if first<len(batch) {n=lu.inner.receive(lu.inner.data,batch[first:])}
    kept:=first
    for k in first..<first+n {
        d:=batch[k]
        if len(d.bytes)==len(LIVE_PUNCH) && string(d.bytes)==LIVE_PUNCH {continue}
        if len(d.bytes)==kai.ECHO_BYTES && string(d.bytes[:5])==kai.ECHO_REPLY {
            sync.mutex_lock(&lu.lock)
            if lu.token!={} && mem.compare(d.bytes[5:],lu.token[:])==0 {lu.echoed=true}
            sync.mutex_unlock(&lu.lock)
            continue
        }
        // What is kept keeps its own buffer: the slots of a batch are swapped, not copied.
        batch[k],batch[kept]=batch[kept],batch[k]
        kept+=1
    }
    return kept
}

@(private)
live_wait :: proc(data:rawptr,seconds:f64) {
    lu:=(^Live_Udp)(data)
    if lu.inner.wait!=nil {lu.inner.wait(lu.inner.data,seconds)}
}

@(private)
live_wake :: proc(data:rawptr) {
    lu:=(^Live_Udp)(data)
    if lu.inner.wake!=nil {lu.inner.wake(lu.inner.data)}
}

// The UDP address of the echo of the server l is connected to: the address
// and port of its TCP.
live_echo_address :: proc(l:^remote.Session) -> wire.Address {
    if l.c==nil {return {}}
    return wire.address_from_endpoint(l.c.remote)
}

// Sends the echo of server the token, at most LIVE_PROBES times, until it
// answers or ECHO_WAIT passes, or cancel is set: whether it answered. The
// worker of the session's net.Host reads the answer, so it must run.
live_probe :: proc(lu:^Live_Udp,server:wire.Address,token:[kai.ECHO_TOKEN]u8,cancel:^bool=nil) -> bool {
    if server.kind==.None {return false}
    sync.mutex_lock(&lu.lock)
    lu.token,lu.echoed=token,false
    sync.mutex_unlock(&lu.lock)
    probe:[kai.ECHO_BYTES]u8
    copy(probe[:],kai.ECHO_PROBE)
    t:=token
    copy(probe[5:],t[:])
    started:=time.tick_now()
    sent:=0
    for time.tick_since(started)<ECHO_WAIT && !(cancel!=nil && sync.atomic_load(cancel)) {
        if sent<LIVE_PROBES && time.tick_since(started)>=time.Duration(sent)*ECHO_EVERY {
            batch:=[1]wire.Datagram{{server,probe[:]}}
            live_send(lu,batch[:])
            sent+=1
        }
        sync.mutex_lock(&lu.lock)
        echoed:=lu.echoed
        sync.mutex_unlock(&lu.lock)
        if echoed {return true}
        time.sleep(5*time.Millisecond)
    }
    return false
}

// Sends each address a datagram that the other end's transport drops: what
// opens this end's router and firewall to what the other end sends from there.
live_punch :: proc(lu:^Live_Udp,addresses:[]wire.Address) {
    batch:[kai.SESSION_CANDIDATES]wire.Datagram
    n:=0
    for a in addresses {
        if a.kind==.None || n==len(batch) {continue}
        batch[n]={a,transmute([]u8)string(LIVE_PUNCH)}
        n+=1
    }
    if n>0 {live_send(lu,batch[:n])}
}
