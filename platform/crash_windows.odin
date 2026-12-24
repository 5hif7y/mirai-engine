#+build windows
#+private
package platform

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import win32 "core:sys/windows"
import "mirai:std/x86"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention="system")
foreign kernel32 {
    GetModuleHandleExW :: proc(flags:win32.DWORD,address:rawptr,module:^win32.HMODULE) -> win32.BOOL ---
}

MODULE_FROM_ADDRESS :: 0x4
MODULE_UNCHANGED_REFCOUNT :: 0x2

Crash_Sink :: win32.HANDLE

// Windows calls the unhandled exception filter only after walking the whole
// stack, and it cannot walk a procedure without unwind data: it ends the
// process there, with no report. The vectored exception handler runs before
// that walk and reports those faults; the filter, every other. It goes last
// of the vectored handlers: one that takes the exception has done so before.
_crash_handler_install :: proc() {
    win32.SetUnhandledExceptionFilter(crash_filter)
    win32.AddVectoredExceptionHandler(0,crash_vectored)
}

// Of the process, as its handlers are: the thread that writes a report, 0
// when none, and the fault of the last report.
@(private="file") crash_thread:win32.DWORD
@(private="file") crash_reported:struct {thread:win32.DWORD,at:rawptr,stack:u64}

CRASH_ARENA :: 4*1024*1024 // the opcodes of x86.tables_make
CRASH_WALK_MAX :: 1<<20    // frames: a stack of 8 MiB overflowed by a procedure that keeps nothing

// Pages asked of the system, not of the heap, which a crash may have broken;
// nor of the stack, which may be the one that overflowed.
Crash_Room :: struct {
    info:^win32.EXCEPTION_POINTERS,
    lo,hi:u64,     // the stack of the thread that faulted
    thread:win32.DWORD,
    vectored:bool, // only a fault Windows loses is reported
    ctx:Aligned_Context,
    code:Code_Unwinder,
    symbol_path:[SYMBOL_PATH_MAX]u8,
    arena:[CRASH_ARENA]u8,
}

// The unwinder by code of the room; nil when its tables do not fit.
crash_code :: proc(room:^Crash_Room) -> ^Code_Unwinder {
    if room.code.walk.tables!=nil {return &room.code}
    arena:mem.Arena
    mem.arena_init(&arena,room.arena[:])
    context.allocator=mem.arena_allocator(&arena)
    error:mem.Allocator_Error
    room.code.walk.tables,error=x86.tables_make()
    return &room.code if error==nil else nil
}

// A fault that ends the process unless something handles it, and not what
// programs raise as they run (a C++ exception, the name of a thread).
crash_is_fault :: proc "contextless" (code:win32.DWORD) -> bool {
    switch code {
    case 0x80000002,0x80000003,0xC0000005,0xC0000006,0xC000001D,0xC000008C,0xC0000094,0xC0000095,0xC0000096,0xC00000FD: return true
    }
    return false
}

// Whether Windows loses the stack of the fault before anything that may handle it.
crash_is_lost :: proc(room:^Crash_Room) -> bool {
    ctx:=&room.ctx.ctx
    ctx^=room.info.ContextRecord^
    lo,hi:=room.lo,room.hi
    code:^Code_Unwinder
    for i in 0..<CRASH_WALK_MAX {
        if ctx.Rip==0 && i>0 {return false}
        if code==nil {
            image:u64
            if RtlLookupFunctionEntry(ctx.Rip,&image,nil)==nil {code=crash_code(room)}
        }
        handler:rawptr
        switch stack_step(ctx,lo,hi,i==0,code,&handler) {
        case .End:  return ctx.Rsp>=lo && ctx.Rsp<hi
        case .Code: return true
        case .Leaf: if i>0 {return true}
        case .Data: if handler!=nil {return false}
        }
    }
    return false
}

crash_vectored :: proc "system" (info:^win32.EXCEPTION_POINTERS) -> win32.LONG {
    if crash_is_fault(info.ExceptionRecord.ExceptionCode) && crash_enter() {
        crash_take(info,true)
        crash_leave()
    }
    return win32.EXCEPTION_CONTINUE_SEARCH
}

crash_filter :: proc "system" (info:^win32.EXCEPTION_POINTERS) -> win32.LONG {
    if crash_enter() {
        // Windows may get here over what it took for return addresses: then the report is written.
        if crash_reported!={win32.GetCurrentThreadId(),info.ExceptionRecord.ExceptionAddress,info.ContextRecord.Rsp} {crash_take(info,false)}
        crash_leave()
    }
    return win32.EXCEPTION_EXECUTE_HANDLER
}

CRASH_OVERFLOW :: 0xC00000FD
CRASH_THREAD_STACK :: 256*1024
CRASH_THREAD_WAIT_MS :: 10_000 // a thread that faulted inside the loader never lets another start

