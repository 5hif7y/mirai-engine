package hub

import "core:crypto"
import "core:sync"
import "mirai:kai"
import "mirai:kai/authority"

// What a server open to anyone (--open) gives freely: one team to a device
// key and OPEN_PER_ADDRESS_DAY teams a day to one address, which of IPv6 is the
// /64 a line is given. The maker in the team document distinguishes those teams
// from operator-created ones.

OPEN_PER_ADDRESS_DAY :: 3
@(private) DAY_NS :: 24*3600*i64(1e9)

// A free team an address made.
@(private)
Open_Made :: struct {
    address:kai.Ip, // rate_ip
    at:i64,         // ns
}

@(private)
Open_Ledger :: struct {
    lock:sync.Mutex,         // held from open_begin to open_end: free teams are made one at a time
    made:[dynamic]Open_Made, // of the server's allocator, those of the last day
}

// Checks whether a Team_Create on an open server without the operator's secret
// is allowed among teams: empty why when allowed, else the refusal reason.
// Caller holds sv.open.lock.
@(private)
open_check :: proc(se:^Caller,teams:[]kai.Team_Id,now:i64) -> string {
    sv:=se.sv
    l:=&sv.open
    from:=rate_ip(kai.ip_of(se.c.remote.address))
    today:=0
    #reverse for x,i in l.made {
        if now-x.at>=DAY_NS {
            unordered_remove(&l.made,i)
        } else if x.address==from {
            today+=1
        }
    }
    if today>=OPEN_PER_ADDRESS_DAY {
        return "this address made as many free teams today as the server gives one: try again tomorrow, or ask who runs it for its operator's secret"
    }
    for team in teams {
        if o,e:=authority.team_read(sv.backing,team);e==.None && o.maker==se.key {
            return "this server gives one free team to a device, and this one has it: ask who runs the server for its operator's secret to make another"
        }
    }
    return ""
}

// Whether secret is the operator's.
@(private)
is_operator :: proc(sv:^Server,secret:[32]u8) -> bool {
    s:=secret
    return crypto.compare_constant_time(s[:],sv.operator[:])==1
}
