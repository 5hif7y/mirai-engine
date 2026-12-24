package x86

// How to get from a point of a procedure to its caller by reading its code,
// for a procedure without unwind data: Odin with -o:speed writes none on
// Windows for one LLVM finds nounwind, though it moves the stack.
//
// It follows the code from the point, only what each instruction does to the
// stack and the registers a call keeps, until it returns: there the stack
// pointer is at the return address. Code that never returns (it ends in a
// panic) is followed from the start of its procedure to the point instead.
// Every way to a point of a procedure leaves the stack as deep, so the first
// way found is enough. A caller is only given when returns_to takes it.

// What a register or 8 bytes of the stack hold, from the registers at the point.
Unwind_Kind :: enum u8 {
    Unknown,
    Register, // the value of register plus offset
    Slot,     // the 8 bytes at the value of register (rsp or rbp) plus offset
}
Unwind_Value :: struct {
    kind:Unwind_Kind,
    register:u8, // as the processor numbers them: 4 rsp, 5 rbp
    offset:i32,
}

Unwind :: struct {
    returns:Unwind_Value,       // Register: where the return address is
    drops:i32,                  // bytes past the return address that ret n takes too
    registers:[16]Unwind_Value, // the caller's, of UNWIND_KEPT but rsp, which is returns plus 8 plus drops
}

UNWIND_KEPT :: u16(1<<3|1<<4|1<<5|1<<6|1<<7|1<<12|1<<13|1<<14|1<<15) // what a call keeps, in Win64
UNWIND_PROCEDURE_MAX :: 256*1024 // bytes back from a point its start is looked for

// Whether a return address is where u says, by whoever can read the stack.
// start: of the procedure, 0 when not known.
Unwind_Returns_To :: #type proc(data:rawptr,u:^Unwind,start:u64) -> bool

Unwinder :: struct {
    tables:^Tables,
    lo,hi:u64, // the code around the point that can be read
    returns_to:Unwind_Returns_To,
    data:rawptr,
    steps:int, // instructions the last unwind read
    // Of the walk that runs
    limit:int,
    pending:[128]Unwind_State, // branches not taken yet
    count:int,
    visited:[4096]u64,
}

@(private)
Unwind_State :: struct {
    at:u64,
    registers:[16]Unwind_Value,
    probe:i32, // the constant moved to eax for __chkstk, which keeps it; 0 none
    left:bool, // the last instruction undid the frame: an indirect jump now is a tail call, not a switch
    stores:[24]struct {at,value:Unwind_Value},
    stored:int,
}

// The caller of at, reading limit instructions at most. ok false: its code does not say.
unwind :: proc(w:^Unwinder,at:u64,limit:int) -> (u:Unwind,ok:bool) {
    w.steps,w.limit=0,limit
    if at<w.lo || at>=w.hi {return}
    // Half for the way out: a long procedure leaves enough for its start.
    if unwind_walk(w,at,0,limit/2,&u) {return u,true}
    for start:=at&~15;start>=w.lo && start+8<=w.hi && at-start<UNWIND_PROCEDURE_MAX && w.steps<limit;start-=16 {
        if unwind_starts(([^]u8)(uintptr(start))[:8]) && unwind_walk(w,start,at,limit-w.steps,&u) {return u,true}
        if start<16 {break}
    }
    return {},false
}

// Whether code starts as a procedure with a frame does: a push, sub rsp, the
// size for __chkstk, or a register kept in the room the caller leaves.
@(private)
unwind_starts :: proc(c:[]u8) -> bool {
    switch c[0] {
    case 0x53,0x55,0x56,0x57: return true
    case 0x41: return c[1]>=0x54 && c[1]<=0x57
    case 0xB8: return c[5]==0xE8
    case 0x48,0x4C:
        if c[0]==0x48 && (c[1]==0x83 || c[1]==0x81) {return c[2]==0xEC}
        return c[1]==0x89 && c[2]&0xC7==0x44 && c[3]==0x24
    }
    return false
}