// The report of a stack overflow is written by a thread of its own: what is
// left of the stack holds little more than this call.
crash_take :: #force_no_inline proc "contextless" (info:^win32.EXCEPTION_POINTERS,vectored:bool) {
    room:=(^Crash_Room)(win32.VirtualAlloc(nil,size_of(Crash_Room),win32.MEM_COMMIT|win32.MEM_RESERVE,win32.PAGE_READWRITE))
    if room==nil {
        if !vectored {crash_report_alone(info)}
        return
    }
    low,high:win32.ULONG_PTR
    GetCurrentThreadStackLimits(&low,&high)
    room.info,room.vectored,room.thread=info,vectored,win32.GetCurrentThreadId()
    room.lo,room.hi=u64(low),u64(high)
    if info.ExceptionRecord.ExceptionCode!=CRASH_OVERFLOW {
        crash_write(room)
        win32.VirtualFree(room,0,win32.MEM_RELEASE)
        return
    }
    // The room stays: past the wait, the thread may still write in it.
    if worker:=win32.CreateThread(nil,CRASH_THREAD_STACK,crash_write,room,0,nil);worker!=nil {win32.WaitForSingleObject(worker,CRASH_THREAD_WAIT_MS)}
}

crash_write :: #force_no_inline proc "system" (data:rawptr) -> win32.DWORD {
    context=runtime.default_context()
    intrinsics.atomic_store(&crash_thread,win32.GetCurrentThreadId())
    room:=(^Crash_Room)(data)
    if !room.vectored || crash_is_lost(room) {
        crash_reported={room.thread,room.info.ExceptionRecord.ExceptionAddress,room.info.ContextRecord.Rsp}
        crash_report(room.info,room,&room.ctx.ctx)
    }
    return 0
}

// Without memory for a room: only what the unwind data gives, and no names.
crash_report_alone :: #force_no_inline proc "contextless" (info:^win32.EXCEPTION_POINTERS) {
    context=runtime.default_context()
    ctx:Aligned_Context
    crash_report(info,nil,&ctx.ctx)
}

// One thread at a time reports: another that faults waits, so it does not end
// the process under the report. false: this thread faulted while it reported.
crash_enter :: proc "contextless" () -> bool {
    this:=win32.GetCurrentThreadId()
    for {
        owner,entered:=intrinsics.atomic_compare_exchange_strong(&crash_thread,0,this)
        if entered {return true}
        if owner==this {return false}
        win32.Sleep(1)
    }
}
crash_leave :: proc "contextless" () {intrinsics.atomic_store(&crash_thread,0)}

crash_flush :: proc "contextless" (o:^Crash_Out) {
    for sink in o.sinks[:o.count] {
        written:win32.DWORD
        win32.WriteFile(sink,&o.buffer[0],win32.DWORD(o.used),&written,nil)
    }
    o.used=0
}

crash_report :: proc(info:^win32.EXCEPTION_POINTERS,room:^Crash_Room,ctx:^win32.CONTEXT) {
    o:Crash_Out
    o.sinks[0]=win32.GetStdHandle(win32.STD_ERROR_HANDLE)
    o.count=1
    path:[512]u16
    if n:=win32.GetEnvironmentVariableW(win32.L(CRASH_REPORT_VARIABLE),&path[0],len(path));n>0 && int(n)<len(path) {
        file:=win32.CreateFileW(cstring16(&path[0]),win32.GENERIC_WRITE,win32.FILE_SHARE_READ,nil,win32.CREATE_ALWAYS,win32.FILE_ATTRIBUTE_NORMAL,nil)
        if file!=win32.INVALID_HANDLE_VALUE {
            o.sinks[1]=file
            o.count=2
        }
    }
    record:=info.ExceptionRecord
    crash_put(&o,"\nmirai: the process ended by ")
    code:=record.ExceptionCode
    switch code {
    case 0xC0000005:
        crash_put(&o,record.ExceptionInformation[0]!=nil?"an access violation writing ":"an access violation reading ")
        crash_hex(&o,u64(uintptr(record.ExceptionInformation[1])))
    case 0xC00000FD: crash_put(&o,"a stack overflow")
    case 0x80000003: crash_put(&o,"a trap: a failed assertion, its message above")
    case 0xC000008C: crash_put(&o,"a failed bounds check, its message above")
    case 0xC000001D: crash_put(&o,"an illegal instruction")
    case 0xC0000094: crash_put(&o,"an integer division by zero")
    case 0xC0000409: crash_put(&o,"a stack buffer overrun")
    case 0xC0000374: crash_put(&o,"a corrupted heap")
    case:
        crash_put(&o,"the exception ")
        crash_hex(&o,u64(code))
    }
    crash_put(&o,"\n")
    process:=win32.GetCurrentProcess()
    win32.SymSetOptions(win32.SYMOPT_LOAD_LINES|win32.SYMOPT_DEFERRED_LOADS)
    // The folders of the modules on the path, as the sampler has them: the PDBs
    // are beside the modules, not where they were linked.
    symbol_path:cstring
    if room!=nil {symbol_path=symbol_path_write(room.symbol_path[:])}
    symbols:=bool(win32.SymInitialize(process,symbol_path,true))
    ctx^=info.ContextRecord^
    lo,hi:u64
    if room!=nil {
        lo,hi=room.lo,room.hi
    } else {
        low,high:win32.ULONG_PTR
        GetCurrentThreadStackLimits(&low,&high)
        lo,hi=u64(low),u64(high)
    }
    unwinder:=crash_code(room) if room!=nil else nil
    for i in 0..<CRASH_FRAMES {
        crash_frame(&o,process,symbols,uintptr(ctx.Rip),i>0)
        if stack_step(ctx,lo,hi,i==0,unwinder)==.End || ctx.Rip==0 {break}
    }
    if symbols {win32.SymCleanup(process)}
    crash_events_report(&o)
    crash_flush(&o)
    if o.count>1 {win32.CloseHandle(o.sinks[1])}
}

