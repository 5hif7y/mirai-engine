package data

import "base:runtime"
import "core:mem"
import "core:testing"

@(private="file")
Pattern :: enum {Random,Repeated,Records,Palette}

@(private="file")
next_byte :: proc "contextless" (state:^u32) -> u8 {
    state^~=state^<<13
    state^~=state^>>17
    state^~=state^<<5
    return u8(state^)
}

@(private="file")
fill :: proc "contextless" (bytes:[]u8,pattern:Pattern,seed:u32) {
    state:=seed
    for &byte,i in bytes {
        random:=next_byte(&state)
        switch pattern {
        case .Random: byte=random
        case .Repeated: byte=u8(i%7)
        case .Records:
            field:=i%32
            switch {
            case field<8: byte=u8(i/256+field*17)
            case field<16: byte=u8((i/32+field)%11)
            case field<20: byte=random
            case: byte=0
            }
        case .Palette: byte=random&63
        }
    }
}

@(test)
mdc2_profiles_round_trip_block_extents :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    if !testing.expect_value(t,encoder_init(&e),Error.None) {return}
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)

    for profile in Profile {
        testing.expect_value(t,format(profile),MDC2)
    }
    source:=make([]u8,2*BLOCK_BYTES+1)
    dest:=make([]u8,len(source))
    packed:=make([]u8,bound(len(source)))
    again:=make([]u8,len(packed))
    defer {
        delete(source)
        delete(dest)
        delete(packed)
        delete(again)
    }
    sizes:=[]int{0,1,3,4,31,63,4<<10,(32<<10)-1,32<<10,64<<10,
        BLOCK_BYTES,BLOCK_BYTES+1,2*BLOCK_BYTES,2*BLOCK_BYTES+1}
    for n in sizes {
        raw:=source[:n]
        for pattern in Pattern {
            fill(raw,pattern,1)
            for profile in Profile {
                encoded,err:=encode(&e,profile,raw,packed[:bound(n)])
                if !testing.expectf(t,err==.None,"%d %v %v: %v",n,pattern,profile,err) {return}
                wire:=packed[:encoded]
                decoded:=decode(&d,MDC2,wire,dest[:n])
                if !testing.expectf(t,decoded==.None && string(dest[:n])==string(raw),
                    "%d %v %v: %v",n,pattern,profile,decoded) {return}
                written,rewrite:=encode(&e,profile,raw,again[:bound(n)])
                if !testing.expectf(t,rewrite==.None && string(wire)==string(again[:written]),
                    "%d %v %v must be deterministic",n,pattern,profile) {return}
            }
        }
    }
}

@(test)
speed_uses_lz_and_entropy_pays_for_its_header :: proc(t:^testing.T) {
    e:Encoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    raw:=make([]u8,16<<10)
    wire:=make([]u8,bound(len(raw)))
    defer {delete(raw);delete(wire)}

    cases:=[?]struct{profile:Profile,pattern:Pattern,mode:Block_Mode}{
        {.Fast,.Random,.Raw},
        {.Fast,.Repeated,.Entropy},
        {.Fast,.Palette,.Entropy},
        {.Speed,.Repeated,.LZ},
        {.Speed,.Palette,.Raw},
        {.Balanced,.Repeated,.Entropy},
        {.Balanced,.Palette,.Entropy},
        {.Ultra,.Palette,.Entropy},
    }
    for c in cases {
        fill(raw,c.pattern,3)
        n,error:=encode(&e,c.profile,raw,wire)
        if !testing.expect_value(t,error,Error.None) {return}
        testing.expect_value(t,Block_Mode(wire[0]),c.mode)
        if c.mode==.Entropy {testing.expect(t,n*100<=len(raw)*98)}
        if c.mode==.LZ {testing.expect(t,n<64)}
    }
}

@(test)
malformed_data_stays_inside_both_buffers_with_reused_scratch :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)

    raw:=make([]u8,4096)
    guarded:=make([]u8,len(raw)+2)
    out:=guarded[1:len(guarded)-1]
    packed:=make([]u8,bound(len(raw)))
    mutated:=make([]u8,len(packed))
    defer {delete(raw);delete(guarded);delete(packed);delete(mutated)}

    guarded[0],guarded[len(guarded)-1]=0xa5,0x5a
    state:=u32(71)
    patterns:=[?]Pattern{.Repeated,.Palette,.Records,.Random}
    for pattern in patterns {
        fill(raw,pattern,19)
        n,err:=encode(&e,.Balanced,raw,packed)
        if !testing.expect_value(t,err,Error.None) {return}
        for cut in 0..<n {
            prefix:=make([]u8,cut)
            copy(prefix,packed[:cut])
            rejected:=decode(&d,MDC2,prefix,out)==.Corrupt
            delete(prefix)
            if !testing.expectf(t,rejected,"%v: cut at %d of %d",pattern,cut,n) {return}
        }
        for sample in 0..<4096 {
            copy(mutated,packed[:n])
            for _ in 0..<4 {
                i:=(int(next_byte(&state))<<8|int(next_byte(&state)))%n
                mutated[i]~=next_byte(&state)|1
            }
            if sample%4==0 {
                for &byte in mutated[:n] {byte=next_byte(&state)}
            }
            decode(&d,MDC2,mutated[:n],out)
        }
        testing.expect_value(t,guarded[0],u8(0xa5))
        testing.expect_value(t,guarded[len(guarded)-1],u8(0x5a))
        testing.expect_value(t,decode(&d,MDC2,packed[:n],out[:len(out)-1]),Error.Corrupt)
        testing.expect_value(t,decode(&d,MDC2,packed[:n],out),Error.None)
        testing.expect_value(t,string(out),string(raw))
    }
}

