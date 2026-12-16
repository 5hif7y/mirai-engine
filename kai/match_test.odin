package kai

import "core:testing"

@(test)
match_ticket_scope_and_replay :: proc(t:^testing.T) {
    hub,host:=identity_make(),identity_make()
    lease:=Match_Lease{match_id={0=1},game_id={0=2},release_id={0=3},host_dh={0=4},
                       epoch=5,max_players=8,guests_allowed=1,joining_open=1}
    testing.expect_value(t,match_lease_sign(.Match_Announce,&lease,&host),Error.None)
    testing.expect_value(t,match_lease_verify(.Match_Renew,&lease),Error.Unauthorized)
    expected :: "MIRAI_MATCH_ANNOUNCE_V1\n01000000000000000000000000000000\n"+
        "02000000000000000000000000000000\n03000000000000000000000000000000\n"+
        "0400000000000000000000000000000000000000000000000000000000000000\n5\n8\n1\n1"
    testing.expect_value(t,match_payload(.Match_Announce,&lease),expected)
    testing.expect_value(t,match_payload(.Match_Renew,&lease),
        "MIRAI_MATCH_RENEW_V1\n01000000000000000000000000000000\n5\n0\n1\n1")
    testing.expect_value(t,match_payload(.Match_Close,&lease),
        "MIRAI_MATCH_CLOSE_V1\n01000000000000000000000000000000\n5\n0")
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
