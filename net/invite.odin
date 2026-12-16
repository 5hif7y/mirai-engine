package mirai_net

import "core:crypto"
import "core:crypto/x25519"
import "core:encoding/base64"
import "core:encoding/endian"
import "core:hash"
import "core:mem"
import cnet "core:net"

// Unpadded Base64url record with version, LAN and public IPv4, IPv6, the host public
// key, the admission secret and CRC-16. Absent endpoints are all zeroes.
//
// Holding the code is what lets in: an Initiate opens only for the holder of
// s and only if its sender knew s and the secret, and nobody can try secrets
// against recorded traffic without s. Whoever learned s alone can only guess
// the 64 bits of the secret against the host, which drops wrong guesses at the
// rate of each address (secure.odin). Everything else stands at 128 bits:
// X25519, SHA-256, ChaCha20-Poly1305 and AEGIS-128L.

// The key of an invitation: s and the secret. It belongs to one share: the
// one who serves makes it (invite_key) when the share starts, keeps it in
// memory and gives it to its Host, and it ends with the share; it is never
// written down. A client holds what its code carries, without private.
Invite_Key :: struct {
    private:Key, // s: only the host that serves holds it
    public:Key,  // what the code carries
    secret:u64,  // never zero
}

Invitation :: struct {
    lan:Address,    // IPv4 on the host network
    public:Address, // where its router mapped its port; none without a mapping
    ipv6:Address,   // direct IPv6
    key:Invite_Key, // without private
}

// Why a text is not an invitation code.
Invite_Error :: enum u8 {
    None,
    Character,
    Length,
    Check,
    Version,
    Invalid,
}

INVITE_TEXT_BYTES :: (INVITE_RECORD_BYTES*8+5)/6

@(private) INVITE_VERSION :: 3
@(private) INVITE_IP6_AT :: 1+2*6
@(private) INVITE_KEY_AT :: INVITE_IP6_AT+18
@(private) INVITE_SECRET_AT :: INVITE_KEY_AT+KEY_BYTES
@(private) INVITE_CHECK_AT :: INVITE_SECRET_AT+8
@(private) INVITE_RECORD_BYTES :: INVITE_CHECK_AT+2

// A new key for a share. Not ok when the system gives no secure random bytes.
invite_key :: proc() -> (key:Invite_Key,ok:bool) {
    when !crypto.HAS_RAND_BYTES {return}
    private:Key
    defer crypto.zero_explicit(&private,KEY_BYTES)
    secret:u64
    crypto.rand_bytes(private[:])
    crypto.rand_bytes(mem.ptr_to_bytes(&secret))
    return invite_key_from(&private,secret),true
}

// The key of a share made from its private key and a secret; zero becomes one.
invite_key_from :: proc(private:^Key,secret:u64) -> (key:Invite_Key) {
    key.private=private^
    x25519.scalarmult_basepoint(key.public[:],key.private[:])
    key.secret=secret!=0?secret:1
    return
}

// Discover addresses only when creating or refreshing a code.
invite_make :: proc(key:Invite_Key,port:int,mapping:^Port_Mapping=nil,ipv6:=true) -> Invitation {
    if port<=0 || port>65535 {return {}}
    invitation:=Invitation{lan=address_lan(port),key={public=key.public,secret=key.secret}}
    if ipv6 {invitation.ipv6=address_global6(port)}
    if mapping!=nil {
        if status:=mapping_poll(mapping);status.phase==.Mapped && status.external.kind==.IP4 && status.external!=invitation.lan {invitation.public=status.external}
    }
    return invitation
}

// The parts of an invitation key that a client receives.
invite_key_valid :: proc(key:Invite_Key) -> bool {
    public:=key.public
    return key.secret!=0 && public[KEY_BYTES-1]&0x80==0 && key_usable(&public)
}

// Add an invitation after any manual destinations. The code carries the mapped endpoint
// independently of the protocol that obtained it.
invite_routes :: proc(r:^Route_Collector,invite:Invitation) {
    if invite.lan.kind!=.None {route_add(r,{invite.lan,.Lan})}
    if invite.public.kind!=.None {route_add(r,{invite.public,.Mapped_Ip4})}
    if invite.ipv6.kind!=.None {route_add(r,{invite.ipv6,.Global_Ip6})}
}

@(private)
invite_addresses_valid :: proc(invite:Invitation) -> bool {
    any_present:=false
    for a,i in ([3]Address{invite.lan,invite.public,invite.ipv6}) {
        if a.kind==.None {continue}
        if a.kind!=(i==2?Address_Kind.IP6:Address_Kind.IP4) ||
           a.zone!=0 || route_normalize(a)!=a {return false}
        any_present=true
    }
    return any_present
}