@(test)
invalid_commands_and_unavailable_scratch_report_errors :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    allocator:=runtime.nil_allocator()
    testing.expect_value(t,decoder_init(&d,allocator),Error.Out_Of_Memory)
    encoder_init(&e,allocator)
    defer encoder_destroy(&e)
    raw,dst:[32]u8
    wire:[33]u8
    unsupported_formats:=[?]Format{
        Format(0x3143444d),Format(0x4454535a),Format(0x48345a4c),Format(1),
    }
    for unsupported in unsupported_formats {
        testing.expect_value(t,decode(&d,unsupported,nil,nil),Error.Unknown_Format)
    }
    testing.expect_value(t,decode(&d,MDC2,wire[:1],nil),Error.Corrupt)
    testing.expect_value(t,decode(&d,MDC2,nil,nil),Error.None)
    _,small:=encode(&e,.Fast,raw[:],wire[:32])
    testing.expect_value(t,small,Error.Output_Too_Small)
    _,memory:=encode(&e,.Fast,raw[:],wire[:])
    testing.expect_value(t,memory,Error.Out_Of_Memory)
    _,overlap:=encode(&e,.Fast,wire[:32],wire[:])
    testing.expect_value(t,overlap,Error.Corrupt)
    testing.expect_value(t,decode(&d,MDC2,wire[:],wire[1:]),Error.Corrupt)

    testing.expect_value(t,decoder_init(&d),Error.None)
    defer decoder_destroy(&d)
    cases:=[?][]u8{
        {1,0},
        {1,0x84,0,1,0,0,0},
        {1,4,0,0,0,0},
        {1,4,2,0,0,0},
        {1,4,1,0,255,0},
        {2,1,0,1,1,0,0,0,31,0},
        {2,1,0,1,1,0,0,0,0,255},
        {2,1,1,1,1,1,0,0,60,255,0},
        {2,1,1,1,1,1,0,0,60,OFFSET_DICT,0},
        {u8(Block_Mode.Raw)|WORD_ROWS,0,1},
        {u8(Block_Mode.LZ)|WORD_ROWS,0,1},
    }
    for src in cases {
        testing.expect_value(t,decode(&d,MDC2,src,dst[:]),Error.Corrupt)
    }
}

@(test)
speed_matches_copy_exactly_across_overlap_and_end :: proc(t:^testing.T) {
    wire:[83]u8
    wire[0],wire[1]=u8(Block_Mode.LZ),8
    wire[2],wire[4],wire[5]=20,20,4
    wire[8]=2
    for &b,i in wire[10:] {b=u8(i*11)}
    for distance in 1..=30 {
        for length in SPEED_MIN..=32 {
            wire[6],wire[9]=u8(distance),u8(length-SPEED_MIN)
            expected,out:[113]u8
            copy(expected[:20],wire[10:30])
            copy(expected[20:28],expected[:8])
            copy(expected[28:30],wire[30:32])
            for at in 30..<30+length {expected[at]=expected[at-distance]}
            copy(expected[30+length:],wire[32:])

            for tail in ([3]int{0,19,51}) {
                actual:=out[:30+length+tail]
                result:=decode(nil,MDC2,wire[:32+tail],actual)
                if !testing.expectf(t,result==.None &&
                    string(actual)==string(expected[:len(actual)]),
                    "distance %d length %d tail %d: %v",distance,length,tail,result) {return}
            }
        }
    }
}

@(test)
a_multiblock_frame_requires_exact_extents :: proc(t:^testing.T) {
    e:Encoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    input:=make([]u8,BLOCK_BYTES+1)
    wire:=make([]u8,bound(len(input)))
    out:=make([]u8,len(input))
    defer {delete(input);delete(wire);delete(out)}
    n,err:=encode(&e,.Speed,input,wire)
    if !testing.expect_value(t,err,Error.None) {return}
    testing.expect_value(t,decode(nil,MDC2,wire[:n],out),Error.None)
    testing.expect_value(t,decode(nil,MDC2,wire[:n-1],out),Error.Corrupt)
    testing.expect_value(t,decode(nil,MDC2,wire[:n+1],out),Error.Corrupt)
    wire[0],wire[1],wire[2]=0,0,0
    testing.expect_value(t,decode(nil,MDC2,wire[:n],out),Error.Corrupt)
    wire[0],wire[1],wire[2]=0xff,0xff,0xff
    testing.expect_value(t,decode(nil,MDC2,wire[:n],out),Error.Corrupt)
}

