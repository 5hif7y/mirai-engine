package x86

import "core:strconv"
import "core:strings"
import "core:sync"

// The opcodes it knows, one per line, read once into entries the first time
// an instruction decodes:
//
//     <map> <opcode>[-<last>][/<reg>|/*][.m|.r][:<rm>] [np|66|f3|f2] <mnemonic> [<operands>] [+flag...]
//
// map: 1 (one byte), 0f, 38 (0F38) or 3a (0F3A). A range of opcodes takes the
// same entry, a register in its low bits (Z) or, with a mnemonic ending in cc,
// the sixteen conditions. /<reg> and :<rm> are the fields of the ModRM it
// needs, .m and .r its memory or register form; /* gives the eight values of
// reg the mnemonics of a list, a_ for none. The prefix is the mandatory one;
// none: any, and 66 sizes the operands. A mnemonic a|b picks by W (+w), a|b|c
// by the operand size 16|32|64 (+os), a|b by the address size 64|32 (+as).
//
// Operands, as Intel's opcode maps write them: the method, then the size.
//   E ModRM r/m, general register or memory   G ModRM reg, general register
//   M ModRM memory only                       R ModRM r/m, register only
//   V ModRM reg, vector    W r/m, vector or memory    U r/m, vector only
//   H VEX.vvvv, vector (dropped without VEX)  L the vector in imm8[7:4]
//   B VEX.vvvv, general register              P Q N: V W U of MMX
//   S segment, C control, D debug register in reg
//   I immediate   J relative   O memory at an absolute offset
//   Z general register in the opcode's low bits   X [rsi]   Y es:[rdi]
// sizes: b w d q, v by operand size, z v but 32 for 64, y 32 or 64 by W,
// x ps pd the vector length, dq 128, qq 256, ss 32 and sd 64 bits of a vector,
// s ss or sd by W, h f e a half, quarter or eighth of the vector length, p a
// far pointer, t 80 bits. a/b: a for the register form, b for memory. Lower
// case words are registers or the literal 1; rAX and eAX the accumulator by
// operand size.
//
// Flags: d64 64-bit operands unless 66, f64 always 64-bit, mmx MMX without
// 66 and SSE with it, v only with VEX (named as given), novex only without,
// str a string instruction rep applies to, h3 H only in the register form,
// cmp the predicate of the immediate named as LLVM does, branch.

@(private)
Flag :: enum u8 {D64,F64,W,Osize,Asize,Mmx,Vex_Only,No_Vex,String,Mod3_H,Compare,Branch}
@(private)
Flags :: bit_set[Flag;u16]

@(private)
Entry :: struct {
    mnemonic:string,
    vex_mnemonic:string, // with the v of VEX before each of its names
    operands:string,
    flags:Flags,
    reg,mod,rm,prefix:i8, // -1: any; mod 0 memory, 1 register; prefix 0 none, 1 66, 2 F3, 3 F2
}

@(private)
MAX_ENTRIES :: 1024
@(private)
entries:[MAX_ENTRIES]Entry
@(private)
entry_count:int
@(private)
Span :: struct {first,count:u16}
@(private)
spans:[4][256]Span // by map: 1, 0f, 38, 3a
@(private)
names:[16*1024]u8 // the v names and the conditions, made once
@(private)
names_used:int
@(private)
tables_once:sync.Once

@(private)
CONDITIONS :: [16]string{"o","no","b","ae","e","ne","be","a","s","ns","p","np","l","ge","le","g"}

@(private)
name_make :: proc(parts:..string) -> string {
    start:=names_used
    for part in parts {
        copy(names[names_used:],part)
        names_used+=len(part)
    }
    return string(names[start:names_used])
}

// v before each name of a|b|c.
@(private)
vex_name :: proc(mnemonic:string) -> string {
    start:=names_used
    rest:=mnemonic
    for name in strings.split_iterator(&rest,"|") {
        if names_used>start {name_make("|")}
        name_make("v",name)
    }
    return string(names[start:names_used])
}

