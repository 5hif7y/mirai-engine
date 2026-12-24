package service

import "core:testing"
import "mirai:kai/hub"

// A server with the services, and both of one lifetime.
@(private)
Rig :: struct {
    using v:Service,
    own:hub.Server,
}

// Starts it on loopback with its folder at <folder>/server (hub.rig_start).
@(private)
rig_start :: proc(t:^testing.T,x:^Rig,folder:string,options:=Options{},
                  core:=hub.Server_Options{cache_quota=hub.CACHE_QUOTA},loc:=#caller_location) -> bool {
    x.config=options
    o:=core
    o.extension=extension(&x.v)
    return hub.rig_start(t,&x.own,folder,o,loc)
}

@(private)
rig_stop :: proc(x:^Rig) {hub.server_stop(&x.own)}

@(private)
rig_name :: proc(x:^Rig) -> string {return hub.rig_name(&x.own)}

@(private)
rig_verify_text :: proc(folder:string) -> (problems:int,text:string) {
    v:Service
    return hub.verify_text(folder,extension(&v))
}

@(private)
rig_verify :: proc(folder:string) -> int {
    n,_:=rig_verify_text(folder)
    return n
}

@(private)
rig_verify_clean :: proc(t:^testing.T,folder:string,loc:=#caller_location) -> bool {
    v:Service
    return hub.verify_clean(t,folder,extension(&v),loc)
}
