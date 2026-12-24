package x86

import "core:testing"

@(private="file")
unwind_test_accept :: proc(data:rawptr,u:^Unwind,start:u64) -> bool {return true}

// The caller of the byte at of code, whose start is on 16 bytes.
@(private="file")
unwind_test_at :: proc(t:^testing.T,code:[]u8,at:int,accept:Unwind_Returns_To=unwind_test_accept,data:rawptr=nil) -> (u:Unwind,ok:bool) {
    Block :: struct #align(16) {code:[256]u8}
    block:=new(Block,context.temp_allocator)
    for &b in block.code {b=0xCC}
    copy(block.code[16:],code)
    tables,error:=tables_make()
    if !testing.expect(t,error==nil) {return}
    defer tables_destroy(tables)
    w:=new(Unwinder,context.temp_allocator)
    lo:=u64(uintptr(&block.code[0]))
    w^={tables=tables,lo=lo,hi=lo+len(block.code),returns_to=accept,data=data}
    return unwind(w,lo+16+u64(at),1000)
}

// push rbx; push rdi; sub rsp,0x28; xor ebx,ebx; test; je; mov; add rsp,0x28; pop rdi; pop rbx; ret
@(private="file")
FRAMED :: [?]u8{0x53,0x57,0x48,0x83,0xEC,0x28,0x31,0xDB,0x85,0xC9,0x74,0x02,0x89,0xCB,0x48,0x83,0xC4,0x28,0x5F,0x5B,0xC3}

// At each instruction of a procedure, the depth of its stack and where it
// keeps the registers of its caller.
@(test)
the_way_out_says_the_caller_at_every_instruction :: proc(t:^testing.T) {
    code:=FRAMED
    Case :: struct {at:int,returns:i32,rbx,rdi:Unwind_Value}
    cases:=[]Case{
        {0,0,{.Register,3,0},{.Register,7,0}},
        {1,8,{.Slot,4,0},{.Register,7,0}},
        {2,16,{.Slot,4,8},{.Slot,4,0}},
        {6,56,{.Slot,4,48},{.Slot,4,40}},
        {12,56,{.Slot,4,48},{.Slot,4,40}},
        {18,16,{.Slot,4,8},{.Slot,4,0}},
        {20,0,{.Register,3,0},{.Register,7,0}},
    }
    for c in cases {
        u,ok:=unwind_test_at(t,code[:],c.at)
        testing.expectf(t,ok && u.returns==(Unwind_Value{.Register,4,c.returns}),"at %d: %v %v",c.at,ok,u.returns)
        testing.expectf(t,u.registers[3]==c.rbx && u.registers[7]==c.rdi,"at %d: rbx %v, rdi %v",c.at,u.registers[3],u.registers[7])
        testing.expect(t,u.registers[12]==(Unwind_Value{.Register,12,0}) && u.drops==0)
    }
}

// push rsi; sub rsp,0x20; mov rsi,rcx; test; je +5; call; ud2: no way out from
// the call, so its start says it.
@(test)
code_that_never_returns_is_followed_from_its_start :: proc(t:^testing.T) {
    code:=[]u8{0x56,0x48,0x83,0xEC,0x20,0x48,0x89,0xCE,0xE8,0,0,0,0,0x0F,0x0B}
    u,ok:=unwind_test_at(t,code,13)
    testing.expectf(t,ok && u.returns==(Unwind_Value{.Register,4,40}) && u.registers[6]==(Unwind_Value{.Slot,4,32}),"%v %v",ok,u)
}

// mov eax,0x2000; call; sub rsp,rax; ...; ud2: the frame of a large procedure, probed first.
@(test)
a_probed_frame_has_the_size_given_to_the_probe :: proc(t:^testing.T) {
    code:=[]u8{0xB8,0x00,0x20,0,0,0xE8,0,0,0,0,0x48,0x29,0xC4,0x90,0x0F,0x0B}
    u,ok:=unwind_test_at(t,code,14)
    testing.expectf(t,ok && u.returns==(Unwind_Value{.Register,4,0x2000}),"%v %v",ok,u.returns)
}

// push rbp; mov rbp,rsp; and rsp,-32; nop; mov rsp,rbp; pop rbp; ret: the depth of
// rsp is not known, the frame pointer has it.
@(test)
an_aligned_frame_goes_by_its_frame_pointer :: proc(t:^testing.T) {
    code:=[]u8{0x55,0x48,0x89,0xE5,0x48,0x83,0xE4,0xE0,0x90,0x48,0x89,0xEC,0x5D,0xC3}
    u,ok:=unwind_test_at(t,code,8)
    testing.expectf(t,ok && u.returns==(Unwind_Value{.Register,5,8}) && u.registers[5]==(Unwind_Value{.Slot,5,0}),"%v %v",ok,u)
}

// A tail call leaves the procedure; the jump of a switch, with its frame still up, does not say.
@(test)
an_indirect_jump_leaves_only_after_the_frame :: proc(t:^testing.T) {
    tail:=[]u8{0x90,0x48,0x83,0xC4,0x28,0x48,0xFF,0xE0} // nop; add rsp,0x28; jmp rax
    u,ok:=unwind_test_at(t,tail,0)
    testing.expectf(t,ok && u.returns==(Unwind_Value{.Register,4,0x28}),"%v %v",ok,u.returns)
    jump:=[]u8{0x90,0xFF,0xE0} // nop; jmp rax
    _,ok=unwind_test_at(t,jump,0)
    testing.expect(t,!ok,"a switch has no caller to tell")
}

// What returns_to refuses is never given, and code that ends or goes out of
// its range ends the walk.
@(test)
a_caller_that_is_refused_is_not_given :: proc(t:^testing.T) {
    code:=FRAMED
    refused:=0
    _,ok:=unwind_test_at(t,code[:],6,proc(data:rawptr,u:^Unwind,start:u64) -> bool {(^int)(data)^+=1;return false},&refused)
    testing.expectf(t,!ok && refused>0,"refused %d times",refused)
    endless:=[]u8{0xEB,0xFE} // jmp to itself
    _,ok=unwind_test_at(t,endless,0)
    testing.expect(t,!ok)
    away:=[]u8{0xE9,0,0,0,0x10} // jmp far out of the code
    _,ok=unwind_test_at(t,away,0)
    testing.expect(t,!ok)
}
