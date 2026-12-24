package base

import "core:sys/windows"

// The bytes this user may still write to the volume of the folder at path;
// known is false when the system does not say.
disk_free :: proc(path:string) -> (bytes:i64,known:bool) {
    native,e:=file_path(path)
    if e!=nil {return 0,false}
    free:windows.ULARGE_INTEGER
    if !windows.GetDiskFreeSpaceExW(windows.utf8_to_wstring(native),&free,nil,nil) {return 0,false}
    return i64(min(u64(free),u64(max(i64)))),true
}
