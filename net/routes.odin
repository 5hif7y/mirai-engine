package mirai_net

// One manual, LAN, observed, IPv6 and both mapping methods leave two spare paths per round.
CANDIDATES :: 8
ROUTE_CAPACITY :: 2*CANDIDATES

Candidate_Source :: enum u8 {Manual,Lan,Mapped_Pcp,Mapped_Natpmp,Mapped_Ip4,Observed_Ip4,Global_Ip6}
Route_Candidate :: struct {address:Address,source:Candidate_Source}
Route_Diagnostics :: struct {
    collected,duplicates,invalid,truncated:int,
    overflow:int, // retained in the second batch
    ipv4,ipv6:int,
}
Route_Collector :: struct {
    addresses:[ROUTE_CAPACITY]Address,
    sources:[ROUTE_CAPACITY]Candidate_Source,
    diagnostics:Route_Diagnostics,
}

@(private)
route_normalize :: proc(a:Address) -> Address {
    // Sim_Network endpoint zero is a valid destination.
    if a.kind==.Memory {return address_memory(int(a.port))}
    if a.port==0 {return {}}
    ip:=a.ip
    normalized:Address
    #partial switch a.kind {
    case .IP4: normalized=address_ip4(ip[0],ip[1],ip[2],ip[3],int(a.port))
    case .IP6:
        normalized=address_unmap(ip,a.port)
        if ip[0]==0xfe && ip[1]&0xc0==0x80 || ip[0]==0xff {normalized.zone=a.zone}
    case .Relay:
        node,peer,_:=address_relay_node(a)
        if node.ip=={} || peer=={} {return {}}
        return a
    }
    if normalized.ip=={} {return {}}
    return normalized
}

// Add in preference order. Keep the first source for a repeated endpoint. Reserve a place in
// the first race for each family and source even when one filled both batches first.
route_add :: proc(r:^Route_Collector,c:Route_Candidate) -> bool {
    if r==nil {return false}
    d:=&r.diagnostics
    n:=d.collected
    a:=route_normalize(c.address)
    if n<0 || n>ROUTE_CAPACITY || c.source>max(Candidate_Source) || a.kind==.None {
        d.invalid+=1
        return false
    }
    for old in r.addresses[:n] {
        if old==a {d.duplicates+=1;return false}
    }
    at:=n
    if n>=CANDIDATES {
        sources:bit_set[Candidate_Source]
        families:bit_set[Address_Kind]
        spare,fallback:=-1,-1
        for old,i in r.addresses[:CANDIDATES] {
            source:=r.sources[i]
            ip:=old.kind==.IP4 || old.kind==.IP6
            if !ip || old.kind in families {
                fallback=i
                if source in sources {spare=i}
            }
            sources+={source}
            families+={old.kind}
        }
        new_family:=(a.kind==.IP4 || a.kind==.IP6) && a.kind not_in families
        if new_family && spare<0 {spare=fallback}
        if spare>=0 && (new_family || c.source not_in sources) {at=spare}
        if n==ROUTE_CAPACITY {
            d.truncated+=1
            if at==n {return false}
            n-=1
            if r.addresses[n].kind==.IP4 {d.ipv4-=1}
            if r.addresses[n].kind==.IP6 {d.ipv6-=1}
        }
        if at<CANDIDATES {
            for i:=n;i>CANDIDATES;i-=1 {
                r.addresses[i],r.sources[i]=r.addresses[i-1],r.sources[i-1]
            }
            r.addresses[CANDIDATES],r.sources[CANDIDATES]=r.addresses[at],r.sources[at]
        }
    }
    r.addresses[at],r.sources[at]=a,c.source
    if a.kind==.IP4 {d.ipv4+=1}
    if a.kind==.IP6 {d.ipv6+=1}
    d.collected=n+1
    d.overflow=max(0,d.collected-CANDIDATES)
    return true
}