@(private)
tables_read :: proc() {
    rest:=OPCODES
    order:[4][256][dynamic]Entry
    defer for &by_map in order {for &list in by_map {delete(list)}}
    for line in strings.split_lines_iterator(&rest) {
        trimmed:=strings.trim_space(line)
        if trimmed=="" || trimmed[0]=='#' {continue}
        fields:[8]string
        count:=0
        words:=trimmed
        for word in strings.fields_iterator(&words) {
            if count<len(fields) {fields[count]=word;count+=1}
        }
        space:=0
        switch fields[0] {
        case "1":  space=0
        case "0f": space=1
        case "38": space=2
        case "3a": space=3
        case: panic("x86: a map of the opcodes is 1, 0f, 38 or 3a")
        }
        e:=Entry{reg=-1,mod=-1,rm=-1,prefix=-1}
        code:=fields[1]
        list:=false
        if i:=strings.index_byte(code,':');i>=0 {e.rm=i8(code[i+1]-'0');code=code[:i]}
        if strings.has_suffix(code,".m") {e.mod=0;code=code[:len(code)-2]} else if strings.has_suffix(code,".r") {e.mod=1;code=code[:len(code)-2]}
        if i:=strings.index_byte(code,'/');i>=0 {
            if code[i+1]=='*' {list=true} else {e.reg=i8(code[i+1]-'0')}
            code=code[:i]
        }
        first,last:=code,code
        if i:=strings.index_byte(code,'-');i>=0 {first,last=code[:i],code[i+1:]}
        from,_:=strconv.parse_uint(first,16)
        to,_:=strconv.parse_uint(last,16)
        at:=2
        switch fields[at] {
        case "np": e.prefix=0;at+=1
        case "66": e.prefix=1;at+=1
        case "f3": e.prefix=2;at+=1
        case "f2": e.prefix=3;at+=1
        }
        mnemonic:=fields[at]
        at+=1
        if at<count && fields[at][0]!='+' {e.operands=fields[at];at+=1}
        for ;at<count;at+=1 {
            switch fields[at] {
            case "+d64":    e.flags+={.D64}
            case "+f64":    e.flags+={.F64}
            case "+w":      e.flags+={.W}
            case "+os":     e.flags+={.Osize}
            case "+as":     e.flags+={.Asize}
            case "+mmx":    e.flags+={.Mmx}
            case "+v":      e.flags+={.Vex_Only}
            case "+novex":  e.flags+={.No_Vex}
            case "+str":    e.flags+={.String}
            case "+h3":     e.flags+={.Mod3_H}
            case "+cmp":    e.flags+={.Compare}
            case "+branch": e.flags+={.Branch}
            case: panic("x86: an unknown flag of the opcodes")
            }
        }
        conditions:=CONDITIONS
        for opcode in from..=to {
            if list {
                names_of:=mnemonic
                reg:i8=0
                for name in strings.split_iterator(&names_of,",") {
                    if name!="_" {
                        one:=e
                        one.reg=reg
                        one.mnemonic=name
                        append(&order[space][opcode],one)
                    }
                    reg+=1
                }
                continue
            }
            one:=e
            one.mnemonic=mnemonic
            if strings.has_suffix(mnemonic,"cc") && to-from==15 {
                one.mnemonic=name_make(mnemonic[:len(mnemonic)-2],conditions[opcode-from])
            }
            append(&order[space][opcode],one)
        }
    }
    for &by_map,space in order {
        for list,opcode in by_map {
            spans[space][opcode]={u16(entry_count),u16(len(list))}
            for one in list {
                entries[entry_count]=one
                entries[entry_count].vex_mnemonic=one.mnemonic if .Vex_Only in one.flags else vex_name(one.mnemonic)
                entry_count+=1
            }
        }
    }
}

// The entry of opcode in space for the prefixes and the ModRM: of those that
// match, the one that names the most of them. Reads the ModRM when the
// entries of the opcode depend on it.
@(private)
lookup :: proc(d:^Decoder,space:Space,opcode:u8) -> (^Entry,bool) {
    sync.once_do(&tables_once,tables_read)
    index:int
    #partial switch space {
    case .One:      index=0
    case .Two:      index=1
    case .Three_38: index=2
    case .Three_3A: index=3
    case: return nil,false
    }
    span:=spans[index][opcode]
    if span.count==0 {return nil,false}
    list:=entries[span.first:][:span.count]
    for e in list {
        if e.reg>=0 || e.mod>=0 || e.rm>=0 || operands_need_modrm(e.operands) {
            modrm_read(d)
            if !d.ok {return nil,false}
            break
        }
    }
    best:^Entry
    best_score:=-1
    for &e in list {
        if e.reg>=0 && u8(e.reg)!=d.reg {continue}
        if e.mod>=0 && (e.mod==1)!=(d.mod==3) {continue}
        if e.rm>=0 && u8(e.rm)!=d.rm {continue}
        if .Vex_Only in e.flags && d.vex==0 {continue}
        if .No_Vex in e.flags && d.vex!=0 {continue}
        if e.prefix>=0 && u8(e.prefix)!=d.mandatory {
            // 66 sizes the operands of an instruction without a mandatory prefix.
            if !(e.prefix==0 && d.mandatory==1 && d.vex==0 && !operands_vector(e.operands)) {continue}
        }
        if .Mmx in e.flags && d.mandatory>1 {continue}
        if .Mmx in e.flags && d.vex!=0 && d.mandatory!=1 {continue}
        score:=int(e.reg>=0)+int(e.mod>=0)+int(e.rm>=0)+2*int(e.prefix>=0)
        if score>best_score {best,best_score=&e,score}
    }
    return best,best!=nil
}

@(private)
operands_need_modrm :: proc(operands:string) -> bool {
    rest:=operands
    for token in strings.split_iterator(&rest,",") {
        if len(token)==0 {continue}
        switch token[0] {
        case 'E','G','M','R','V','W','U','P','Q','N','S','C','D': return true
        }
    }
    return false
}

@(private)
operands_vector :: proc(operands:string) -> bool {
    rest:=operands
    for token in strings.split_iterator(&rest,",") {
        if len(token)==0 {continue}
        switch token[0] {
        case 'V','W','U','H','L','P','Q','N': return true
        }
    }
    return false
}

