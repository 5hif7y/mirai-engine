package kai

import "core:testing"

@(test)
match_ticket_scope_and_replay :: proc(t:^testing.T) {
    hub,host:=identity_make(),identity_make()
    lease:=Match_Lease{match_id={0=1},game_id={0=2},release_id={0=3},host_dh={0=4},
                       epoch=5,max_players=8,guests_allowed=1,joining_open=1}
    testing.expect_value(t,match_lease_sign(.Match_Announce,&lease,&host),Error.None)
    testing.expect_value(t,match_lease_verify(.Match_Renew,&lease),Error.Unauthorized)
    testing.expect_value(t,u64(lease.seq),u64(1))
    for i in 0..<3 {
        changed:=lease
        switch i {
        case 0: changed.seq+=1
        case 1: changed.current_players+=1
        case 2: changed.routes[0]={ip={0=1},port=7}
        }
        testing.expect_value(t,match_lease_verify(.Match_Announce,&changed),Error.Unauthorized)
    }
    ticket:=Match_Ticket{match_id=([16]u8)(lease.match_id),game_id=([16]u8)(lease.game_id),
                         release_id=([16]u8)(lease.release_id),ticket_id={0=1},
                         host_key=([32]u8)(host.key),epoch=5,guest_session_key={0=6},
                         expires_at=20,is_guest=1}
    testing.expect_value(t,match_ticket_sign(&ticket,&hub),Error.None)
    ledger:Ticket_Ledger
    guest:=Key(ticket.guest_session_key)
    testing.expect_value(t,match_ticket_verify(&ticket,hub.key,20),Error.Expired)
    ticket.epoch+=1
    testing.expect_value(t,match_ticket_verify(&ticket,hub.key,10),Error.Unauthorized)
    ticket.epoch-=1
    take :: proc(t:^Match_Ticket,k:Key,l:^Match_Lease,g:Key,u:^Ticket_Ledger) -> Error {
        return match_ticket_consume(t,k,10,l,g,u)
    }
    testing.expect_value(t,take(&ticket,hub.key,&lease,{},&ledger),Error.Unauthorized)
    lease.epoch+=1
    testing.expect_value(t,take(&ticket,hub.key,&lease,guest,&ledger),Error.Unauthorized)
    lease.epoch-=1
    testing.expect_value(t,take(&ticket,hub.key,&lease,guest,&ledger),Error.None)
    testing.expect_value(t,take(&ticket,hub.key,&lease,guest,&ledger),Error.Unauthorized)
    ticket.ticket_id={0=2}
    testing.expect_value(t,match_ticket_sign(&ticket,&hub),Error.None)
    testing.expect_value(t,take(&ticket,hub.key,&lease,guest,&ledger),Error.None)
}
