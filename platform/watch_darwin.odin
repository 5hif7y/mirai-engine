#+build darwin
#+private
package platform

import "core:sys/kqueue"
import "core:sys/posix"

// A directory signals changes to its names, but only the file signals an in-place write.
// Keep the registrations of unchanged vnodes across walks, even when a folder moves.
Watch_Node :: struct {device:posix.dev_t,inode:posix.ino_t}
Watch_Registration :: struct {fd:posix.FD,seen:bool}
Dir_Notify :: struct {
    queue:kqueue.KQ,
    nodes:map[Watch_Node]Watch_Registration,
    limit:posix.FD,
    disabled,walked:bool,
    root:[WATCH_PATH_BYTES+1]u8,
    identity:Watch_Node,
}

dir_notify_close :: proc(n:^Dir_Notify) {
    _=posix.close(n.queue)
    for _,node in n.nodes {_=posix.close(node.fd)}
    clear(&n.nodes)
}

// Register before sampling the file. A write between the lookup and registration must
// either reach this pass through fstat or signal the next one.
dir_notify_add :: proc(n:^Dir_Notify,parent:posix.FD,path:cstring,info:^posix.stat_t) -> bool {
    id:=Watch_Node{info.st_dev,info.st_ino}
    if node,ok:=&n.nodes[id];ok {node.seen=true;return true}
    if len(n.nodes)>=cap(n.nodes)/2 {n.disabled=true;return false}
    O_EVTONLY :: posix.O_Flags{posix.O_Flag_Bits(15)}
    fd:=posix.openat(parent,path,O_EVTONLY+{.CLOEXEC,.NOFOLLOW})
    if fd<0 {return false}
    n.nodes[id]={fd,true}
    if fd>=n.limit {n.disabled=true;return false}
    change:=[]kqueue.KEvent{{
        ident=uintptr(fd),filter=.VNode,flags={.Add,.Clear},
        fflags={vnode={.Delete,.Write,.Extend,.Attrib,.Link,.Rename,.Revoke}},
    }}
    _,error:=kqueue.kevent(n.queue,change,nil,nil)
    return error==nil && posix.fstat(fd,info)==.OK && id==Watch_Node{info.st_dev,info.st_ino}
}

dir_notify_open :: proc(n:^Dir_Notify,path:string,recursive:bool) -> bool {
    if n.disabled {return false}
    limit:posix.rlimit
    if posix.getrlimit(.NOFILE,&limit)!=.OK {return false}
    n.limit=posix.FD(min(limit.rlim_cur/2,posix.rlim_t(max(i32))))
    queue,error:=kqueue.kqueue()
    if error!=nil {return false}
    n.queue=queue
    copy(n.root[:],path)
    root:=cstring(raw_data(n.root[:]))
    info:posix.stat_t
    if posix.fcntl(queue,.SETFD,posix.FD_CLOEXEC)<0 || posix.stat(root,&info)!=.OK ||
       !dir_notify_add(n,posix.AT_FDCWD,root,&info) {
        dir_notify_close(n)
        return false
    }
    n.identity={info.st_dev,info.st_ino}
    n.walked=true
    return true
}

// Even a broken link can acquire a target outside the tree, without a local event.
dir_notify_entry :: proc(w:^Watch_Slot,parent:posix.FD,name:cstring,kind:posix.D_Type,
                         info:^posix.stat_t,found:bool) {
    if kind==.DIR && !w.recursive {return}
    n:=&w.notify
    if kind!=.DIR && kind!=.REG {
        n.disabled=true
    } else if found && dir_notify_add(n,parent,name,info) {
        return
    }
    dir_notify_close(n)
    w.notified=false
}

dir_notify_take :: proc(n:^Dir_Notify) -> (changed,alive:bool) {
    // Renaming an ancestor or redirecting a root symlink can leave the old vnode intact.
    info:posix.stat_t
    if posix.stat(cstring(raw_data(n.root[:])),&info)!=.OK ||
       n.identity!=(Watch_Node{info.st_dev,info.st_ino}) {return true,false}
    if n.walked {
        for id,&node in n.nodes {
            if node.seen {node.seen=id==n.identity;continue}
            _=posix.close(node.fd)
            delete_key(&n.nodes,id)
        }
        n.walked=false
    }
    events:[32]kqueue.KEvent
    zero:posix.timespec
    // A burst needs one walk. Bound the drain even if writes never stop.
    for left:=len(n.nodes);left>0; {
        count,error:=kqueue.kevent(n.queue,nil,events[:],&zero)
        if error!=nil {return true,false}
        for event in events[:count] {
            if .Error in event.flags || .Revoke in event.fflags.vnode {return true,false}
        }
        if count>0 {n.walked=true}
        if int(count)<len(events) {break}
        left-=int(count)
    }
    return n.walked,true
}