invite_encode :: proc(invitation:Invitation,allocator:=context.allocator) -> string {
    if !invite_addresses_valid(invitation) {return ""}
    record:[INVITE_RECORD_BYTES]u8
    record[0]=INVITE_VERSION
    at:=1
    for address,i in ([3]Address{invitation.lan,invitation.public,invitation.ipv6}) {
        size:=i==2?16:4
        if address.kind!=.None {
            ip:=address.ip
            copy(record[at:at+size],ip[:size])
            endian.unchecked_put_u16be(record[at+size:],address.port)
        }
        at+=size+2
    }
    if !invite_key_valid(invitation.key) {return ""}
    public:=invitation.key.public
    copy(record[INVITE_KEY_AT:INVITE_SECRET_AT],public[:])
    endian.unchecked_put_u64be(record[INVITE_SECRET_AT:INVITE_CHECK_AT],invitation.key.secret)
    check:=hash.crc16_ccitt_0x1021(record[:INVITE_CHECK_AT])
    endian.unchecked_put_u16be(record[INVITE_CHECK_AT:],check)
    code,err:=base64.encode(record[:],base64.ENC_URL_TABLE,allocator,{.No_Padding})
    return err==nil?code:""
}

// The invitation of a code, or why it is not one.
invite_decode :: proc(text:string) -> (invitation:Invitation,error:Invite_Error) {
    if len(text)>INVITE_TEXT_BYTES {return {},.Length}
    record:[INVITE_RECORD_BYTES]u8
    bytes,err:=base64.decode_into_buf(record[:],text,base64.DEC_URL_TABLE,{.Strict,.No_Padding})
    if len(text)!=INVITE_TEXT_BYTES {
        // A complete, shorter record from another version is not a copying error.
        n:=len(bytes)-2
        if err==nil && n>0 && bytes[0]!=INVITE_VERSION &&
           hash.crc16_ccitt_0x1021(bytes[:n])==endian.unchecked_get_u16be(bytes[n:]) {
            return {},.Version
        }
        return {},.Length
    }
    if err!=nil || len(bytes)!=len(record) {return {},.Character}
    check:=hash.crc16_ccitt_0x1021(record[:INVITE_CHECK_AT])
    if endian.unchecked_get_u16be(record[INVITE_CHECK_AT:])!=check {return {},.Check}
    if record[0]!=INVITE_VERSION {return {},.Version}
    at:=1
    for address,i in ([3]^Address{&invitation.lan,&invitation.public,&invitation.ipv6}) {
        size:=i==2?16:4
        copy(address.ip[:size],record[at:at+size])
        address.port=endian.unchecked_get_u16be(record[at+size:])
        at+=size+2
        if address.port==0 && address.ip=={} {continue}
        address.kind=i==2?.IP6:.IP4
    }
    if !invite_addresses_valid(invitation) {return {},.Invalid}
    key:=&invitation.key
    copy(key.public[:],record[INVITE_KEY_AT:INVITE_SECRET_AT])
    key.secret=endian.unchecked_get_u64be(record[INVITE_SECRET_AT:INVITE_CHECK_AT])
    if !invite_key_valid(key^) {return {},.Invalid}
    return invitation,.None
}

// What to tell whoever typed a text that is not an invitation code.
invite_error_text :: proc(error:Invite_Error) -> string {
    switch error {
    case .None:      return ""
    case .Character: return "an invitation uses unpadded Base64url. Copy the code exactly"
    case .Length:    return "the invitation length is wrong. Copy the whole code again"
    case .Check:     return "the invitation checksum failed. Copy the code again"
    case .Version:   return "the host and guest need the same version of Mirai"
    case .Invalid:   return "the invitation data is invalid. Ask the host for a new code"
    }
    return ""
}

// The IPv4 address of this machine on its network with a port: the one the
// system sends to the internet from, which a virtual adapter of a hypervisor,
// of WSL or of containers is not; without a route, of the first adapter that
// is up and has a gateway, else of the first that is up; never loopback nor
// link-local, unless there is nothing else.
address_lan :: proc(port:int) -> Address {
    if probe,error:=cnet.make_unbound_udp_socket(.IP4);error==nil {
        // Connecting a datagram socket sends nothing: it asks the routing table.
        connected:=socket_connect(cnet.Socket(probe),address_ip4(1,1,1,1,53))
        endpoint,endpoint_error:=cnet.bound_endpoint(probe)
        cnet.close(probe)
        if local:=address_from_endpoint(endpoint);connected && endpoint_error==nil && local.kind==.IP4 && address_lan_usable(local.ip[:4]) {
            local.port=u16(port)
            return local
        }
    }
    interfaces,error:=cnet.enumerate_interfaces(context.temp_allocator)
    if error==nil {
        for gateway_needed in ([2]bool{true,false}) {
            for interface in interfaces {
                if cnet.Link_States.Up not_in interface.link.state {continue}
                if gateway_needed && !interface_has_gateway(interface) {continue}
                for lease in interface.unicast {
                    if ip,is_ip4:=lease.address.(cnet.IP4_Address);is_ip4 && address_lan_usable(ip[:]) {
                        return address_ip4(ip[0],ip[1],ip[2],ip[3],port)
                    }
                }
            }
        }
    }
    return address_ip4(127,0,0,1,port)
}

@(private)
address_lan_usable :: proc "contextless" (ip:[]u8) -> bool {
    return ip[0]!=0 && ip[0]!=127 && !(ip[0]==169 && ip[1]==254)
}

@(private)
interface_has_gateway :: proc(interface:cnet.Network_Interface) -> bool {
    for gateway in interface.gateways {
        if ip,is_ip4:=gateway.(cnet.IP4_Address);is_ip4 && ip!=(cnet.IP4_Address{}) {return true}
    }
    return false
}
