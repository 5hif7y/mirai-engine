#+build windows
package mirai_net

import cnet "core:net"

@(private)
portmap_gateway :: proc() -> Address {
    probe,error:=cnet.make_unbound_udp_socket(.IP4)
    if error!=nil {return {}}
    connected:=socket_connect(probe,address_ip4(1,1,1,1,5351))
    endpoint,endpoint_error:=cnet.bound_endpoint(probe)
    cnet.close(probe)
    if !connected || endpoint_error!=nil {return {}}
    local:=address_from_endpoint(endpoint)
    interfaces,interface_error:=cnet.enumerate_interfaces()
    if interface_error!=nil {return {}}
    defer cnet.destroy_interfaces(interfaces)
    for iface in interfaces {
        if .Up not_in iface.link.state {continue}
        selected:=false
        for lease in iface.unicast {
            if ip,ok:=lease.address.(cnet.IP4_Address);ok {
                selected=selected || (local.kind==.IP4 && ip[0]==local.ip[0] && ip[1]==local.ip[1] && ip[2]==local.ip[2] && ip[3]==local.ip[3])
            }
        }
        if !selected {continue}
        for gateway in iface.gateways {
            if ip,ok:=gateway.(cnet.IP4_Address);ok && ip!=(cnet.IP4_Address{}) {return address_ip4(ip[0],ip[1],ip[2],ip[3],5351)}
        }
    }
    return {}
}