@(private)
OPCODES :: `
# The one-byte map.
1 00 add Eb,Gb
1 01 add Ev,Gv
1 02 add Gb,Eb
1 03 add Gv,Ev
1 04 add al,Ib
1 05 add rAX,Iz
1 08 or Eb,Gb
1 09 or Ev,Gv
1 0a or Gb,Eb
1 0b or Gv,Ev
1 0c or al,Ib
1 0d or rAX,Iz
1 10 adc Eb,Gb
1 11 adc Ev,Gv
1 12 adc Gb,Eb
1 13 adc Gv,Ev
1 14 adc al,Ib
1 15 adc rAX,Iz
1 18 sbb Eb,Gb
1 19 sbb Ev,Gv
1 1a sbb Gb,Eb
1 1b sbb Gv,Ev
1 1c sbb al,Ib
1 1d sbb rAX,Iz
1 20 and Eb,Gb
1 21 and Ev,Gv
1 22 and Gb,Eb
1 23 and Gv,Ev
1 24 and al,Ib
1 25 and rAX,Iz
1 28 sub Eb,Gb
1 29 sub Ev,Gv
1 2a sub Gb,Eb
1 2b sub Gv,Ev
1 2c sub al,Ib
1 2d sub rAX,Iz
1 30 xor Eb,Gb
1 31 xor Ev,Gv
1 32 xor Gb,Eb
1 33 xor Gv,Ev
1 34 xor al,Ib
1 35 xor rAX,Iz
1 38 cmp Eb,Gb
1 39 cmp Ev,Gv
1 3a cmp Gb,Eb
1 3b cmp Gv,Ev
1 3c cmp al,Ib
1 3d cmp rAX,Iz
1 50-57 push Zv +d64
1 58-5f pop Zv +d64
1 63 movsxd Gv,Ed
1 68 push Iz +d64
1 69 imul Gv,Ev,Iz
1 6a push Ib +d64
1 6b imul Gv,Ev,Ib
1 6c insb Yb,dx +str
1 6d insw|insd|insd Yz,dx +str +os
1 6e outsb dx,Xb +str
1 6f outsw|outsd|outsd dx,Xz +str +os
1 70-7f jcc Jb +f64 +branch
1 80/* add,or,adc,sbb,and,sub,xor,cmp Eb,Ib
1 81/* add,or,adc,sbb,and,sub,xor,cmp Ev,Iz
1 83/* add,or,adc,sbb,and,sub,xor,cmp Ev,Ib
1 84 test Eb,Gb
1 85 test Ev,Gv
1 86 xchg Eb,Gb
1 87 xchg Ev,Gv
1 88 mov Eb,Gb
1 89 mov Ev,Gv
1 8a mov Gb,Eb
1 8b mov Gv,Ev
1 8c mov Rv/Mw,Sw
1 8d lea Gv,M
1 8e mov Sw,Ew
1 8f/0 pop Ev +d64
1 90 nop
1 90 f3 pause
1 90 66 xchg ax,ax
1 91-97 xchg Zv,rAX
1 98 cbw|cwde|cdqe +os
1 99 cwd|cdq|cqo +os
1 9b wait
1 9c pushfw|pushfq|pushfq +d64 +os
1 9d popfw|popfq|popfq +d64 +os
1 9e sahf
1 9f lahf
1 a0 movabs al,Ob
1 a1 movabs rAX,Ov
1 a2 movabs Ob,al
1 a3 movabs Ov,rAX
1 a4 movsb Yb,Xb +str
1 a5 movsw|movsd|movsq Yv,Xv +str +os
1 a6 cmpsb Xb,Yb +str
1 a7 cmpsw|cmpsd|cmpsq Xv,Yv +str +os
1 a8 test al,Ib
1 a9 test rAX,Iz
1 aa stosb Yb,al +str
1 ab stosw|stosd|stosq Yv,rAX +str +os
1 ac lodsb al,Xb +str
1 ad lodsw|lodsd|lodsq rAX,Xv +str +os
1 ae scasb al,Yb +str
1 af scasw|scasd|scasq rAX,Yv +str +os
1 b0-b7 mov Zb,Ib
1 b8-bf mov|movabs Zv,Iv +w
1 c0/* rol,ror,rcl,rcr,shl,shr,shl,sar Eb,Ib
1 c1/* rol,ror,rcl,rcr,shl,shr,shl,sar Ev,Ib
1 c2 ret Iw +f64 +branch
1 c3 ret +f64 +branch
1 c6/0 mov Eb,Ib
1 c6/7.r:0 xabort Ib
1 c7/0 mov Ev,Iz
1 c7/7.r:0 xbegin Jz +branch
1 c8 enter Iw,Ib
1 c9 leave +d64
1 ca lret Iw +branch
1 cb lret +branch
1 cc int3
1 cd int Ib
1 cf iret|iretd|iretq +os +branch
1 d0/* rol,ror,rcl,rcr,shl,shr,shl,sar Eb,1
1 d1/* rol,ror,rcl,rcr,shl,shr,shl,sar Ev,1
1 d2/* rol,ror,rcl,rcr,shl,shr,shl,sar Eb,cl
1 d3/* rol,ror,rcl,rcr,shl,shr,shl,sar Ev,cl
1 d7 xlatb
1 e0 loopne Jb +f64 +branch
1 e1 loope Jb +f64 +branch
1 e2 loop Jb +f64 +branch
1 e3 jrcxz|jecxz Jb +f64 +as +branch
1 e4 in al,Ib
1 e5 in eAX,Ib
1 e6 out Ib,al
1 e7 out Ib,eAX
1 e8 call Jz +f64 +branch
1 e9 jmp Jz +f64 +branch
1 eb jmp Jb +f64 +branch
1 ec in al,dx
1 ed in eAX,dx
1 ee out dx,al
1 ef out dx,eAX
1 f1 int1
1 f4 hlt
1 f5 cmc
1 f6/0 test Eb,Ib
1 f6/1 test Eb,Ib
1 f6/* _,_,not,neg,mul,imul,div,idiv Eb
1 f7/0 test Ev,Iz
1 f7/1 test Ev,Iz
1 f7/* _,_,not,neg,mul,imul,div,idiv Ev
1 f8 clc
1 f9 stc
1 fa cli
1 fb sti
1 fc cld
1 fd std
1 fe/* inc,dec Eb
1 ff/0 inc Ev
1 ff/1 dec Ev
1 ff/2 call Ev +f64 +branch
1 ff/3 lcall Mp +branch
1 ff/4 jmp Ev +f64 +branch
1 ff/5 ljmp Mp +branch
1 ff/6 push Ev +d64

# The map 0F.
0f 00/* sldt,str,lldt,ltr,verr,verw Ew
0f 01/0.m sgdt M
0f 01/1.m sidt M
0f 01/2.m lgdt M
0f 01/3.m lidt M
0f 01/4 smsw Ew
0f 01/6 lmsw Ew
0f 01/7.m invlpg Mb
0f 01/0.r:1 vmcall
0f 01/0.r:2 vmlaunch
0f 01/0.r:3 vmresume
0f 01/0.r:4 vmxoff
0f 01/1.r:0 monitor
0f 01/1.r:1 mwait
0f 01/1.r:2 clac
0f 01/1.r:3 stac
0f 01/2.r:0 xgetbv
0f 01/2.r:1 xsetbv
0f 01/2.r:5 xend
0f 01/2.r:6 xtest
0f 01/7.r:0 swapgs
0f 01/7.r:1 rdtscp
0f 01/7.r:2 monitorx
0f 01/7.r:3 mwaitx
0f 02 lar Gv,Ew
0f 03 lsl Gv,Ew
0f 05 syscall
0f 06 clts
0f 07 sysret
0f 08 invd
0f 09 wbinvd
0f 0b ud2
0f 0d/* prefetch,prefetchw,prefetchwt1,prefetch,prefetch,prefetch,prefetch,prefetch Mb
0f 10 np movups Vps,Wps
0f 10 66 movupd Vpd,Wpd
0f 10 f3 movss Vdq,Hdq,Wss +h3
0f 10 f2 movsd Vdq,Hdq,Wsd +h3
0f 11 np movups Wps,Vps
0f 11 66 movupd Wpd,Vpd
0f 11 f3 movss Wss,Hdq,Vdq +h3
0f 11 f2 movsd Wsd,Hdq,Vdq +h3
0f 12.m np movlps Vdq,Hdq,Mq
0f 12.r np movhlps Vdq,Hdq,Udq
0f 12 66 movlpd Vdq,Hdq,Mq
0f 12 f3 movsldup Vx,Wx
0f 12 f2 movddup Vx,Wh
0f 13 np movlps Mq,Vdq
0f 13 66 movlpd Mq,Vdq
0f 14 np unpcklps Vx,Hx,Wx
0f 14 66 unpcklpd Vx,Hx,Wx
0f 15 np unpckhps Vx,Hx,Wx
0f 15 66 unpckhpd Vx,Hx,Wx
0f 16.m np movhps Vdq,Hdq,Mq
0f 16.r np movlhps Vdq,Hdq,Udq
0f 16 66 movhpd Vdq,Hdq,Mq
0f 16 f3 movshdup Vx,Wx
0f 17 np movhps Mq,Vdq
0f 17 66 movhpd Mq,Vdq
0f 18/*.m prefetchnta,prefetcht0,prefetcht1,prefetcht2,nop,nop,nop,nop Mb
0f 18.r nop Ev
0f 19-1f nop Ev
0f 1e/1.r f3 rdsspd|rdsspq Ry +w
0f 1e/7.r:2 f3 endbr64
0f 1e/7.r:3 f3 endbr32
0f 20 mov Rq,Cq
0f 21 mov Rq,Dq
0f 22 mov Cq,Rq
0f 23 mov Dq,Rq
0f 28 np movaps Vps,Wps
0f 28 66 movapd Vpd,Wpd
0f 29 np movaps Wps,Vps
0f 29 66 movapd Wpd,Vpd
0f 2a np cvtpi2ps Vdq,Qq
0f 2a 66 cvtpi2pd Vdq,Qq
0f 2a f3 cvtsi2ss Vdq,Hdq,Ey
0f 2a f2 cvtsi2sd Vdq,Hdq,Ey
0f 2b np movntps Mps,Vps
0f 2b 66 movntpd Mpd,Vpd
0f 2c np cvttps2pi Pq,Wsd
0f 2c 66 cvttpd2pi Pq,Wdq
0f 2c f3 cvttss2si Gy,Wss
0f 2c f2 cvttsd2si Gy,Wsd
0f 2d np cvtps2pi Pq,Wsd
0f 2d 66 cvtpd2pi Pq,Wdq
0f 2d f3 cvtss2si Gy,Wss
0f 2d f2 cvtsd2si Gy,Wsd
0f 2e np ucomiss Vdq,Wss
0f 2e 66 ucomisd Vdq,Wsd
0f 2f np comiss Vdq,Wss
0f 2f 66 comisd Vdq,Wsd
0f 30 wrmsr
0f 31 rdtsc
0f 32 rdmsr
0f 33 rdpmc
0f 34 sysenter
0f 35 sysexit
0f 37 getsec
0f 40-4f cmovcc Gv,Ev
0f 50 np movmskps Gy,Ux
0f 50 66 movmskpd Gy,Ux
0f 51 np sqrtps Vps,Wps
0f 51 66 sqrtpd Vpd,Wpd
0f 51 f3 sqrtss Vdq,Hdq,Wss
0f 51 f2 sqrtsd Vdq,Hdq,Wsd
0f 52 np rsqrtps Vps,Wps
0f 52 f3 rsqrtss Vdq,Hdq,Wss
0f 53 np rcpps Vps,Wps
0f 53 f3 rcpss Vdq,Hdq,Wss
0f 54 np andps Vps,Hps,Wps
0f 54 66 andpd Vpd,Hpd,Wpd
0f 55 np andnps Vps,Hps,Wps
0f 55 66 andnpd Vpd,Hpd,Wpd
0f 56 np orps Vps,Hps,Wps
0f 56 66 orpd Vpd,Hpd,Wpd
0f 57 np xorps Vps,Hps,Wps
0f 57 66 xorpd Vpd,Hpd,Wpd
0f 58 np addps Vps,Hps,Wps
0f 58 66 addpd Vpd,Hpd,Wpd
0f 58 f3 addss Vdq,Hdq,Wss
0f 58 f2 addsd Vdq,Hdq,Wsd
0f 59 np mulps Vps,Hps,Wps
0f 59 66 mulpd Vpd,Hpd,Wpd
0f 59 f3 mulss Vdq,Hdq,Wss
0f 59 f2 mulsd Vdq,Hdq,Wsd
0f 5a np cvtps2pd Vx,Wh
0f 5a 66 cvtpd2ps Vdq,Wpd
0f 5a f3 cvtss2sd Vdq,Hdq,Wss
0f 5a f2 cvtsd2ss Vdq,Hdq,Wsd
0f 5b np cvtdq2ps Vps,Wx
0f 5b 66 cvtps2dq Vx,Wps
0f 5b f3 cvttps2dq Vx,Wps
0f 5c np subps Vps,Hps,Wps
0f 5c 66 subpd Vpd,Hpd,Wpd
0f 5c f3 subss Vdq,Hdq,Wss
0f 5c f2 subsd Vdq,Hdq,Wsd
0f 5d np minps Vps,Hps,Wps
0f 5d 66 minpd Vpd,Hpd,Wpd
0f 5d f3 minss Vdq,Hdq,Wss
0f 5d f2 minsd Vdq,Hdq,Wsd
0f 5e np divps Vps,Hps,Wps
0f 5e 66 divpd Vpd,Hpd,Wpd
0f 5e f3 divss Vdq,Hdq,Wss
0f 5e f2 divsd Vdq,Hdq,Wsd
0f 5f np maxps Vps,Hps,Wps
0f 5f 66 maxpd Vpd,Hpd,Wpd
0f 5f f3 maxss Vdq,Hdq,Wss
0f 5f f2 maxsd Vdq,Hdq,Wsd
0f 60 punpcklbw Vx,Hx,Wx +mmx
0f 61 punpcklwd Vx,Hx,Wx +mmx
0f 62 punpckldq Vx,Hx,Wx +mmx
0f 63 packsswb Vx,Hx,Wx +mmx
0f 64 pcmpgtb Vx,Hx,Wx +mmx
0f 65 pcmpgtw Vx,Hx,Wx +mmx
0f 66 pcmpgtd Vx,Hx,Wx +mmx
0f 67 packuswb Vx,Hx,Wx +mmx
0f 68 punpckhbw Vx,Hx,Wx +mmx
0f 69 punpckhwd Vx,Hx,Wx +mmx
0f 6a punpckhdq Vx,Hx,Wx +mmx
0f 6b packssdw Vx,Hx,Wx +mmx
0f 6c 66 punpcklqdq Vx,Hx,Wx
0f 6d 66 punpckhqdq Vx,Hx,Wx
0f 6e np movd|movq Pq,Ey +w
0f 6e 66 movd|movq Vdq,Ey +w
0f 6f np movq Pq,Qq
0f 6f 66 movdqa Vx,Wx
0f 6f f3 movdqu Vx,Wx
0f 70 np pshufw Pq,Qq,Ib
0f 70 66 pshufd Vx,Wx,Ib
0f 70 f3 pshufhw Vx,Wx,Ib
0f 70 f2 pshuflw Vx,Wx,Ib
0f 71/2.r psrlw Hx,Ux,Ib +mmx
0f 71/4.r psraw Hx,Ux,Ib +mmx
0f 71/6.r psllw Hx,Ux,Ib +mmx
0f 72/2.r psrld Hx,Ux,Ib +mmx
0f 72/4.r psrad Hx,Ux,Ib +mmx
0f 72/6.r pslld Hx,Ux,Ib +mmx
0f 73/2.r psrlq Hx,Ux,Ib +mmx
0f 73/3.r 66 psrldq Hx,Ux,Ib
0f 73/6.r psllq Hx,Ux,Ib +mmx
0f 73/7.r 66 pslldq Hx,Ux,Ib
0f 74 pcmpeqb Vx,Hx,Wx +mmx
0f 75 pcmpeqw Vx,Hx,Wx +mmx
0f 76 pcmpeqd Vx,Hx,Wx +mmx
0f 77 np emms
0f 78 np vmread Eq,Gq
0f 79 np vmwrite Gq,Eq
0f 7c 66 haddpd Vpd,Hpd,Wpd
0f 7c f2 haddps Vps,Hps,Wps
0f 7d 66 hsubpd Vpd,Hpd,Wpd
0f 7d f2 hsubps Vps,Hps,Wps
0f 7e np movd|movq Ey,Pq +w
0f 7e 66 movd|movq Ey,Vdq +w
0f 7e f3 movq Vdq,Wsd
0f 7f np movq Qq,Pq
0f 7f 66 movdqa Wx,Vx
0f 7f f3 movdqu Wx,Vx
0f 80-8f jcc Jz +f64 +branch
0f 90-9f setcc Eb
0f a0 push fs +d64
0f a1 pop fs +d64
0f a2 cpuid
0f a3 bt Ev,Gv
0f a4 shld Ev,Gv,Ib
0f a5 shld Ev,Gv,cl
0f a8 push gs +d64
0f a9 pop gs +d64
0f aa rsm
0f ab bts Ev,Gv
0f ac shrd Ev,Gv,Ib
0f ad shrd Ev,Gv,cl
0f ae/*.m fxsave,fxrstor,_,_,xsave,xrstor,xsaveopt,clflush M
0f ae/2.m ldmxcsr Md
0f ae/3.m stmxcsr Md
0f ae/6.m 66 clwb M
0f ae/7.m 66 clflushopt M
0f ae/5.r lfence
0f ae/6.r mfence
0f ae/7.r sfence
0f ae/0.r f3 rdfsbase Ry
0f ae/1.r f3 rdgsbase Ry
0f ae/2.r f3 wrfsbase Ry
0f ae/3.r f3 wrgsbase Ry
0f af imul Gv,Ev
0f b0 cmpxchg Eb,Gb
0f b1 cmpxchg Ev,Gv
0f b2 lss Gv,Mp
0f b3 btr Ev,Gv
0f b4 lfs Gv,Mp
0f b5 lgs Gv,Mp
0f b6 movzx Gv,Eb
0f b7 movzx Gv,Ew
0f b8 f3 popcnt Gv,Ev
0f b9 ud1 Gv,Ev
0f ba/4 bt Ev,Ib
0f ba/5 bts Ev,Ib
0f ba/6 btr Ev,Ib
0f ba/7 btc Ev,Ib
0f bb btc Ev,Gv
0f bc bsf Gv,Ev
0f bc f3 tzcnt Gv,Ev
0f bd bsr Gv,Ev
0f bd f3 lzcnt Gv,Ev
0f be movsx Gv,Eb
0f bf movsx Gv,Ew
0f c0 xadd Eb,Gb
0f c1 xadd Ev,Gv
0f c2 np cmpps Vps,Hps,Wps,Ib +cmp
0f c2 66 cmppd Vpd,Hpd,Wpd,Ib +cmp
0f c2 f3 cmpss Vdq,Hdq,Wss,Ib +cmp
0f c2 f2 cmpsd Vdq,Hdq,Wsd,Ib +cmp
0f c3 np movnti My,Gy
0f c4 np pinsrw Pq,Ry/Mw,Ib
0f c4 66 pinsrw Vdq,Hdq,Ry/Mw,Ib
0f c5 np pextrw Gd,Nq,Ib
0f c5 66 pextrw Gd,Udq,Ib
0f c6 np shufps Vps,Hps,Wps,Ib
0f c6 66 shufpd Vpd,Hpd,Wpd,Ib
0f c7/1.m cmpxchg8b|cmpxchg16b Mq +w
0f c7/6.r rdrand Rv
0f c7/7.r rdseed Rv
0f c7/7.r f3 rdpid Rq
0f c7/6.m np vmptrld Mq
0f c7/7.m np vmptrst Mq
0f c8-cf bswap Zy
0f d0 66 addsubpd Vpd,Hpd,Wpd
0f d0 f2 addsubps Vps,Hps,Wps
0f d1 psrlw Vx,Hx,Wdq +mmx
0f d2 psrld Vx,Hx,Wdq +mmx
0f d3 psrlq Vx,Hx,Wdq +mmx
0f d4 paddq Vx,Hx,Wx +mmx
0f d5 pmullw Vx,Hx,Wx +mmx
0f d6 66 movq Wsd,Vdq
0f d6 f3 movq2dq Vdq,Nq
0f d6 f2 movdq2q Pq,Udq
0f d7 pmovmskb Gd,Ux +mmx
0f d8 psubusb Vx,Hx,Wx +mmx
0f d9 psubusw Vx,Hx,Wx +mmx
0f da pminub Vx,Hx,Wx +mmx
0f db pand Vx,Hx,Wx +mmx
0f dc paddusb Vx,Hx,Wx +mmx
0f dd paddusw Vx,Hx,Wx +mmx
0f de pmaxub Vx,Hx,Wx +mmx
0f df pandn Vx,Hx,Wx +mmx
0f e0 pavgb Vx,Hx,Wx +mmx
0f e1 psraw Vx,Hx,Wdq +mmx
0f e2 psrad Vx,Hx,Wdq +mmx
0f e3 pavgw Vx,Hx,Wx +mmx
0f e4 pmulhuw Vx,Hx,Wx +mmx
0f e5 pmulhw Vx,Hx,Wx +mmx
0f e6 66 cvttpd2dq Vdq,Wpd
0f e6 f3 cvtdq2pd Vx,Wh
0f e6 f2 cvtpd2dq Vdq,Wpd
0f e7 np movntq Mq,Pq
0f e7 66 movntdq Mx,Vx
0f e8 psubsb Vx,Hx,Wx +mmx
0f e9 psubsw Vx,Hx,Wx +mmx
0f ea pminsw Vx,Hx,Wx +mmx
0f eb por Vx,Hx,Wx +mmx
0f ec paddsb Vx,Hx,Wx +mmx
0f ed paddsw Vx,Hx,Wx +mmx
0f ee pmaxsw Vx,Hx,Wx +mmx
0f ef pxor Vx,Hx,Wx +mmx
0f f0 f2 lddqu Vx,Mx
0f f1 psllw Vx,Hx,Wdq +mmx
0f f2 pslld Vx,Hx,Wdq +mmx
0f f3 psllq Vx,Hx,Wdq +mmx
0f f4 pmuludq Vx,Hx,Wx +mmx
0f f5 pmaddwd Vx,Hx,Wx +mmx
0f f6 psadbw Vx,Hx,Wx +mmx
0f f7 np maskmovq Pq,Nq
0f f7 66 maskmovdqu Vdq,Udq
0f f8 psubb Vx,Hx,Wx +mmx
0f f9 psubw Vx,Hx,Wx +mmx
0f fa psubd Vx,Hx,Wx +mmx
0f fb psubq Vx,Hx,Wx +mmx
0f fc paddb Vx,Hx,Wx +mmx
0f fd paddw Vx,Hx,Wx +mmx
0f fe paddd Vx,Hx,Wx +mmx
0f ff ud0 Gd,Ed

# The map 0F38.
38 00 pshufb Vx,Hx,Wx +mmx
38 01 phaddw Vx,Hx,Wx +mmx
38 02 phaddd Vx,Hx,Wx +mmx
38 03 phaddsw Vx,Hx,Wx +mmx
38 04 pmaddubsw Vx,Hx,Wx +mmx
38 05 phsubw Vx,Hx,Wx +mmx
38 06 phsubd Vx,Hx,Wx +mmx
38 07 phsubsw Vx,Hx,Wx +mmx
38 08 psignb Vx,Hx,Wx +mmx
38 09 psignw Vx,Hx,Wx +mmx
38 0a psignd Vx,Hx,Wx +mmx
38 0b pmulhrsw Vx,Hx,Wx +mmx
38 0c 66 vpermilps Vx,Hx,Wx +v
38 0d 66 vpermilpd Vx,Hx,Wx +v
38 0e 66 vtestps Vx,Wx +v
38 0f 66 vtestpd Vx,Wx +v
38 10 66 pblendvb Vdq,Wdq,xmm0 +novex
38 13 66 vcvtph2ps Vx,Wh +v
38 14 66 blendvps Vdq,Wdq,xmm0 +novex
38 15 66 blendvpd Vdq,Wdq,xmm0 +novex
38 16 66 vpermps Vqq,Hqq,Wqq +v
38 17 66 ptest Vx,Wx
38 18 66 vbroadcastss Vx,Wss +v
38 19 66 vbroadcastsd Vqq,Wsd +v
38 1a 66 vbroadcastf128 Vqq,Mdq +v
38 1c pabsb Vx,Wx +mmx
38 1d pabsw Vx,Wx +mmx
38 1e pabsd Vx,Wx +mmx
38 20 66 pmovsxbw Vx,Wh
38 21 66 pmovsxbd Vx,Wf
38 22 66 pmovsxbq Vx,We
38 23 66 pmovsxwd Vx,Wh
38 24 66 pmovsxwq Vx,Wf
38 25 66 pmovsxdq Vx,Wh
38 28 66 pmuldq Vx,Hx,Wx
38 29 66 pcmpeqq Vx,Hx,Wx
38 2a 66 movntdqa Vx,Mx
38 2b 66 packusdw Vx,Hx,Wx
38 2c 66 vmaskmovps Vx,Hx,Mx +v
38 2d 66 vmaskmovpd Vx,Hx,Mx +v
38 2e 66 vmaskmovps Mx,Hx,Vx +v
38 2f 66 vmaskmovpd Mx,Hx,Vx +v
38 30 66 pmovzxbw Vx,Wh
38 31 66 pmovzxbd Vx,Wf
38 32 66 pmovzxbq Vx,We
38 33 66 pmovzxwd Vx,Wh
38 34 66 pmovzxwq Vx,Wf
38 35 66 pmovzxdq Vx,Wh
38 36 66 vpermd Vqq,Hqq,Wqq +v
38 37 66 pcmpgtq Vx,Hx,Wx
38 38 66 pminsb Vx,Hx,Wx
38 39 66 pminsd Vx,Hx,Wx
38 3a 66 pminuw Vx,Hx,Wx
38 3b 66 pminud Vx,Hx,Wx
38 3c 66 pmaxsb Vx,Hx,Wx
38 3d 66 pmaxsd Vx,Hx,Wx
38 3e 66 pmaxuw Vx,Hx,Wx
38 3f 66 pmaxud Vx,Hx,Wx
38 40 66 pmulld Vx,Hx,Wx
38 41 66 phminposuw Vdq,Wdq
38 45 66 vpsrlvd|vpsrlvq Vx,Hx,Wx +v +w
38 46 66 vpsravd Vx,Hx,Wx +v
38 47 66 vpsllvd|vpsllvq Vx,Hx,Wx +v +w
38 58 66 vpbroadcastd Vx,Wss +v
38 59 66 vpbroadcastq Vx,Wsd +v
38 5a 66 vbroadcasti128 Vqq,Mdq +v
38 78 66 vpbroadcastb Vx,Wb +v
38 79 66 vpbroadcastw Vx,Ww +v
38 8c 66 vpmaskmovd|vpmaskmovq Vx,Hx,Mx +v +w
38 8e 66 vpmaskmovd|vpmaskmovq Mx,Hx,Vx +v +w
38 90 66 vpgatherdd|vpgatherdq Vx,Mx,Hx +v +w
38 91 66 vpgatherqd|vpgatherqq Vx,Mx,Hx +v +w
38 92 66 vgatherdps|vgatherdpd Vx,Mx,Hx +v +w
38 93 66 vgatherqps|vgatherqpd Vx,Mx,Hx +v +w
38 96 66 vfmaddsub132ps|vfmaddsub132pd Vx,Hx,Wx +v +w
38 97 66 vfmsubadd132ps|vfmsubadd132pd Vx,Hx,Wx +v +w
38 98 66 vfmadd132ps|vfmadd132pd Vx,Hx,Wx +v +w
38 99 66 vfmadd132ss|vfmadd132sd Vdq,Hdq,Ws +v +w
38 9a 66 vfmsub132ps|vfmsub132pd Vx,Hx,Wx +v +w
38 9b 66 vfmsub132ss|vfmsub132sd Vdq,Hdq,Ws +v +w
38 9c 66 vfnmadd132ps|vfnmadd132pd Vx,Hx,Wx +v +w
38 9d 66 vfnmadd132ss|vfnmadd132sd Vdq,Hdq,Ws +v +w
38 9e 66 vfnmsub132ps|vfnmsub132pd Vx,Hx,Wx +v +w
38 9f 66 vfnmsub132ss|vfnmsub132sd Vdq,Hdq,Ws +v +w
38 a6 66 vfmaddsub213ps|vfmaddsub213pd Vx,Hx,Wx +v +w
38 a7 66 vfmsubadd213ps|vfmsubadd213pd Vx,Hx,Wx +v +w
38 a8 66 vfmadd213ps|vfmadd213pd Vx,Hx,Wx +v +w
38 a9 66 vfmadd213ss|vfmadd213sd Vdq,Hdq,Ws +v +w
38 aa 66 vfmsub213ps|vfmsub213pd Vx,Hx,Wx +v +w
38 ab 66 vfmsub213ss|vfmsub213sd Vdq,Hdq,Ws +v +w
38 ac 66 vfnmadd213ps|vfnmadd213pd Vx,Hx,Wx +v +w
38 ad 66 vfnmadd213ss|vfnmadd213sd Vdq,Hdq,Ws +v +w
38 ae 66 vfnmsub213ps|vfnmsub213pd Vx,Hx,Wx +v +w
38 af 66 vfnmsub213ss|vfnmsub213sd Vdq,Hdq,Ws +v +w
38 b6 66 vfmaddsub231ps|vfmaddsub231pd Vx,Hx,Wx +v +w
38 b7 66 vfmsubadd231ps|vfmsubadd231pd Vx,Hx,Wx +v +w
38 b8 66 vfmadd231ps|vfmadd231pd Vx,Hx,Wx +v +w
38 b9 66 vfmadd231ss|vfmadd231sd Vdq,Hdq,Ws +v +w
38 ba 66 vfmsub231ps|vfmsub231pd Vx,Hx,Wx +v +w
38 bb 66 vfmsub231ss|vfmsub231sd Vdq,Hdq,Ws +v +w
38 bc 66 vfnmadd231ps|vfnmadd231pd Vx,Hx,Wx +v +w
38 bd 66 vfnmadd231ss|vfnmadd231sd Vdq,Hdq,Ws +v +w
38 be 66 vfnmsub231ps|vfnmsub231pd Vx,Hx,Wx +v +w
38 bf 66 vfnmsub231ss|vfnmsub231sd Vdq,Hdq,Ws +v +w
38 c8 np sha1nexte Vdq,Wdq
38 c9 np sha1msg1 Vdq,Wdq
38 ca np sha1msg2 Vdq,Wdq
38 cb np sha256rnds2 Vdq,Wdq,xmm0
38 cc np sha256msg1 Vdq,Wdq
38 cd np sha256msg2 Vdq,Wdq
38 db 66 aesimc Vdq,Wdq
38 dc 66 aesenc Vx,Hx,Wx
38 dd 66 aesenclast Vx,Hx,Wx
38 de 66 aesdec Vx,Hx,Wx
38 df 66 aesdeclast Vx,Hx,Wx
38 f0 np movbe Gv,Mv
38 f0 f2 crc32 Gy,Eb
38 f1 np movbe Mv,Gv
38 f1 f2 crc32 Gy,Ev
38 f2 np andn Gy,By,Ey +v
38 f3/1 np blsr By,Ey +v
38 f3/2 np blsmsk By,Ey +v
38 f3/3 np blsi By,Ey +v
38 f5 np bzhi Gy,Ey,By +v
38 f5 f3 pext Gy,By,Ey +v
38 f5 f2 pdep Gy,By,Ey +v
38 f6 66 adcx Gy,Ey +novex
38 f6 f3 adox Gy,Ey +novex
38 f6 f2 mulx Gy,By,Ey +v
38 f7 np bextr Gy,Ey,By +v
38 f7 66 shlx Gy,Ey,By +v
38 f7 f3 sarx Gy,Ey,By +v
38 f7 f2 shrx Gy,Ey,By +v

# The map 0F3A: an imm8 after each.
3a 00 66 vpermq Vqq,Wqq,Ib +v
3a 01 66 vpermpd Vqq,Wqq,Ib +v
3a 02 66 vpblendd Vx,Hx,Wx,Ib +v
3a 04 66 vpermilps Vx,Wx,Ib +v
3a 05 66 vpermilpd Vx,Wx,Ib +v
3a 06 66 vperm2f128 Vqq,Hqq,Wqq,Ib +v
3a 08 66 roundps Vx,Wx,Ib
3a 09 66 roundpd Vx,Wx,Ib
3a 0a 66 roundss Vdq,Hdq,Wss,Ib
3a 0b 66 roundsd Vdq,Hdq,Wsd,Ib
3a 0c 66 blendps Vx,Hx,Wx,Ib
3a 0d 66 blendpd Vx,Hx,Wx,Ib
3a 0e 66 pblendw Vx,Hx,Wx,Ib
3a 0f palignr Vx,Hx,Wx,Ib +mmx
3a 14 66 pextrb Rd/Mb,Vdq,Ib
3a 15 66 pextrw Rd/Mw,Vdq,Ib
3a 16 66 pextrd|pextrq Ey,Vdq,Ib +w
3a 17 66 extractps Ed,Vdq,Ib
3a 18 66 vinsertf128 Vqq,Hqq,Wdq,Ib +v
3a 19 66 vextractf128 Wdq,Vqq,Ib +v
3a 1d 66 vcvtps2ph Wh,Vx,Ib +v
3a 20 66 pinsrb Vdq,Hdq,Ry/Mb,Ib
3a 21 66 insertps Vdq,Hdq,Wss,Ib
3a 22 66 pinsrd|pinsrq Vdq,Hdq,Ey,Ib +w
3a 38 66 vinserti128 Vqq,Hqq,Wdq,Ib +v
3a 39 66 vextracti128 Wdq,Vqq,Ib +v
3a 40 66 dpps Vx,Hx,Wx,Ib
3a 41 66 dppd Vdq,Hdq,Wdq,Ib
3a 42 66 mpsadbw Vx,Hx,Wx,Ib
3a 44 66 pclmulqdq Vdq,Hdq,Wdq,Ib
3a 46 66 vperm2i128 Vqq,Hqq,Wqq,Ib +v
3a 4a 66 vblendvps Vx,Hx,Wx,Lx +v
3a 4b 66 vblendvpd Vx,Hx,Wx,Lx +v
3a 4c 66 vpblendvb Vx,Hx,Wx,Lx +v
3a 60 66 pcmpestrm Vdq,Wdq,Ib
3a 61 66 pcmpestri Vdq,Wdq,Ib
3a 62 66 pcmpistrm Vdq,Wdq,Ib
3a 63 66 pcmpistri Vdq,Wdq,Ib
3a cc np sha1rnds4 Vdq,Wdq,Ib
3a df 66 aeskeygenassist Vdq,Wdq,Ib
3a f0 f2 rorx Gy,Ey,Ib +v
`