@(private)
unwind_visit :: proc(w:^Unwinder,at:u64) -> bool {
    i:=(at*0x9E3779B97F4A7C15)>>52
    for _ in 0..<32 {
        if w.visited[i]==at {return false}
        if w.visited[i]==0 {w.visited[i]=at;return true}
        i=(i+1)%len(w.visited)
    }
    return false
}

@(private)
unwind_stack :: proc(v:Unwind_Value) -> bool {return v.kind==.Register && (v.register==4 || v.register==5)}

@(private)
unwind_load :: proc(s:^Unwind_State,at:Unwind_Value) -> Unwind_Value {
    if !unwind_stack(at) {return {}}
    for e in s.stores[:s.stored] {if e.at==at {return e.value}}
    return {.Slot,at.register,at.offset}
}

@(private)
unwind_store :: proc(s:^Unwind_State,at,value:Unwind_Value) {
    if !unwind_stack(at) {return}
    for &e in s.stores[:s.stored] {if e.at==at {e.value=value;return}}
    if s.stored==len(s.stores) {return}
    s.stores[s.stored]={at,value}
    s.stored+=1
}

@(private)
unwind_moved :: proc(v:Unwind_Value,by:i64) -> Unwind_Value {
    offset:=i64(v.offset)+by
    if v.kind!=.Register || offset!=i64(i32(offset)) {return {}}
    return {.Register,v.register,i32(offset)}
}

@(private)
unwind_read :: proc(s:^Unwind_State,o:Operand) -> Unwind_Value {
    if o.kind!=.Register || o.register.kind!=.Gpr64 {return {}}
    return s.registers[o.register.index]
}

@(private)
unwind_address :: proc(s:^Unwind_State,m:Memory) -> Unwind_Value {
    if m.segment.kind!=.None || m.index.kind!=.None || m.address32 || m.base.kind!=.Gpr64 {return {}}
    return unwind_moved(s.registers[m.base.index],m.displacement)
}

// The procedure leaves with the state s.
@(private)
unwind_left :: proc(w:^Unwinder,s:^Unwind_State,drops:i32,out:^Unwind) -> bool {
    if !unwind_stack(s.registers[4]) {return false}
    out^={returns=s.registers[4],drops=drops,registers=s.registers}
    return w.returns_to(w.data,out,0)
}

// From the start of the procedure the walk got to the point with the state
// s, of the registers at the start: turned into the registers at the point.
@(private)
unwind_entered :: proc(w:^Unwinder,s:^Unwind_State,start:u64,out:^Unwind) -> bool {
    from:=-1
    for r in ([2]int{4,5}) {if s.registers[r].kind==.Register && s.registers[r].register==4 {from=r;break}}
    if from<0 {return false}
    back:=s.registers[from].offset
    out^={returns={.Register,u8(from),-back}}
    for &v,i in out.registers {
        if UNWIND_KEPT&(1<<uint(i))==0 || i==4 {continue}
        entry:=Unwind_Value{.Register,u8(i),0}
        if s.registers[i]==entry {v=entry}
        for e in s.stores[:s.stored] {
            if e.value==entry && e.at.register==4 {v={.Slot,u8(from),e.at.offset-back};break}
        }
    }
    return w.returns_to(w.data,out,start)
}

// Follows the code from start until it returns, or until it gets to point when that is not 0.
@(private)
unwind_walk :: proc(w:^Unwinder,start,point:u64,limit:int,out:^Unwind) -> bool {
    w.visited={}
    w.count=1
    w.pending[0]={at=start}
    for &v,i in w.pending[0].registers {v={.Register,u8(i),0}}
    last:=w.steps+limit
    for w.count>0 {
        w.count-=1
        s:=w.pending[w.count]
        for {
            if point!=0 && s.at==point {
                if unwind_entered(w,&s,start,out) {return true}
                break
            }
            if s.at<w.lo || s.at>=w.hi || !unwind_visit(w,s.at) {break}
            if w.steps>=last {return false}
            w.steps+=1
            i,ok:=decode(w.tables,([^]u8)(uintptr(s.at))[:min(w.hi-s.at,MAX_LENGTH)],s.at)
            if !ok {break}
            s.at+=u64(i.length)
            ends,leaves:=unwind_apply(&s,&i)
            if leaves && point==0 && unwind_left(w,&s,i32(i.operands[0].immediate) if i.mnemonic=="ret" else 0,out) {return true}
            if ends {break}
            if i.branch && i.operands[0].kind==.Relative && i.mnemonic!="jmp" && i.mnemonic!="call" && w.count<len(w.pending) {
                w.pending[w.count]=s
                w.pending[w.count].at=u64(i.operands[0].immediate)
                w.count+=1
            }
        }
    }
    return false
}