@(test)
entropy_uses_three_repeat_slots_and_decodes_without_an_allocator :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)

    raw,out:[320]u8
    for &byte in raw {byte=41}
    wire:[len(raw)+1]u8
    if _,err:=encode(&e,.Balanced,raw[:],wire[:]);err!=.None {
        testing.expect_value(t,err,Error.None)
        return
    }
    choices:=[?]Sequence{
        {literals=32,length=3,distance=11},
        {literals=1,length=7,distance=1},
        {literals=2,length=8,distance=4},
        {literals=0,length=14,distance=4},
        {literals=6,length=238,distance=11},
    }
    copy(e.mdc.sequences[:],choices[:])
    e.mdc.sequence_count=len(choices)
    streams:=build_symbols(e.mdc,raw[:],0)
    slots:=[?]u8{6,1,2,0,2}
    testing.expect_value(t,string(e.mdc.offsets[:len(choices)]),string(slots[:]))
    size:=write_entropy(e.mdc,&streams,wire[:],raw[:],0,.Fast)
    if !testing.expect(t,size>0) {return}

    allocator:=context.allocator
    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    context.allocator=mem.tracking_allocator(&tracking)
    result:=decode(&d,MDC2,wire[:size],out[:])
    context.allocator=allocator
    testing.expect_value(t,tracking.total_allocation_count,i64(0))
    testing.expect_value(t,result,Error.None)
    testing.expect_value(t,string(out[:]),string(raw[:]))

    // Eight-byte alignment dominates while sixteen-byte alignment does not.
    for distance,i in ([?]u32{24,40,56,72,88}) {
        e.mdc.sequences[i]={literals=32,length=16,distance=distance}
    }
    streams=build_symbols(e.mdc,raw[:],0)
    for slot,i in e.mdc.offsets[:5] {
        testing.expect_value(t,int(slot),OFFSET_OCTETS+high_bit(3+2*i))
    }
    size=write_entropy(e.mdc,&streams,wire[:],raw[:],0,.Balanced)
    if !testing.expect(t,size>0) {return}
    testing.expect_value(t,decode(&d,MDC2,wire[:size],out[:]),Error.None)
    testing.expect_value(t,string(out[:]),string(raw[:]))
}

@(test)
delta_literals_use_the_previous_distance :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)

    raw,out:[1024]u8
    wire:[len(raw)+1]u8
    if _,err:=encode(&e,.Balanced,raw[:],wire[:]);err!=.None {
        testing.expect_value(t,err,Error.None)
        return
    }
    sequences:=[?]Sequence{
        {literals=151,length=41,distance=16},
        {literals=61,length=16,distance=8},
        {literals=61,length=24,distance=16},
        {literals=61,length=40,distance=16},
    }
    pos,rep:=0,int(INITIAL_OFFSETS[0])
    for sequence in sequences {
        for _ in 0..<sequence.literals {
            raw[pos]=1
            if pos>=rep {raw[pos]+=raw[pos-rep]}
            pos+=1
        }
        rep=int(sequence.distance)
        for _ in 0..<sequence.length {
            raw[pos]=raw[pos-rep]
            pos+=1
        }
    }
    for i in pos..<len(raw) {raw[i]=1+raw[i-rep]}
    copy(e.mdc.sequences[:],sequences[:])
    e.mdc.sequence_count=len(sequences)
    streams:=build_symbols(e.mdc,raw[:],0)
    size:=write_entropy(e.mdc,&streams,wire[:],raw[:],0,.Balanced)
    if !testing.expect(t,size>0) {return}
    testing.expect_value(t,Block_Mode(wire[0]),Block_Mode.Delta)
    testing.expect_value(t,decode(&d,MDC2,wire[:size],out[:]),Error.None)
    testing.expect_value(t,string(out[:]),string(raw[:]))
    for cut in 0..<size {
        testing.expect_value(t,decode(&d,MDC2,wire[:cut],out[:]),Error.Corrupt)
    }
}

@(test)
entropy_can_match_beyond_two_mebibytes :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)

    for blocks in ([?]int{(2<<20)/BLOCK_BYTES+1,2*(WINDOW+1)/BLOCK_BYTES}) {
        first:=blocks*BLOCK_BYTES
        raw:=make([]u8,first+4096)
        out:=make([]u8,len(raw))
        wire:=make([]u8,bound(len(raw)))
        defer {delete(raw);delete(out);delete(wire)}
        previous:=max(64,first-WINDOW)
        if first<WINDOW {
            fill(raw[:first],.Random,19)
        } else {
            // The tail crosses several chain moves and matches at the full window distance.
            fill(raw[previous:][:4096],.Random,19)
        }
        copy(raw[first:],raw[previous:][:4096])

        for profile in ([?]Profile{.Balanced,.Ultra}) {
            size,err:=encode(&e,profile,raw,wire)
            if !testing.expect_value(t,err,Error.None) {return}
            at:=0
            for _ in 0..<blocks {
                extent:=int(wire[at])|int(wire[at+1])<<8|int(wire[at+2])<<16
                at+=3+extent
            }
            mode:=Block_Mode(wire[at])
            testing.expect(t,mode==.Entropy || mode==.Delta)
            testing.expect(t,size-at<len(raw)-first)
            testing.expect_value(t,decode(&d,MDC2,wire[:size],out),Error.None)
            testing.expect_value(t,string(out),string(raw))
            testing.expect_value(t,decode(&d,MDC2,wire[at:size],out[first:]),Error.Corrupt)
        }
    }
}

@(private="file")
Allocation_Budget :: struct {
    backing:runtime.Allocator,
    remaining:int,
}

@(private="file")
allocate_budget :: proc(data:rawptr,mode:runtime.Allocator_Mode,size,alignment:int,
    old_memory:rawptr,old_size:int,loc:=#caller_location) -> ([]byte,runtime.Allocator_Error) {
    b:=cast(^Allocation_Budget)data
    if mode==.Alloc || mode==.Alloc_Non_Zeroed || mode==.Resize || mode==.Resize_Non_Zeroed {
        if b.remaining==0 {return nil,.Out_Of_Memory}
        b.remaining-=1
    }
    a:=b.backing
    return a.procedure(a.data,mode,size,alignment,old_memory,old_size,loc)
}

