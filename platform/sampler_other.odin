#+build !windows
#+build !linux, !amd64
#+private
package platform

Sampler_Native :: struct {}

_sampler_start :: proc(s:^Sampler) -> bool {return false}
_sampler_stop :: proc(s:^Sampler) {}
_sampler_function :: proc(address:uintptr) -> (begin,end:uintptr,ok:bool) {return}
_sampler_symbols_open :: proc() -> bool {return false}
_sampler_symbols_close :: proc() {}
_sampler_symbol :: proc(address:uintptr,returned:bool,allocator:=context.temp_allocator) -> (symbol:Sampled_Symbol,ok:bool) {return}