// The events the process noted before the fault, when CRASH_EVENTS_VARIABLE names their file.
crash_events_report :: proc "contextless" (o:^Crash_Out) {
    path:[512]u16
    n:=win32.GetEnvironmentVariableW(win32.L(CRASH_EVENTS_VARIABLE),&path[0],len(path))
    if n==0 || int(n)>=len(path) {return}
    file:=win32.CreateFileW(cstring16(&path[0]),win32.GENERIC_READ,win32.FILE_SHARE_READ|win32.FILE_SHARE_WRITE|win32.FILE_SHARE_DELETE,nil,win32.OPEN_EXISTING,win32.FILE_ATTRIBUTE_NORMAL,nil)
    if file==win32.INVALID_HANDLE_VALUE {return}
    defer win32.CloseHandle(file)
    head:[CRASH_EVENTS_HEAD]u8
    read:win32.DWORD
    if !win32.ReadFile(file,&head[0],CRASH_EVENTS_HEAD,&read,nil) || read!=CRASH_EVENTS_HEAD {return}
    first,count:=crash_events_order(head[:])
    if count==0 {return}
    crash_put(o,"Events before the fault, the oldest first (seconds, kind, what):\n")
    line:[CRASH_EVENT_BYTES]u8
    for i in 0..<count {
        slot:=(first+i)%CRASH_EVENT_LINES
        at:=win32.LARGE_INTEGER(CRASH_EVENTS_HEAD+slot*CRASH_EVENT_BYTES)
        if !win32.SetFilePointerEx(file,at,nil,win32.FILE_BEGIN) {return}
        if !win32.ReadFile(file,&line[0],CRASH_EVENT_BYTES,&read,nil) || read!=CRASH_EVENT_BYTES {return}
        crash_events_line(o,line[:])
    }
}

// One frame: module and offset, and the procedure, file and line when the
// module has them. Without debug information dbghelp names the nearest
// export, which is another procedure: the name goes only with a line.
crash_frame :: proc "contextless" (o:^Crash_Out,process:win32.HANDLE,symbols:bool,address:uintptr,returned:bool) {
    // A return address is the instruction after the call.
    at:=returned?address-1:address
    crash_put(o,"    ")
    module:win32.HMODULE
    if GetModuleHandleExW(MODULE_FROM_ADDRESS|MODULE_UNCHANGED_REFCOUNT,rawptr(at),&module) {
        name:[260]u16
        n:=win32.GetModuleFileNameW(module,&name[0],len(name))
        crash_wide(o,crash_wide_base(name[:n]))
        crash_put(o,"+")
        crash_hex(o,u64(at-uintptr(module)))
    } else {
        crash_hex(o,u64(at))
    }
    if symbols {
        line:win32.IMAGEHLP_LINEW64
        line.SizeOfStruct=size_of(line)
        displacement:win32.DWORD
        if win32.SymGetLineFromAddrW64(process,win32.DWORD64(at),&displacement,&line) {
            data:[size_of(win32.SYMBOL_INFOW)+256*size_of(win32.WCHAR)]u8
            symbol:=cast(^win32.SYMBOL_INFOW)&data[0]
            symbol.SizeOfStruct=size_of(win32.SYMBOL_INFOW)
            symbol.MaxNameLen=255
            if win32.SymFromAddrW(process,win32.DWORD64(at),nil,symbol) {
                crash_put(o,"  ")
                crash_wide(o,([^]u16)(&symbol.Name[0])[:symbol.NameLen])
            }
            crash_put(o,"  ")
            file:=([^]u16)(line.FileName)
            length:=0
            for file[length]!=0 {length+=1}
            crash_wide(o,crash_wide_base(file[:length]))
            crash_put(o,":")
            crash_dec(o,u64(line.LineNumber))
        }
    }
    crash_put(o,"\n")
}

crash_wide_base :: proc "contextless" (text:[]u16) -> []u16 {
    at:=0
    for c,i in text {
        if c=='/' || c=='\\' {at=i+1}
    }
    return text[at:]
}

// Names and paths in ASCII; anything else as '?'.
crash_wide :: proc "contextless" (o:^Crash_Out,text:[]u16) {
    for c in text {
        b:=[1]u8{c<128?u8(c):'?'}
        crash_put(o,string(b[:]))
    }
}