@(test)
workspace_growth_retries_each_allocation_and_reuses_capacity :: proc(t:^testing.T) {
    raw:=make([]u8,32<<10)
    packed:=make([]u8,bound(len(raw)))
    out:=make([]u8,len(raw))
    defer {delete(raw);delete(packed);delete(out)}
    fill(raw,.Records,17)
    d:Decoder
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)

    for profile in Profile {
        for warm in ([2]bool{false,true}) {
            done:=false
            for limit in 0..=16 {
                budget:=Allocation_Budget{context.allocator,32}
                e:Encoder
                encoder_init(&e,{allocate_budget,&budget})
                defer encoder_destroy(&e)
                if warm {
                    _,err:=encode(&e,.Ultra,raw[:256],packed)
                    if !testing.expect_value(t,err,Error.None) {return}
                }
                budget.remaining=limit
                n,err:=encode(&e,profile,raw,packed)
                if err==.Out_Of_Memory {
                    testing.expect_value(t,n,0)
                    budget.remaining=32
                    n,err=encode(&e,profile,raw,packed)
                } else {
                    done=true
                }
                if !testing.expect_value(t,err,Error.None) {return}
                budget.remaining=0
                again,reuse:=encode(&e,profile,raw,packed)
                testing.expect_value(t,reuse,Error.None)
                testing.expect_value(t,again,n)
                testing.expect_value(t,decode(&d,MDC2,packed[:n],out),Error.None)
                testing.expect_value(t,string(out),string(raw))
                if done {break}
            }
            testing.expect(t,done)
        }
    }
}

@(test)
frame_bytes_ignore_workspace_history :: proc(t:^testing.T) {
    raw:=make([]u8,BLOCK_BYTES+(32<<10)+1)
    a:=make([]u8,bound(len(raw)))
    b:=make([]u8,len(a))
    out:=make([]u8,len(raw))
    defer {delete(raw);delete(a);delete(b);delete(out)}
    warm:Encoder
    d:Decoder
    encoder_init(&warm)
    defer encoder_destroy(&warm)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    fill(raw,.Repeated,7)
    for p in Profile {
        _,err:=encode(&warm,p,raw,a)
        if !testing.expect_value(t,err,Error.None) {return}
    }
    sizes:=[?]int{2,7,8,9,15,16,17,63,64,95,96,127,128,1535,1536,2047,2048,
        4095,4096,16383,16384,16385,65535,65536,65537,BLOCK_BYTES-1,BLOCK_BYTES+17,len(raw)}
    fill(raw,.Records,39)
    for n in sizes {
        if n<=BLOCK_BYTES {testing.expect_value(t,bound(n),n+1)}
        for p in Profile {
            fresh:Encoder
            encoder_init(&fresh)
            defer encoder_destroy(&fresh)
            x,err:=encode(&fresh,p,raw[:n],a[:bound(n)])
            y,other:=encode(&warm,p,raw[:n],b[:bound(n)])
            if !testing.expectf(t,err==.None && other==.None && x==y &&
                string(a[:x])==string(b[:y]),"%v %d bytes, %v %v",p,n,err,other) {return}
            if !testing.expectf(t,decode(&d,MDC2,b[:y],out[:n])==.None &&
                string(out[:n])==string(raw[:n]),"%v %d bytes",p,n) {return}
        }
    }
}

@(test)
every_filter_inverts_partial_rows_and_vectors :: proc(t:^testing.T) {
    d:Decoder
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    wire:=make([]u8,BLOCK_BYTES)
    want:=make([]u8,len(wire))
    got:=make([]u8,len(wire))
    defer {delete(wire);delete(want);delete(got)}
    fill(wire,.Random,73)
    // Nine copies of the first literal, then the rest of the wire verbatim.
    wire[0]=u8(Block_Mode.LZ)|FILTERED
    wire[3],wire[4],wire[5],wire[6],wire[7]=4,1,0,1,4
    boundary:=BLOCK_BYTES/2
    for n in ([?]int{9,15,16,17,31,32,47,48,63,64,65,255,256,257,527,
                     boundary,boundary+1,BLOCK_BYTES-1,BLOCK_BYTES}) {
        for planes in ([?]int{1,2,3,4,16}) {
            for stride in ([?]int{0,1,2,3,4,6,7,8,12,13,15,16,17,20,24,31,32,56,127,128}) {
                if n>=boundary && stride!=0 && stride!=planes && stride!=7 &&
                   stride!=128 && stride!=3*planes {continue}
                for order in 1..=2 {
                    if stride==0 && (planes==1 || order==2) {continue}
                    wire[1],wire[2]=u8(stride),u8(planes)|u8(order-1)<<7
                    rows:=n/planes
                    for &v,i in want[:n] {
                        j:=(i%planes)*rows+i/planes if i<rows*planes else i
                        v=wire[max(8,j)]
                    }
                    if stride!=0 {
                        for _ in 0..<order {
                            for i in stride..<n {want[i]+=want[i-stride]}
                        }
                    }
                    result:=decode(&d,MDC2,wire[:n],got[:n])
                    if !testing.expectf(t,result==.None && string(got[:n])==string(want[:n]),
                        "%d bytes, %d planes, stride %d, order %d",n,planes,stride,order) {return}
                }
            }
        }
    }
}

