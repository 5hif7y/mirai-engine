package editor

import "core:fmt"
import "core:slice"
import "mirai:editor/api"
import "mirai:platform"
import "mirai:std/base"
import "mirai:std/x86"

// profile.instructions: where inside one function of a sampled capture its
// own time went, instruction by instruction. The samples that had the function
// on top of their stack count in the instruction they stopped at; its code is
// read from this process and decoded (std/x86), each instruction with its line
// when the module has symbols. The samples are taken as profile.samples takes
// them: inside zone and of thread when given.

PROFILE_INSTRUCTIONS_MAX :: 4096 // of one function: past it the rest is left out and truncated says so

Api_Profile_Instructions_Params :: struct {
    id:int `mirai:"optional,min=0,label=Capture; 0 is the last one"`,
    function:[128]u8 `mirai:"text,label=As profile.samples names it"`,
    zone:[64]u8 `mirai:"optional,text,label=Only the samples taken inside this zone, or inside a zone it holds; empty: all of them"`,
    thread:[16]u8 `mirai:"optional,text,label=main or workers; empty: both"`,
    top:int `mirai:"optional,min=0,max=4096,clamp,label=Only the instructions with the most samples, this many, in the order of the code; 0: every instruction"`,
}
Api_Profile_Instruction :: struct {
    offset:int `mirai:"label=Bytes from the start of the function"`,
    text:string `mirai:"label=Intel syntax"`,
    samples:int `mirai:"label=Samples that stopped at it"`,
    share:f32 `mirai:"label=samples over those of the function"`,
    line:int `mirai:"optional,label=Of the source, when the module has symbols"`,
}
Api_Profile_Instructions :: struct {
    id:int,
    function:string,
    file:string `mirai:"optional"`,
    size:int `mirai:"label=Bytes of its code"`,
    samples:int `mirai:"label=Samples it was on top of the stack in: its self samples"`,
    outside:int `mirai:"label=Of those, samples at addresses that are not the start of an instruction it decoded"`,
    truncated:bool `mirai:"optional,label=It has more than PROFILE_INSTRUCTIONS_MAX instructions: the rest are not listed"`,
    instructions:[]Api_Profile_Instruction,
}

// The code of the function address is in, as it is in this process: its
// bytes and the address of the first. ok false: no function is known there.
Profile_Code_Of :: #type proc(address:uintptr) -> (code:[]u8,begin:uintptr,ok:bool)

// The code of a function of this process, from the unwind data of its module.
profile_code_of :: proc(address:uintptr) -> (code:[]u8,begin:uintptr,ok:bool) {
    first,end,found:=platform.sampler_function(address)
    if !found || end<=first {return}
    return ([^]u8)(first)[:end-first],first,true
}

@(private)
api_profile_instructions :: proc(s:^Session,call:^api.Call) {
    p:=api.call_params(call,Api_Profile_Instructions_Params)
    c:=api_profile_get(s,call,p.id)
    if c==nil {return}
    opened:=platform.sampler_symbols_open()
    defer if opened {platform.sampler_symbols_close()}
    out,error:=profile_instructions_out(c,base.text_get(p.function[:]),base.text_get(p.zone[:]),base.text_get(p.thread[:]),p.top,profile_symbolize,profile_code_of)
    if error!="" {api.call_fail(call,api.INVALID_PARAMS,error);return}
    api.call_result(call,Api_Profile_Instructions)^=out
}

profile_instructions_out :: proc(c:^Profile_Capture,function,zone,thread:string,top:int,symbolize:Profile_Symbolize,code_of:Profile_Code_Of) -> (out:Api_Profile_Instructions,error:string) {
    context.allocator=context.temp_allocator
    if function=="" {return {},"function is a name profile.samples gives"}
    inside,_,problem:=profile_samples_inside(c,zone,thread)
    if problem!="" {return {},problem}
    out.id,out.function=c.id,function
    names:Profile_Symbol_Names
    tops:=make([dynamic]uintptr)
    for index in inside {
        frames:=c.samples[index].frames
        if len(frames)==0 {continue}
        if profile_symbol_name(&names,symbolize,frames[0],false)==function {append(&tops,frames[0])}
    }
    if len(tops)==0 {return {},fmt.tprintf("No sample of capture %d stopped in %q: profile.samples lists the functions with self samples",c.id,function)}
    code,begin,found:=code_of(tops[0])
    if !found {return {},fmt.tprintf("The code of %q is not known here: its module has no unwind data for it, or was unloaded",function)}
    if place,known:=names.places[function];known {out.file=place.file}
    out.size,out.samples=len(code),len(tops)
    // Instructions from the start, as the function runs them; a sample stops
    // at the start of the instruction it was about to run.
    tables,failed:=x86.tables_make(context.temp_allocator)
    if failed!=nil {return {},"No memory for the opcodes of the decoder"}
    list:=make([dynamic]Api_Profile_Instruction)
    starts:=make([dynamic]uintptr)
    for at:=0;at<len(code); {
        if len(list)==PROFILE_INSTRUCTIONS_MAX {out.truncated=true;break}
        instruction,ok:=x86.decode(tables,code[at:],u64(begin)+u64(at))
        length:=instruction.length if ok else 1
        text:=x86.format_string(instruction) if ok else fmt.tprintf("(bytes) 0x%02x",code[at])
        append(&list,Api_Profile_Instruction{offset=at,text=text})
        append(&starts,begin+uintptr(at))
        at+=length
    }
    for address in tops {
        i,exact:=slice.binary_search(starts[:],address)
        if !exact {out.outside+=1;continue}
        list[i].samples+=1
    }
    for &instruction in list {
        instruction.share=profile_ms(f64(instruction.samples)/f64(out.samples))
    }
    if top>0 && top<len(list) {
        hot:=slice.clone(list[:])
        slice.sort_by(hot,proc(a,b:Api_Profile_Instruction) -> bool {return a.samples!=b.samples?a.samples>b.samples:a.offset<b.offset})
        hot=hot[:top]
        slice.sort_by(hot,proc(a,b:Api_Profile_Instruction) -> bool {return a.offset<b.offset})
        out.instructions=hot
    } else {
        out.instructions=list[:]
    }
    // Lines only of what is listed: DbgHelp takes microseconds an address.
    for &instruction in out.instructions {
        _,_,line,ok:=symbolize(begin+uintptr(instruction.offset),false)
        if ok {instruction.line=line}
    }
    return
}
