#+build windows
#+private
package platform

import win32 "core:sys/windows"
import "mirai:std/x86"

// One step up a stack: by the unwind data of the procedure, as Windows does,
// or by its code when it has none (std/x86/unwind.odin says why some lack it).

foreign import kernel32 "system:Kernel32.lib"

RUNTIME_FUNCTION :: struct {BeginAddress,EndAddress,UnwindData:u32}

IMAGE_SECTION_HEADER :: struct {
    Name:[8]u8,
    VirtualSize,VirtualAddress,SizeOfRawData,PointerToRawData,PointerToRelocations,PointerToLinenumbers:u32,
    NumberOfRelocations,NumberOfLinenumbers:u16,
    Characteristics:u32,
}
IMAGE_SCN_MEM_EXECUTE :: 0x20000000

@(default_calling_convention="system")
foreign kernel32 {
    RtlLookupFunctionEntry :: proc(ControlPc:u64,ImageBase:^u64,HistoryTable:rawptr) -> ^RUNTIME_FUNCTION ---
    RtlVirtualUnwind :: proc(HandlerType:u32,ImageBase:u64,ControlPc:u64,FunctionEntry:^RUNTIME_FUNCTION,ContextRecord:^win32.CONTEXT,HandlerData:^rawptr,EstablisherFrame:^u64,ContextPointers:rawptr) -> rawptr ---
    RtlCaptureContext :: proc(ContextRecord:^win32.CONTEXT) ---
    GetCurrentThreadStackLimits :: proc(low,high:^win32.ULONG_PTR) ---
    RtlPcToFileHeader :: proc(PcValue:rawptr,BaseOfImage:^rawptr) -> rawptr ---
}

UNW_FLAG_NHANDLER :: 0
UNW_FLAG_EHANDLER :: 1

CODE_UNWIND_STEPS :: 4000 // instructions read for one address at most: about a millisecond
CODE_UNWIND_CACHE :: 1024 // a power of two

// Finds callers by the code. Zero but for walk.tables it is ready; one thread uses it.
Code_Unwinder :: struct {
    walk:x86.Unwinder,
    ctx:^win32.CONTEXT, // of the step that runs, and the stack its slots are read from
    lo,hi:u64,
    // By address: the threads of a capture stop at the same ones over and over.
    cache:[CODE_UNWIND_CACHE]struct {at:u64,found:bool,unwind:x86.Unwind},
}

Stack_Step :: enum u8 {
    End,  // no caller found
    Data, // by the unwind data
    Leaf, // no unwind data and none needed: the return address was at Rsp
    Code, // by the code: Windows would have lost the stack here
}

// Moves ctx to the caller of the point it is at. The stack is [lo, hi), read
// where ctx.Rsp points: the live one or a copy. first: ctx is where a thread
// stopped, not a return address. code nil: only by unwind data. handler: what
// the procedure has to handle exceptions, when wanted.
stack_step :: proc(ctx:^win32.CONTEXT,lo,hi:u64,first:bool,code:^Code_Unwinder,handler:^rawptr=nil) -> Stack_Step {
    if (ctx.Rip==0 && !first) || ctx.Rsp<lo || ctx.Rsp+8>hi {return .End}
    image:u64
    if entry:=RtlLookupFunctionEntry(ctx.Rip,&image,nil);entry!=nil {
        // A frame pointer off the stack, which a wrong step below may leave, would be read through.
        if frame:=([^]u8)(uintptr(image+u64(entry.UnwindData)))[3]&15;frame!=0 && !first {
            r:=context_registers(ctx)
            if r[frame]^<lo || r[frame]^>=hi {return .End}
        }
        data:rawptr
        establisher:u64
        routine:=RtlVirtualUnwind(UNW_FLAG_NHANDLER if handler==nil else UNW_FLAG_EHANDLER,image,ctx.Rip,entry,ctx,&data,&establisher,nil)
        if handler!=nil {handler^=routine}
        return .Data
    }
    top:=(^u64)(uintptr(ctx.Rsp))^
    returns:=ctx.Rsp
    if code!=nil && code_step(ctx,lo,hi,code) {return .Leaf if ctx.Rsp==returns+8 else .Code}
    // Not even its code says: the thread may have jumped to what is not code, or be in a leaf.
    if !first || !return_address(top,0) {return .End}
    ctx.Rip=top
    ctx.Rsp+=8
    return .Leaf
}

// Moves ctx to its caller by the code alone.
code_step :: proc(ctx:^win32.CONTEXT,lo,hi:u64,code:^Code_Unwinder) -> bool {
    begin,end,found:=module_code(ctx.Rip)
    if !found {return false}
    u,ok:=code_unwind(code,ctx,lo,hi,begin,end)
    if ok {code_unwind_apply(code,&u)}
    return ok
}