@(test)
word_columns_invert_partial_rows_and_wrapping_deltas :: proc(t:^testing.T) {
    storage:=make([]u8,3*BLOCK_BYTES+5)
    defer delete(storage)
    raw:=storage[1:][:BLOCK_BYTES]
    grouped:=storage[1+BLOCK_BYTES:][:BLOCK_BYTES]
    tmp:=storage[1+2*BLOCK_BYTES:]
    widths:=[?]u16{1,2,3,4,5,8,9,10,15,32,33,65535,0}
    fill(raw,.Random,271)
    for n in ([?]int{1,2,4,7,8,9,11,16,31,32,49,127,511,513,BLOCK_BYTES/4-1,BLOCK_BYTES/4}) {
        src,encoded:=raw[:4*n],grouped[:4*n]
        // Whole words with unrecognized lengths are singleton rows.
        for i in 0..<n {
            k:=widths[i%len(widths)]
            src[4*i],src[4*i+2],src[4*i+3]=u8(i%3),u8(k),u8(k>>8)
        }
        group_words(src,tmp[:4*n],encoded)
        ungroup_words(encoded,tmp[:4*n+4])
        if !testing.expectf(t,string(encoded)==string(src),"%d words",n) {return}
        for columns in 2..=4 {
            move_columns(src,encoded,columns,false)
            move_columns(encoded,tmp[:4*n],columns,true)
            if !testing.expectf(t,string(src)==string(tmp[:4*n]),
                "%d words in %d columns",n,columns) {return}
        }
    }
}

@(test)
word_rows_restore_cross_block_history_and_check_headers :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    src:=make([]u8,BLOCK_BYTES+16384)
    dst:=make([]u8,len(src))
    wire:=make([]u8,bound(len(src)))
    defer {delete(src);delete(dst);delete(wire)}
    for i in 0..<BLOCK_BYTES/16 {
        row:=src[16*i:][:16]
        row[0],row[2]=u8(i%16),4
        for j in 1..=3 {
            v:=u32(i*3+j)
            row[4*j],row[4*j+1]=u8(v),u8(v>>8)
        }
    }
    copy(src[BLOCK_BYTES:],src[64<<10:])
    if !testing.expect(t,is_word_stream(src[:BLOCK_BYTES])) {return}
    n,err:=encode(&e,.Ultra,src,wire)
    if !testing.expect_value(t,err,Error.None) {return}
    first:=read_size(wire)
    if !testing.expect(t,wire[3]&WORD_ROWS!=0 && wire[4]==0) {return}
    testing.expect_value(t,decode(&d,MDC2,wire[:n],dst),Error.None)
    testing.expect_value(t,string(src),string(dst))
    testing.expect_value(t,decode(&d,MDC2,wire[3+first:n],dst[BLOCK_BYTES:]),Error.Corrupt)

    for columns in ([?]int{0,2,3,4}) {
        chunk:=src[:8192]
        grouped:=e.mdc.filtered[:len(chunk)]
        if columns==0 {group_words(chunk,e.mdc.literals[:len(chunk)],grouped)}
        else {move_columns(chunk,grouped,columns,false)}
        index_begin(e.mdc,len(chunk),.Balanced)
        size:=encode_block(e.mdc,.Balanced,grouped,0,wire[1:len(chunk)])
        if !testing.expect(t,size>0) {return}
        wire[0],wire[1]=wire[1]|WORD_ROWS,u8(columns)
        frame,out:=wire[:size+1],dst[:len(chunk)]
        original:=context.allocator
        context.allocator=runtime.nil_allocator()
        result:=decode(&d,MDC2,frame,out)
        context.allocator=original
        testing.expect_value(t,result,Error.None)
        testing.expect_value(t,string(out),string(chunk))
        for cut in ([?]int{1,2,size/2,size}) {
            testing.expect_value(t,decode(&d,MDC2,frame[:cut],out),Error.Corrupt)
        }
        testing.expect_value(t,decode(&d,MDC2,frame,out[1:]),Error.Corrupt)
        frame[0]|=FILTERED
        testing.expect_value(t,decode(&d,MDC2,frame,out),Error.Corrupt)
        frame[0]&=~FILTERED
        for bad in ([?]u8{1,5,127,255}) {
            frame[1]=bad
            testing.expect_value(t,decode(&d,MDC2,frame,out),Error.Corrupt)
        }
    }
}

