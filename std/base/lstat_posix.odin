#+build !windows
package base

import "core:os"

lstat :: proc(path:string,allocator:=context.allocator) -> (os.File_Info,os.Error) {
    return os.lstat(path,allocator)
}
