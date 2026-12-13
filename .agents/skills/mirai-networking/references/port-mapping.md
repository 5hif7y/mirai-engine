# Automatic port opening

`net/portmap*.odin` obtains a candidate external endpoint for a UDP or TCP port the application
already has open (`Port_Protocol`: a game's or a session's UDP port, or a TCP port).
Order: PCP, then NAT-PMP; a public local IPv4 address is returned as `Direct`. There
is no external service, relay or document transport in this package.

## API and lifecycle

`Port_Mapping` stays at the address where it started until `mapping_close`.

1. `mapping_start` starts a thread; the application keeps its socket for as long as the mapping
   lasts. Optional `gateway` sets the router (tests use a local server). Otherwise the IPv4
   gateway is discovered with one implementation per system,
   and a UDP socket connected to it gives the local address of the route, without sending traffic
   to an Internet service.
2. `mapping_poll` copies `Port_Mapping_Status` under a mutex, without waiting for the network or
   allocating.
3. `mapping_stop` requests closing without waiting; the thread releases the mapping and publishes
   `Closed`.
4. `mapping_close` requests closing, waits for the thread and destroys its resources. Network work
   checks for cancellation often.

`Mapped` means **candidate endpoint**: the router granted a mapping, or the interface had a public
address. It does not prove that a guest can reach it: the application confirms the connection only
with its handshake and treats denials and timeouts as such. `lease_seconds` is the granted
duration, not a countdown. If the router returns another port or changes the endpoint when
renewing, it shows up in the next read.

## Protocols

- **PCP**: MAP v2 of UDP (protocol 17) or TCP (6) with a system nonce and IPv4 addresses mapped
  to IPv6. Only gateway responses that match version, opcode, nonce, protocol and internal port
  are accepted, with a positive lifetime and a non-null external port.
- **NAT-PMP**: public address and a UDP (opcode 1) or TCP (opcode 2) mapping; both responses
  must come from the gateway and declare success, and the external port may differ from the
  requested one. If the address is lost, the worker sends a deletion and reports `Unavailable`.
- Both protocols use bounded datagram buffers, renew halfway through a positive lease and retry
  before expiry. Expiry makes the candidate `Unavailable`. A zero lifetime requests release.

## Scope and limits

- Discovery and mapping are IPv4: the PCP codec reads an IPv6 external address, but does not
  discover an IPv6 gateway or its scopes.
- Private, loopback, link-local, multicast, CGNAT-shared and the usual reserved blocks are not
  announced as public.
- It does not traverse a second NAT or a CGNAT without router support, does not change the local
  firewall and neither identifies nor authenticates users: that belongs to the application and to
  `net.Host`.
- Loss of the datagram that releases a PCP or NAT-PMP mapping is covered by retries and by lease
  expiry. Immediate removal is not guaranteed.

## Verification

- `mirai test net <test...>` with the `port_mapping_*` tests of `net/portmap_test.odin`: PCP and
  NAT-PMP codecs of UDP and TCP mappings and the worker (renewal, release, fallback from PCP to
  NAT-PMP and refusal), with a local UDP gateway over real sockets.
- They do not prove that a specific home router, firewall or connection between networks allows
  entry: that needs a handshake between those networks.
