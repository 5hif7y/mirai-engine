#+build !windows
package main

import "core:os"
import "core:time"
import "mirai:std/subprocess"

// Ends a process and waits for it to be gone.
process_kill_pid :: proc(pid:int) -> bool {
    process,error:=os.process_open(pid)
    if error!=nil || os.process_kill(process)!=nil {return false}
    for _ in 0..<20 {
        if !subprocess.process_alive(pid) {return true}
        time.sleep(250*time.Millisecond)
    }
    return false
}

// Makes link, which must not exist, a link to the folder at target (an
// absolute path): a symbolic link, which removing link deletes alone.
session_folder_link :: proc(target,link:string) -> os.Error {
    return os.symlink(target,link)
}