@(test)
packed_commands_require_exact_counts_distances_and_padding :: proc(t:^testing.T) {
    d:Decoder
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    out:[128]u8
    mode:=u8(Block_Mode.LZ)|COMPACT
    // One 28-bit command, distance one, one literal, eight match bytes.
    wire:=[?]u8{mode,2,0,1,0,1,0,89}
    testing.expect_value(t,decode(nil,MDC2,wire[:],out[:9]),Error.None)
    for v in out[:9] {testing.expect_value(t,v,u8(89))}
    for cut in 0..<len(wire) {
        testing.expect_value(t,decode(&d,MDC2,wire[:cut],out[:9]),Error.Corrupt)
    }
    for c in ([?][2]u8{{1,0},{1,1},{1,4},{2,1},{3,0},{3,2},{6,16},{6,255}}) {
        bad:=wire
        bad[c[0]]=c[1]
        testing.expect_value(t,decode(&d,MDC2,bad[:],out[:9]),Error.Corrupt)
    }
    aligned:=[?]u8{mode,3,0,16,0,1,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15}
    testing.expect_value(t,decode(&d,MDC2,aligned[:],out[:24]),Error.None)
    testing.expect_value(t,string(out[:8]),string(out[16:24]))
    aligned[3]=0
    testing.expect_value(t,decode(&d,MDC2,aligned[:],out[:24]),Error.Corrupt)
    // Twelve-bit distances use units of one, four or sixteen bytes.
    full,expected:[16385]u8
    for &v,i in expected {v=u8(i%16)}
    for n in ([?]int{4096,4097,16384,16385}) {
        shift:=uint(0 if n<=4096 else 2 if n<=16384 else 4)
        frame:[26]u8
        frame[0],frame[1]=mode,3
        code:=u32(16)>>shift|16<<12|63<<18
        frame[3],frame[4],frame[5]=u8(code),u8(code>>8),u8(code>>16)
        frame[2]=u8(length_write(frame[6:],n-16-71))
        end:=6+int(frame[2])
        end+=copy(frame[end:],expected[:16])
        result:=decode(nil,MDC2,frame[:end],full[:n])
        if !testing.expectf(t,result==.None && string(full[:n])==string(expected[:n]),
            "%d bytes, shift %d",n,shift) {return}
        frame[3]+=1
        testing.expect_value(t,decode(nil,MDC2,frame[:end],full[:n]),Error.Corrupt)
    }

    invalid:=[?][]u8{
        {FILTERED,1,1,0},
        {mode|FILTERED,129,1,0},
        {mode|FILTERED,0,1,0},
        {mode|FILTERED,1,5,0},
        {mode|FILTERED,0,132,0},
        {u8(Block_Mode.Planes),1,0},
        {u8(Block_Mode.Planes)|FILTERED,4,4,1,1,1,1,1,1,2,1},
        {u8(Block_Mode.Entropy)|DELTA_16,0,0,0,0,0,0,0},
        {u8(Block_Mode.Entropy),1,0,1,1,0,0,0,0,OFFSET_DICT},
        {u8(Block_Mode.Entropy),1,0,1,1,0,0,0,0,OFFSET_CLASSES},
    }
    for bad in invalid {
        testing.expect_value(t,decode(&d,MDC2,bad,out[:]),Error.Corrupt)
    }
}

@(test)
length_extensions_fit_beside_full_literal_streams :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)

    raw:=make([]u8,BLOCK_BYTES)
    out:=make([]u8,len(raw))
    wire:=make([]u8,bound(len(raw)))
    defer {delete(raw);delete(out);delete(wire)}
    fill(raw,.Palette,97)
    _,err:=encode(&e,.Balanced,raw,wire)
    if !testing.expect_value(t,err,Error.None) {return}
    // Each 256-byte record needs two length bytes but has only one free byte
    // between the two symbol streams, its literals and the end of the block.
    w:=e.mdc
    w.sequence_count=len(raw)/256
    for &s,i in w.sequences[:w.sequence_count] {
        s={literals=253,length=3,distance=1}
        for &x in raw[256*i+253:][:3] {x=raw[256*i+252]}
    }
    streams:=build_symbols(w,raw,0)
    testing.expect_value(t,streams.length_bytes,2*w.sequence_count)
    size:=write_entropy(w,&streams,wire,raw,0,.Fast)
    if !testing.expect(t,size>0 && wire[0]&COMPACT!=0) {return}
    testing.expect_value(t,decode(&d,MDC2,wire[:size],out),Error.None)
    testing.expect_value(t,string(out),string(raw))
}

@(test)
huffman_lanes_check_each_jump_and_end_marker :: proc(t:^testing.T) {
    d:Decoder
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    work:Huff_Work
    raw,buf,out:[8193]u8
    for n in ([?]int{1024,1535,1536,4095,4096,8193}) {
        fill(raw[:n],.Records,31)
        packed:=pack_symbols(&work,raw[:n],buf[:n],1)
        if !testing.expect(t,len(packed)>1 && len(packed)<n) {return}
        marker:=int(packed[0]==0)
        lanes:=4<<uint(marker)
        testing.expect_value(t,lanes,8 if n>=1536 else 4)
        weights:[256]u8
        ranks:[HUF_TABLELOG_MAX+1]u32
        head,_,_:=huf_read_stats(packed[marker:],&weights,&ranks)
        jump:=marker+head
        at:=jump+2*(lanes-1)
        for lane in 0..<lanes {
            if lane<lanes-1 {
                j:=jump+2*lane
                amount:=int(packed[j])|int(packed[j+1])<<8
                for bad in ([?]u8{0,255}) {
                    packed[j],packed[j+1]=bad,bad
                    _,ok:=unpack_symbols(d.mdc,packed,out[:n])
                    testing.expect(t,!ok)
                }
                packed[j],packed[j+1]=u8(amount),u8(amount>>8)
                at+=amount
            } else {
                at=len(packed)
            }
            last:=packed[at-1]
            packed[at-1]=0
            _,ok:=unpack_symbols(d.mdc,packed,out[:n])
            testing.expect(t,!ok)
            packed[at-1]=last
        }
        _,ok:=unpack_symbols(d.mdc,packed,out[:n])
        testing.expect(t,ok && string(out[:n])==string(raw[:n]))
    }
}

