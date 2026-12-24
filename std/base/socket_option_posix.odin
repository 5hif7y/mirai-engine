#+build linux, darwin, freebsd, openbsd, netbsd
package base

import "core:net"
import "core:sys/posix"

// Sets an option of a socket that takes a number, or a boolean as 0 or 1,
// with the system's own call: net.set_option reads those values from the
// wrong bytes (docs/ODIN_WORKAROUNDS.md, `base.socket_option`). Options that
// take a duration go through net.set_option.
socket_option :: proc(socket:net.Any_Socket,option:net.Socket_Option,value:int) -> bool {
    level:=option==.TCP_Nodelay?i32(posix.IPPROTO_TCP):i32(posix.SOL_SOCKET)
    number:=i32(value)
    return posix.setsockopt(posix.FD(net.any_socket_to_socket(socket)),level,posix.Sock_Option(option),&number,size_of(number))==.OK
}

// The number an option of a socket holds, as the system gives it.
socket_option_read :: proc(socket:net.Any_Socket,option:net.Socket_Option) -> (value:int,ok:bool) {
    level:=option==.TCP_Nodelay?i32(posix.IPPROTO_TCP):i32(posix.SOL_SOCKET)
    number:i32
    size:=posix.socklen_t(size_of(number))
    ok=posix.getsockopt(posix.FD(net.any_socket_to_socket(socket)),level,posix.Sock_Option(option),&number,&size)==.OK
    return int(number),ok
}

// Starts connecting a non-blocking socket to endpoint, IPv4 or IPv6: true
// while it connects or once it did (socket_connected tells which). A
// datagram socket only takes the route, sending nothing. zone is the scope id
// of a link-local or multicast IPv6 address, zero for any other.
socket_connect :: proc(socket:net.Any_Socket,endpoint:net.Endpoint,zone:=u32(0)) -> bool {
    fd:=posix.FD(net.any_socket_to_socket(socket))
    result:posix.result
    switch ip in endpoint.address {
    case net.IP4_Address:
        native:=posix.sockaddr_in{sin_family=.INET,sin_port=u16be(endpoint.port),sin_addr=transmute(posix.in_addr)ip}
        when ODIN_OS!=.Linux {native.sin_len=u8(size_of(native))}
        result=posix.connect(fd,(^posix.sockaddr)(&native),posix.socklen_t(size_of(native)))
    case net.IP6_Address:
        native:=posix.sockaddr_in6{sin6_family=.INET6,sin6_port=u16be(endpoint.port),sin6_scope_id=zone,sin6_addr=transmute(posix.in6_addr)ip}
        when ODIN_OS!=.Linux {native.sin6_len=u8(size_of(native))}
        result=posix.connect(fd,(^posix.sockaddr)(&native),posix.socklen_t(size_of(native)))
    case: return false
    }
    return result==.OK || posix.errno()==.EINPROGRESS || posix.errno()==.EWOULDBLOCK
}

// Whether the connect socket_connect started ended, without waiting, and
// whether it succeeded.
socket_connected :: proc(socket:net.Any_Socket) -> (ready,ok:bool) {
    s:=posix.FD(net.any_socket_to_socket(socket))
    fd:=posix.pollfd{fd=s,events={.OUT}}
    result:=posix.poll(&fd,1,0)
    if result==0 {return false,false}
    if result<0 {return true,false}
    error:i32
    size:=posix.socklen_t(size_of(error))
    if posix.getsockopt(s,posix.SOL_SOCKET,.ERROR,&error,&size)!=.OK {return true,false}
    return true,error==0 && .OUT in fd.revents
}
