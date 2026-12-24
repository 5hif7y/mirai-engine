#+build !windows
package base

import "core:strings"
import "core:sys/posix"

// The bytes this user may still write to the volume of the folder at path;
// known is false when the system does not say.
disk_free :: proc(path:string) -> (bytes:i64,known:bool) {
    v:posix.statvfs_t
    if posix.statvfs(strings.clone_to_cstring(path,context.temp_allocator),&v)!=.OK {return 0,false}
    free:=u128(v.f_bavail)*u128(v.f_frsize)
    return i64(min(free,u128(max(i64)))),true
}