@(test)
mutated_frames_and_weight_headers_allocate_nothing :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)

    raw,out:[8195]u8
    packed,mutated:[len(raw)+1]u8
    weights:[256]u8
    state:=u32(0x156cda91)
    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,context.allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    original:=context.allocator
    for p in Profile {
        for pattern in ([?]Pattern{.Records,.Palette}) {
            fill(raw[:],pattern,887)
            n,err:=encode(&e,p,raw[:],packed[:])
            if !testing.expect_value(t,err,Error.None) {return}
            context.allocator=mem.tracking_allocator(&tracking)
            for trial in 0..<#config(MDC_FUZZ_CASES,2048) {
                copy(mutated[:n],packed[:n])
                sample:=int(next_byte(&state))<<8|int(next_byte(&state))
                size:=n if trial%3!=0 else sample%n
                at:=sample%(min(128,n) if trial%2==0 else n)
                mutated[at]~=1<<uint(trial&7)
                if trial%5==0 {mutated[0]=u8(trial>>1)}
                extent:=len(raw) if trial%4!=0 else sample%len(raw)
                decode(&d,MDC2,mutated[:size],out[:extent])
                header:=mutated[:min(size,127)]
                for &byte in header {byte=next_byte(&state)}
                if len(header)>0 {header[0]&=0xf1}
                fse_read_weights(header,weights[:255])
            }
            result:=decode(&d,MDC2,packed[:n],out[:])
            context.allocator=original
            testing.expect_value(t,result,Error.None)
            testing.expect_value(t,string(out[:]),string(raw[:]))
        }
    }
    testing.expect_value(t,tracking.total_allocation_count,i64(0))
}

@(test)
weight_groups_check_widths_truncation_and_padding :: proc(t:^testing.T) {
    // Eight one-bit weights, four two-bit weights, a zero group, a four-bit
    // weight and a final implicit symbol. The tree covers exactly 32 entries.
    wire:=[?]u8{HUF_GROUPS,255,0xc9,0,0,0,0,0,0,0,0xff,0xaa,0,4,0,0,0}
    n:=len(wire)
    for cut in 0..=n {
        weights:[256]u8
        ranks:[HUF_TABLELOG_MAX+1]u32
        head,count,log:=huf_read_stats(wire[:cut],&weights,&ranks)
        if cut<n {
            testing.expect_value(t,head,0)
        } else {
            testing.expect_value(t,head,n)
            testing.expect_value(t,count,u32(256))
            testing.expect_value(t,log,u32(5))
            testing.expect(t,ranks[1]==8 && ranks[2]==4 && ranks[4]==2)
        }
    }
    for c in ([?][2]u8{{1,0},{1,23},{1,24},{2,255},{13,15}}) {
        bad:=wire
        bad[c[0]]=c[1]
        weights:[256]u8
        ranks:[HUF_TABLELOG_MAX+1]u32
        head,_,_:=huf_read_stats(bad[:n],&weights,&ranks)
        testing.expect_value(t,head,0)
    }
}

@(test)
residual_groups_require_complete_signed_lanes_and_tail :: proc(t:^testing.T) {
    d:Decoder
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    planes,packed,expected,out:[9*128+71]u8
    wire:[len(planes)+1]u8
    for width in 1..=8 {
        bias:=1<<uint(width-1)
        for &v,j in planes[128*width:][:128] {v=u8(j%(2*bias)-bias)}
    }
    fill(planes[9*128:],.Random,1)
    for &v,i in expected {
        rows:=len(planes)/2
        v=planes[i%2*rows+i/2] if i<2*rows else planes[i]
    }
    w:=Encode_Work{packed=packed[:]}
    size:=pack_widths(&w,planes[:],wire[2:])
    if !testing.expect(t,size>0) {return}
    size+=2
    wire[0],wire[1],wire[2]=wire[2]|FILTERED,0,2
    at:=3
    for width in 0..=8 {
        if !testing.expect_value(t,wire[at],u8(width)) {return}
        wire[at]=9
        testing.expect_value(t,decode(&d,MDC2,wire[:size],out[:]),Error.Corrupt)
        wire[at]=u8(width)
        at+=1+16*width
    }
    for cut in 0..<size {
        if !testing.expect_value(t,decode(&d,MDC2,wire[:cut],out[:]),Error.Corrupt) {return}
    }
    testing.expect_value(t,decode(&d,MDC2,wire[:size+1],out[:]),Error.Corrupt)
    testing.expect_value(t,decode(&d,MDC2,wire[:size],out[:]),Error.None)
    testing.expect_value(t,string(out[:]),string(expected[:]))
}

@(test)
compact_matches_escape_far_distances_before_both_lengths :: proc(t:^testing.T) {
    e:Encoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    N :: 65536
    raw:=make([]u8,2*N)
    out:=make([]u8,len(raw))
    wire:=make([]u8,bound(len(raw)))
    defer {delete(raw);delete(out);delete(wire)}
    fill(raw[:N],.Random,21)
    copy(raw[N:],raw[:N])
    n,err:=encode(&e,.Speed,raw,wire)
    if !testing.expect(t,err==.None && n<N+64 && wire[0]==u8(Block_Mode.LZ)|COMPACT) {return}
    testing.expect_value(t,decode(nil,MDC2,wire[:n],out),Error.None)
    testing.expect_value(t,string(out),string(raw))

    // Exercise the history escape with and without both length escapes.
    for aligned in ([2]bool{false,true}) {
        for escaped in ([2]bool{false,true}) {
            body:[80]u8
            body[0]=2+u8(aligned)
            body[1]=3+2*u8(escaped)
            ext:=6-int(aligned)
            ll,ml:=0,8
            if escaped {
                ll,ml=63,71
                body[3],body[4]=0xf0,255
                if !aligned {body[3],body[5]=0,15}
            }
            write_size(body[ext:],N)
            at:=ext+int(body[1])
            end:=at+copy(body[at:],raw[:ll])
            block:=out[:N+ll+ml]
            copy(block[:N],raw[:N])
            if !testing.expect(t,decode_speed(body[:end],block,N,true)) {return}
            testing.expect_value(t,string(block[N:]),string(raw[:ll+ml]))
            for cut in 0..<end {testing.expect(t,!decode_speed(body[:cut],block,N,true))}
            for on_wire in ([?]int{0,1,N-1,N+ll+1,WINDOW+1}) {
                write_size(body[ext:],on_wire)
                testing.expect(t,!decode_speed(body[:end],block,N,true))
            }
        }
    }
}