// What an instruction does to s, whose at is already past it. ends: the code
// does not go on from it; leaves: because the procedure returns, or jumps to another.
@(private)
unwind_apply :: proc(s:^Unwind_State,i:^Instruction) -> (ends,leaves:bool) {
    left:=s.left
    s.left=false
    a,b:=i.operands[0],i.operands[1]
    wide:=a.kind==.Register && a.register.kind==.Gpr64
    to:=int(a.register.index) if wide || (a.kind==.Register && a.register.kind==.Gpr32) else -1
    r:=&s.registers
    switch i.mnemonic {
    case "ret": return true,true
    case "ud2","ud1","int3","hlt","iretq","retf","(bad)": return true,false
    case "jmp":
        if a.kind!=.Relative {return true,left}
        s.at,s.left=u64(a.immediate),left
        return
    case "call":
        for &v,k in r {if UNWIND_KEPT&(1<<uint(k))==0 {v={}}}
        return
    case "vzeroupper","nop":
        s.left=left
        return
    case "cmp","test","bt": return
    case "push":
        v:=unwind_read(s,a)
        r[4]=unwind_moved(r[4],-8)
        unwind_store(s,r[4],v)
        return
    case "pop":
        v:=unwind_load(s,r[4])
        r[4]=unwind_moved(r[4],8)
        if to>=0 {r[to]=v}
        s.left=true
        return
    case "leave":
        r[4],r[5]=unwind_moved(r[5],8),unwind_load(s,r[5])
        s.left=true
        return
    case "mov":
        if a.kind==.Memory {
            if a.size==8 {unwind_store(s,unwind_address(s,a.memory),unwind_read(s,b))}
            return
        }
        if to>=0 {
            if to==0 {s.probe=i32(b.immediate) if b.kind==.Immediate else 0}
            r[to]={}
            if wide {r[to]=unwind_load(s,unwind_address(s,b.memory)) if b.kind==.Memory else unwind_read(s,b)}
            s.left=to==4
            return
        }
    case "lea":
        if to>=0 {
            r[to]=unwind_address(s,b.memory) if wide else {}
            if to==0 {s.probe=0}
            s.left=to==4
            return
        }
    case "add","sub":
        if wide && to==4 {
            by:=b.immediate
            if b.kind!=.Immediate {
                if i.mnemonic=="add" || b.register!=(Register{.Gpr64,0}) || s.probe<=0 {r[4]={};return}
                by=i64(s.probe)
            }
            r[4]=unwind_moved(r[4],by if i.mnemonic=="add" else -by)
            s.left=i.mnemonic=="add"
            return
        }
    case "cpuid":
        for k in 0..<4 {r[k]={}}
        s.probe=0
        return
    case "xchg","xadd":
        if b.kind==.Register && b.register.kind>=.Gpr8 && b.register.kind<=.Gpr64 {r[b.register.index]={}}
    }
    if i.branch {return}
    // Anything else: what it writes is not known.
    if i.prefix==.Rep || i.prefix==.Repne {r[1],r[6],r[7]={},{},{}}
    if a.kind==.Register && a.register.kind>=.Gpr8 && a.register.kind<=.Gpr64 {
        r[a.register.index]={}
        if a.register.index==0 {s.probe=0}
    }
    return
}
