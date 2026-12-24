#+build windows
package base

import "core:net"
import win "core:sys/windows"

// Sets an option of a socket that takes a number, or a boolean as 0 or 1,
// with the system's own call: net.set_option reads those values from the
// wrong bytes (docs/ODIN_WORKAROUNDS.md, `base.socket_option`). Options that
// take a duration go through net.set_option.
socket_option :: proc(socket:net.Any_Socket,option:net.Socket_Option,value:int) -> bool {
    level:=option==.TCP_Nodelay?win.IPPROTO_TCP:win.SOL_SOCKET
    number:=i32(value)
    return win.setsockopt(win.SOCKET(net.any_socket_to_socket(socket)),level,i32(option),&number,size_of(number))==0
}

// The number an option of a socket holds, as the system gives it.
socket_option_read :: proc(socket:net.Any_Socket,option:net.Socket_Option) -> (value:int,ok:bool) {
    level:=option==.TCP_Nodelay?win.IPPROTO_TCP:win.SOL_SOCKET
    number:i32
    size:=i32(size_of(number))
    ok=win.getsockopt(win.SOCKET(net.any_socket_to_socket(socket)),level,i32(option),([^]win.c_char)(&number),&size)==0
    return int(number),ok
}

// Starts connecting a non-blocking socket to endpoint, IPv4 or IPv6: true
// while it connects or once it did (socket_connected tells which). A
// datagram socket only takes the route, sending nothing. zone is the scope id
// of a link-local or multicast IPv6 address, zero for any other.
socket_connect :: proc(socket:net.Any_Socket,endpoint:net.Endpoint,zone:=u32(0)) -> bool {
    s:=win.SOCKET(net.any_socket_to_socket(socket))
    result:i32
    switch ip in endpoint.address {
    case net.IP4_Address:
        native:=win.sockaddr_in{sin_family=u16(win.AF_INET),sin_port=u16be(endpoint.port),sin_addr=transmute(win.in_addr)ip}
        result=win.connect(s,(^win.SOCKADDR_STORAGE_LH)(&native),size_of(native))
    case net.IP6_Address:
        native:=win.sockaddr_in6{sin6_family=u16(win.AF_INET6),sin6_port=u16be(endpoint.port),sin6_scope_id=win.c_ulong(zone),sin6_addr=transmute(win.in6_addr)ip}
        result=win.connect(s,(^win.SOCKADDR_STORAGE_LH)(&native),size_of(native))
    case: return false
    }
    if result==0 {return true}
    error:=win.WSAGetLastError()
    return error==win.WSAEWOULDBLOCK || error==win.WSAEINPROGRESS
}

// Whether the connect socket_connect started ended, without waiting, and
// whether it succeeded.
socket_connected :: proc(socket:net.Any_Socket) -> (ready,ok:bool) {
    s:=win.SOCKET(net.any_socket_to_socket(socket))
    writable:=win.fd_set{fd_count=1,fd_array={0=s}}
    failed:=writable
    timeout:=win.timeval{}
    result:=win.select(0,nil,&writable,&failed,&timeout)
    if result==0 {return false,false}
    if result<0 {return true,false}
    error:i32
    size:=i32(size_of(error))
    if win.getsockopt(s,win.SOL_SOCKET,win.SO_ERROR,([^]win.c_char)(&error),&size)!=0 {return true,false}
    return true,error==0 && writable.fd_count!=0
}