@(test)
symbol_partitions_bound_every_substream :: proc(t:^testing.T) {
    d:Decoder
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    work:Huff_Work
    raw,buf,out:[8193]u8
    fill(raw[2048:4096],.Palette,151)
    fill(raw[4096:],.Random,71)
    for smallest in ([2]bool{false,true}) {
        packed:=pack_symbols(&work,raw[:],buf[:],1,smallest,true)
        if !testing.expect(t,len(packed)>3 && len(packed)<len(raw) && packed[0]==2) {return}
        mask:=packed[1]
        testing.expect(t,mask>0 && mask<128)
        // A single byte by itself is a valid RLE part. The frame fixes
        // the extent of the entire array, including the final part.
        wire:[len(raw)+1]u8
        wire[0]=u8(Block_Mode.Entropy)
        at:=1
        for n in ([?]int{0,len(raw),0,0,len(packed),0,0}) {
            at+=length_write(wire[at:],n)
        }
        at+=copy(wire[at:],packed)
        for cut in 0..<at {
            if !testing.expect_value(t,decode(&d,MDC2,wire[:cut],out[:]),Error.Corrupt) {return}
        }
        testing.expect_value(t,decode(&d,MDC2,wire[:at],out[:]),Error.None)
        testing.expect_value(t,string(out[:]),string(raw[:]))
        for bad in ([?]u8{0,128,255}) {
            packed[1]=bad
            _,ok:=unpack_symbols(d.mdc,packed,out[:])
            testing.expect(t,!ok)
        }
        packed[1]=mask
        _,ok:=unpack_symbols(d.mdc,packed,out[:])
        testing.expect(t,ok && string(out[:])==string(raw[:]))
    }
    // A part must be nonempty, fit its output extent, and use a single table.
    for bad in ([?][]u8{
        {2,8,0,4,5},{2,8,1,4},{2,8,129,0,4,5},{2,8,2,2,8,5},{2,8,255,255,127,1,2},
    }) {
        _,ok:=unpack_symbols(d.mdc,bad,out[:])
        testing.expect(t,!ok)
    }
}

@(test)
huffman_sort_covers_every_dominant_frequency_bucket :: proc(t:^testing.T) {
    d:Decoder
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    work:Huff_Work
    raw:=make([]u8,256<<10)
    encoded:=make([]u8,len(raw))
    out:=make([]u8,len(raw))
    defer {delete(raw);delete(encoded);delete(out)}
    for dominant in ([?]int{131072,163840,196608,229376,len(raw)-1,len(raw)}) {
        for &x,i in raw {x=0 if i<dominant else u8(1+i%255)}
        packed:=pack_symbols(&work,raw,encoded,1,true)
        _,ok:=unpack_symbols(d.mdc,packed,out)
        if !testing.expectf(t,ok && len(packed)<len(raw) && string(out)==string(raw),
            "dominant frequency %d",dominant) {return}
    }
}

@(test)
fixed_residuals_reconstruct_a_nearly_full_literal_block :: proc(t:^testing.T) {
    e:Encoder
    d:Decoder
    encoder_init(&e)
    defer encoder_destroy(&e)
    if !testing.expect_value(t,decoder_init(&d),Error.None) {return}
    defer decoder_destroy(&d)
    raw:=make([]u8,BLOCK_BYTES)
    wire:=make([]u8,bound(len(raw)))
    out:=make([]u8,len(raw))
    defer {delete(raw);delete(wire);delete(out)}
    _,error:=encode(&e,.Balanced,raw,wire)
    if !testing.expect_value(t,error,Error.None) {return}

    // A minimal match leaves only three bytes for both codes and an extension.
    middle:=BLOCK_BYTES/2+1
    state:=u32(913)
    for &v,i in raw {
        v=next_byte(&state)
        if i>=16 {v=raw[i-16]+(v&3)}
        if i>=middle && i<middle+3 {v=raw[i-1]}
    }
    e.mdc.sequences[0]={literals=u32(middle),length=3,distance=1}
    e.mdc.sequence_count=1
    streams:=build_symbols(e.mdc,raw,0)
    testing.expect(t,streams.literals==BLOCK_BYTES-3)
    n:=write_entropy(e.mdc,&streams,wire,raw,0,.Balanced)
    if !testing.expect(t,n>0 && wire[0]==u8(Block_Mode.Delta)|DELTA_16) {return}
    testing.expect_value(t,decode(&d,MDC2,wire[:n],out),Error.None)
    testing.expect_value(t,string(out),string(raw))
    for cut in ([?]int{1,n/2,n-2,n-1}) {
        testing.expect_value(t,decode(&d,MDC2,wire[:cut],out),Error.Corrupt)
    }
}