@(private="file")
code_unwind :: proc(c:^Code_Unwinder,ctx:^win32.CONTEXT,lo,hi,begin,end:u64) -> (u:x86.Unwind,ok:bool) {
    c.ctx,c.lo,c.hi=(^win32.CONTEXT)(rawptr(ctx)),lo,hi
    kept:=&c.cache[(ctx.Rip*0x9E3779B97F4A7C15)>>54]
    if kept.at==ctx.Rip {
        if !kept.found {return}
        if code_unwind_returns(c,&kept.unwind,0) {return kept.unwind,true}
    }
    c.walk.lo,c.walk.hi=begin,end
    c.walk.returns_to,c.walk.data=code_unwind_returns,c
    u,ok=x86.unwind(&c.walk,ctx.Rip,CODE_UNWIND_STEPS)
    kept^={ctx.Rip,ok,u}
    return
}

@(private="file")
code_unwind_value :: proc(c:^Code_Unwinder,v:x86.Unwind_Value) -> (value:u64,ok:bool) {
    if v.kind==.Unknown {return}
    r:=context_registers(c.ctx)
    at:=r[v.register]^+u64(i64(v.offset))
    if v.kind==.Register {return at,true}
    if at<c.lo || at+8>c.hi {return}
    return (^u64)(uintptr(at))^,true
}

@(private="file")
code_unwind_returns :: proc(data:rawptr,u:^x86.Unwind,start:u64) -> bool {
    c:=(^Code_Unwinder)(data)
    at,ok:=code_unwind_value(c,{.Slot,u.returns.register,u.returns.offset})
    return ok && return_address(at,start)
}

// A register the code does not tell keeps the value it had.
@(private="file")
code_unwind_apply :: proc(c:^Code_Unwinder,u:^x86.Unwind) {
    r:=context_registers(c.ctx)
    rip,_:=code_unwind_value(c,{.Slot,u.returns.register,u.returns.offset})
    rsp,_:=code_unwind_value(c,u.returns)
    values:[16]u64
    for i in 0..<16 {
        values[i]=r[i]^
        if x86.UNWIND_KEPT&(1<<uint(i))==0 {continue}
        if v,ok:=code_unwind_value(c,u.registers[i]);ok {values[i]=v}
    }
    values[4]=rsp+8+u64(u.drops)
    for v,i in values {r[i]^=v}
    c.ctx.Rip=rip
}

// The integer registers as the processor numbers them.
@(private="file")
context_registers :: proc(c:^win32.CONTEXT) -> [16]^u64 {
    return {&c.Rax,&c.Rcx,&c.Rdx,&c.Rbx,&c.Rsp,&c.Rbp,&c.Rsi,&c.Rdi,&c.R8,&c.R9,&c.R10,&c.R11,&c.R12,&c.R13,&c.R14,&c.R15}
}

// The section of code of a loaded module that at is in.
module_code :: proc(at:u64) -> (begin,end:u64,ok:bool) {
    base:rawptr
    if RtlPcToFileHeader(rawptr(uintptr(at)),&base)==nil {return}
    image:=u64(uintptr(base))
    header:=image+u64((^u32)(uintptr(image+0x3C))^)
    sections:=header+24+u64((^u16)(uintptr(header+20))^)
    for i in 0..<u64((^u16)(uintptr(header+6))^) {
        s:=(^IMAGE_SECTION_HEADER)(uintptr(sections+i*size_of(IMAGE_SECTION_HEADER)))
        begin=image+u64(s.VirtualAddress)
        end=begin+u64(s.VirtualSize)
        if at>=begin && at<end {return begin,end,s.Characteristics&IMAGE_SCN_MEM_EXECUTE!=0}
    }
    return 0,0,false
}

// Whether at is code right after a call and, for a direct one when start is
// not 0, a call to start or to a jump, which may go there.
return_address :: proc(at,start:u64) -> bool {
    begin,_,ok:=module_code(at)
    if !ok || at-begin<7 {return false}
    c:=([^]u8)(uintptr(at-7))[:7]
    if c[2]==0xE8 {
        to:=at+u64(i64((^i32)(uintptr(at-4))^))
        if first,end,code:=module_code(to);code && to+2<=end && to>=first {
            if start==0 || to==start {return true}
            opcode:=([^]u8)(uintptr(to))
            if opcode[0]==0xE9 || (opcode[0]==0xFF && opcode[1]==0x25) {return true}
        }
    }
    // FF /2: a call through a register or memory, of 2 to 7 bytes.
    for length in 2..=7 {
        m:=c[7-length:]
        if m[0]!=0xFF || (m[1]>>3)&7!=2 {continue}
        mod,rm:=m[1]>>6,m[1]&7
        size:=2
        if mod!=3 {
            if rm==4 {
                if length<3 {continue}
                size+=1
                if mod==0 && m[2]&7==5 {size+=4}
            }
            if mod==0 && rm==5 {size+=4}
            if mod==1 {size+=1}
            if mod==2 {size+=4}
        }
        if size==length {return true}
    }
    return false
}
