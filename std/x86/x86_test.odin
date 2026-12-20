package x86

import "core:testing"

// decode and format: encodings of the kinds the code of the engine is made
// of, each with its length and its text as LLVM writes it.
@(test)
it_decodes_what_llvm_names :: proc(t:^testing.T) {
    Case :: struct {bytes:[]u8,text:string}
    cases:=[]Case{
        {{0x48,0x83,0xEC,0x28},"sub rsp, 0x28"},
        {{0x48,0x89,0x5C,0x24,0x08},"mov qword ptr [rsp + 0x8], rbx"},
        {{0x48,0x8D,0x05,0x10,0x00,0x00,0x00},"lea rax, [rip + 0x10]"},
        {{0x41,0x8B,0x44,0x88,0xF0},"mov eax, dword ptr [r8 + 4*rcx - 0x10]"},
        {{0xE8,0x00,0x00,0x00,0x00},"call 0x1005"},
        {{0x74,0xFE},"je 0x1000"},
        {{0x0F,0x84,0x10,0x00,0x00,0x00},"je 0x1016"},
        {{0x48,0xB8,1,2,3,4,5,6,7,8},"movabs rax, 0x807060504030201"},
        {{0xC3},"ret"},
        {{0xF3,0x48,0xAB},"rep stosq qword ptr es:[rdi], rax"},
        {{0xF0,0x48,0x0F,0xB1,0x0A},"lock cmpxchg qword ptr [rdx], rcx"},
        {{0x66,0x0F,0x1F,0x44,0x00,0x00},"nop word ptr [rax + rax]"},
        {{0x0F,0x28,0xC1},"movaps xmm0, xmm1"},
        {{0xF3,0x0F,0x10,0x44,0x24,0x10},"movss xmm0, dword ptr [rsp + 0x10]"},
        {{0xC5,0xFA,0x58,0xC2},"vaddss xmm0, xmm0, xmm2"},
        {{0xC5,0xFC,0x28,0x01},"vmovaps ymm0, ymmword ptr [rcx]"},
        {{0xC4,0xE2,0x79,0xB8,0xC2},"vfmadd231ps xmm0, xmm0, xmm2"},
        {{0x66,0x0F,0x3A,0x16,0xC0,0x01},"pextrd eax, xmm0, 0x1"},
        {{0x0F,0xC2,0xC1,0x01},"cmpltps xmm0, xmm1"},
        {{0xF3,0x48,0x0F,0xB8,0xC1},"popcnt rax, rcx"},
        {{0xC4,0xE2,0xF3,0xF6,0xC2},"mulx rax, rcx, rdx"},
        {{0x40,0x88,0xF0},"mov al, sil"},
        {{0x88,0xF0},"mov al, dh"},
        {{0x65,0x48,0x8B,0x04,0x25,0x30,0x00,0x00,0x00},"mov rax, qword ptr gs:[0x30]"},
        {{0xD9,0x45,0x08},"fld dword ptr [rbp + 0x8]"},
        {{0xF3,0x0F,0x1E,0xFA},"endbr64"},
        {{0xC5,0xF8,0x77},"vzeroupper"},
        {{0xF3,0x0F,0xC7,0xF9},"rdpid rcx"},
        {{0x66,0x90},"xchg ax, ax"},
        {{0x0F,0x01,0xFA},"monitorx"},
    }
    for c in cases {
        instruction,ok:=decode(c.bytes,0x1000)
        testing.expectf(t,ok,"%x decodes",c.bytes)
        testing.expectf(t,instruction.length==len(c.bytes),"%x: %d bytes, not %d",c.bytes,instruction.length,len(c.bytes))
        text:=format_string(instruction)
        testing.expectf(t,text==c.text,"%x: %q, not %q",c.bytes,text,c.text)
    }
}

// What is cut short, or longer than an instruction can be, does not decode.
@(test)
it_refuses_what_ends_too_soon :: proc(t:^testing.T) {
    _,ok:=decode({0x48,0x8B},0)
    testing.expect(t,!ok,"a ModRM missing")
    _,ok=decode({0xE8,0x00,0x00},0)
    testing.expect(t,!ok,"a rel32 cut")
    long:[16]u8
    for &v in long {v=0x66}
    _,ok=decode(long[:],0)
    testing.expect(t,!ok,"sixteen prefixes")
    _,ok=decode({},0)
    testing.expect(t,!ok,"nothing")
}

// An opcode it has no name for still decodes to its length, so a sweep keeps
// to the boundaries of the code.
@(test)
an_unknown_opcode_keeps_its_length :: proc(t:^testing.T) {
    instruction,ok:=decode({0x0F,0x38,0xFF,0x44,0x24,0x08,0x90},0)
    testing.expect(t,ok)
    testing.expect_value(t,instruction.mnemonic,"(bad)")
    testing.expect_value(t,instruction.length,6)
}
