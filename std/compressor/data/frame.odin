package data

import "base:intrinsics"

@(private) BLOCK_BYTES :: 128<<10
@(private) MAX_BYTES :: int(max(i32))
@(private) WINDOW_BITS :: 22
@(private) WINDOW :: (1<<WINDOW_BITS)-1
@(private) MIN_MATCH :: 3
@(private) SPEED_MIN :: 4

@(private)
Block_Mode :: enum u8 {Raw,LZ,Entropy,Delta,Planes=16}
// Flags follow the base mode. COMPACT packs commands, length bytes or
// residual groups, according to the mode. Transformed blocks start fresh.
// WORD_ROWS carries a column count, zero for variable-width records.
@(private) FILTERED :: u8(4)
@(private) COMPACT :: u8(8)
@(private) DELTA_16 :: u8(32)
@(private) WORD_ROWS :: u8(64)

// src in the format of the profile into dst, of at least bound bytes. Deterministic.
encode :: proc(e:^Encoder,profile:Profile,src,dst:[]u8) -> (size:int,error:Error) {
    if profile>.Ultra {return 0,.Unknown_Format}
    if len(src)>MAX_BYTES {return 0,.Too_Large}
    if len(dst)<bound(len(src)) {return 0,.Output_Too_Small}
    if len(src)==0 {return 0,.None}
    if buffers_overlap(src,dst) {return 0,.Corrupt}
    if e==nil {return 0,.Out_Of_Memory}
    if len(src)>=MIN_MATCH && e.mdc==nil {
        allocator:=e.allocator if e.allocator.procedure!=nil else context.allocator
        work,err:=new(Encode_Work,allocator)
        if err!=nil {return 0,.Out_Of_Memory}
        e^={allocator=allocator,mdc=work}
    }
    small:=profile==.Fast && len(src)<=16384
    if e.mdc!=nil && len(src)>=MIN_MATCH {
        if error:=encode_memory(e.mdc,len(src),profile,e.allocator);error!=.None {return 0,error}
        if small {
            n:=try_filter(e.mdc,profile,src,dst[:len(src)+1],true)
            if n>0 {return n,.None}
        }
        index_begin(e.mdc,len(src),profile)
    }
    for first:=0;first<len(src);first+=BLOCK_BYTES {
        last:=min(first+BLOCK_BYTES,len(src))
        header:=size
        if last<len(src) {size+=3}
        out:=dst[size:][:last-first+1]
        n:=encode_block(e.mdc,profile,src[:last],first,out)
        if n==0 {
            out[0]=u8(Block_Mode.Raw)
            n=1+copy(out[1:],src[first:last])
        }
        if last<len(src) {write_size(dst[header:],n)}
        size+=n
    }
    if small {return size,.None}
    return filter_blocks(e.mdc,profile,src,dst[:size]),.None
}

@(private)
read_size :: #force_inline proc "contextless" (src:[]u8) -> int {
    return int(src[0])|int(src[1])<<8|int(src[2])<<16
}

@(private)
write_size :: #force_inline proc "contextless" (dst:[]u8,n:int) {
    dst[0],dst[1],dst[2]=u8(n),u8(n>>8),u8(n>>16)
}

// Filter trials reuse the match index after the unfiltered frame has finished using
// its history. Each replacement shrinks in place and restores the original history on read.
@(private="file")
filter_blocks :: proc "contextless" (w:^Encode_Work,profile:Profile,src,dst:[]u8) -> int {
    at,out:=0,0
    for first:=0;first<len(src);first+=BLOCK_BYTES {
        last:=min(first+BLOCK_BYTES,len(src))
        n:=len(dst)-at
        if last<len(src) {
            n=read_size(dst[at:])
            at+=3
        }
        block:=dst[at:][:n]
        size:=try_filter(w,profile,src[first:last],block)
        if size==0 {size=n}
        if last<len(src) {
            write_size(dst[out:],size)
            out+=3
        }
        if out!=at {copy(dst[out:],block[:size])}
        out+=size
        at+=n
    }
    return out
}

@(private)
decode_mdc2 :: proc "contextless" (d:^Decoder,src,dst:[]u8) -> Error {
    if len(src)>bound(len(dst)) {return .Corrupt}
    if len(dst)==0 {return .None}
    if len(src)==0 || buffers_overlap(src,dst) {return .Corrupt}
    at:=0
    for first:=0;first<len(dst);first+=BLOCK_BYTES {
        last:=min(first+BLOCK_BYTES,len(dst))
        n:=len(src)-at
        if last<len(dst) {
            if n<3 {return .Corrupt}
            n=read_size(src[at:])
            at+=3
        }
        if n<1 || n>len(src)-at || n>last-first+1 {return .Corrupt}
        wire:=src[at:][:n]
        block:=dst[:last]
        start:=first
        filtered:=wire[0]&FILTERED!=0
        packed:=wire[0]&COMPACT!=0
        words:=wire[0]&WORD_ROWS!=0
        fixed:=wire[0]&DELTA_16!=0
        mode:=Block_Mode(wire[0]&~(FILTERED|COMPACT|DELTA_16|WORD_ROWS))
        columns:=0
        if words {
            if n<3 {return .Corrupt}
            columns=int(wire[1])
            if columns!=0 && (columns<2 || columns>4) {return .Corrupt}
            if filtered || (mode!=.Delta && mode!=.Entropy) || (last-first)%4!=0 {return .Corrupt}
            block=dst[first:last]
            start=0
        }
        if fixed && mode!=.Delta {return .Corrupt}
        if packed && mode==.Raw {return .Corrupt}
        body:=wire[2:] if words else wire[1:]
        f:Filter
        if filtered {
            if n<4 {return .Corrupt}
            if d==nil || d.mdc==nil {return .Out_Of_Memory}
            f={int(wire[1]),int(wire[2]&127),wire[2]&128!=0}
            planes_ok:=f.planes==1 || f.planes==2 || f.planes==3 || f.planes==4 || f.planes==16
            if f.stride>128 || !planes_ok ||
               (f.stride==0 && (f.planes==1 || f.second)) {return .Corrupt}
            block=dst[first:last]
            start=0
            if f.planes!=1 && (mode==.LZ || mode==.Planes) {
                block=d.mdc.symbols[:len(block)]
            }
            body=wire[3:]
        }
        switch mode {
        case .Raw:
            if filtered || len(body)!=last-first {return .Corrupt}
            copy(dst[first:last],body)
        case .Planes:
            if !filtered {return .Corrupt}
            if packed {
                if !unpack_widths(body,block) {return .Corrupt}
            } else if !read_planes(d.mdc,body,block,f.planes) {return .Corrupt}
        case .LZ:
            if !decode_speed(body,block,start,packed) {return .Corrupt}
        case .Entropy,.Delta:
            if d==nil || d.mdc==nil {return .Out_Of_Memory}
            if !decode_entropy(d.mdc,body,block,start,mode==.Delta,packed,fixed) {
                return .Corrupt
            }
        case: return .Corrupt
        }
        if words {
            if columns==0 {ungroup_words(block,d.mdc.symbols[:len(block)+4])}
            else {
                tmp:=d.mdc.symbols[:len(block)]
                copy(tmp,block)
                move_columns(tmp,block,columns,true)
            }
        }
        if filtered {
            if f.planes!=1 && mode!=.LZ && mode!=.Planes {
                tmp:=d.mdc.symbols[:len(block)]
                copy(tmp,block)
                block=tmp
            }
            undo_filter(block,dst[first:last],f)
        }
        at+=n
    }
    return .None
}

@(private="file")
buffers_overlap :: #force_inline proc "contextless" (a,b:[]u8) -> bool {
    ap,bp:=uintptr(raw_data(a)),uintptr(raw_data(b))
    if ap<=bp {return bp-ap<uintptr(len(a))}
    return ap-bp<uintptr(len(b))
}

@(private)
length_write :: #force_inline proc "contextless" (dst:[]u8,n:int) -> int {
    value:=n
    at:=0
    for value>=128 {
        dst[at]=u8(value)|128
        value>>=7
        at+=1
    }
    dst[at]=u8(value)
    return at+1
}

@(private)
length_read :: #force_inline proc "contextless" (src:[]u8,at:^int) -> int {
    value:=0
    for shift in 0..<4 {
        if at^>=len(src) {return -1}
        byte:=int(src[at^])
        at^+=1
        value|=(byte&127)<<uint(7*shift)
        if byte<128 {
            if shift!=0 && byte==0 {return -1}
            return value
        }
    }
    return -1
}

@(private)
length_size :: #force_inline proc "contextless" (n:int) -> int {
    return 1+int(n>=128)+int(n>=1<<14)+int(n>=1<<21)
}

// The sign test covers every vector read and write, including the speculative
// tail. A short distance must supply the whole match or a complete first vector.
@(private)
copy_short_sequence :: #force_inline proc "contextless" (dst,literals:[]u8,
    out,lit,ll,ml,distance,rep:int,$PADDED,$DELTA:bool) -> bool #no_bounds_check {
    at:=out+ll
    from:=at-distance
    cap:=16 if PADDED else 32
    fast:=(len(dst)-64-at)|(cap-ll)|(64-ml)|(distance-min(ml,16))|from
    when !PADDED {fast|=len(literals)-32-lit}
    when DELTA {fast|=(rep-ll)|(out-rep)}
    if fast>=0 {
        when DELTA {
            add16(raw_data(dst),raw_data(literals),out,lit,rep)
        } else {
            copy16(&dst[out],&literals[lit])
            when !PADDED {copy16(&dst[out+16],&literals[lit+16])}
        }
        copy16(&dst[at],&dst[from])
        copy16(&dst[at+16],&dst[from+16])
        if ml>32 {
            copy16(&dst[at+32],&dst[from+32])
            copy16(&dst[at+48],&dst[from+48])
        }
        return true
    }
    return false
}

@(private)
copy_sequence_tail :: #force_no_inline proc "contextless" (dst,literals:[]u8,
    out,lit,ll,ml,distance,rep:int,$PADDED,$DELTA:bool) -> bool #no_bounds_check {
    at:=out+ll
    invalid:=(len(dst)-at-ml)|(distance-1)|(at-distance)
    when !PADDED {invalid|=len(literals)-lit-ll}
    if invalid<0 {return false}
    when DELTA {
        add_literals(dst,literals,out,lit,ll,rep)
    } else {
        if ll>0 {
            if ll<=16 && len(dst)-out>=16 && (PADDED || len(literals)-lit>=16) {
                copy16(&dst[out],&literals[lit])
            } else {
                intrinsics.mem_copy_non_overlapping(&dst[out],&literals[lit],ll)
            }
        }
    }
    copy_match(dst,at,distance,ml)
    return true
}

@(private)
Bytes16 :: #simd[16]u8

// The last distance bytes of the preceding vector, repeated to fill a vector.
@(private)
SHORT_MATCH_ORDER :: [15]Bytes16{
    {15,15,15,15,15,15,15,15,15,15,15,15,15,15,15,15},
    {14,15,14,15,14,15,14,15,14,15,14,15,14,15,14,15},
    {13,14,15,13,14,15,13,14,15,13,14,15,13,14,15,13},
    {12,13,14,15,12,13,14,15,12,13,14,15,12,13,14,15},
    {11,12,13,14,15,11,12,13,14,15,11,12,13,14,15,11},
    {10,11,12,13,14,15,10,11,12,13,14,15,10,11,12,13},
    {9,10,11,12,13,14,15,9,10,11,12,13,14,15,9,10},
    {8,9,10,11,12,13,14,15,8,9,10,11,12,13,14,15},
    {7,8,9,10,11,12,13,14,15,7,8,9,10,11,12,13},
    {6,7,8,9,10,11,12,13,14,15,6,7,8,9,10,11},
    {5,6,7,8,9,10,11,12,13,14,15,5,6,7,8,9},
    {4,5,6,7,8,9,10,11,12,13,14,15,4,5,6,7},
    {3,4,5,6,7,8,9,10,11,12,13,14,15,3,4,5},
    {2,3,4,5,6,7,8,9,10,11,12,13,14,15,2,3},
    {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,1},
}

@(private="file")
copy_short_match :: #force_inline proc "contextless" (dst:[]u8,at,distance:int) #no_bounds_check {
    orders:=SHORT_MATCH_ORDER
    previous:=intrinsics.unaligned_load((^Bytes16)(&dst[at-16]))
    tiled:=intrinsics.simd_runtime_swizzle(previous,orders[distance-1])
    intrinsics.unaligned_store((^Bytes16)(&dst[at]),tiled)
}

@(private)
copy_match :: #force_inline proc "contextless" (dst:[]u8,at,distance,count:int) #no_bounds_check {
    from:=at-distance
    if count<=16 && len(dst)-at>=16 {
        if distance>=16 {
            copy16(&dst[at],&dst[from])
            return
        }
        if at>=16 {
            copy_short_match(dst,at,distance)
            return
        }
    }
    if count<=32 && distance>=16 && len(dst)-at>=32 {
        copy16(&dst[at],&dst[from])
        if count>16 {copy16(&dst[at+16],&dst[from+16])}
        return
    }
    if count<=64 && distance>=8 && len(dst)-at>=count+7 {
        if distance>=16 && len(dst)-at>=count+15 {
            for i:=0;i<count;i+=16 {copy16(&dst[at+i],&dst[from+i])}
        } else {
            for i:=0;i<count;i+=8 {copy8(&dst[at+i],&dst[from+i])}
        }
        return
    }
    if distance>=count {
        intrinsics.mem_copy_non_overlapping(&dst[at],&dst[from],count)
        return
    }
    if distance<=8 && distance&(distance-1)==0 {
        word:u64
        switch distance {
        case 1: word=u64(dst[from])*0x0101010101010101
        case 2: word=u64(intrinsics.unaligned_load((^u16)(&dst[from])))*0x0001000100010001
        case 4: word=u64(intrinsics.unaligned_load((^u32)(&dst[from])))*0x0000000100000001
        case 8: word=intrinsics.unaligned_load((^u64)(&dst[from]))
        }
        i:=0
        for ;i+8<=count;i+=8 {intrinsics.unaligned_store((^u64)(&dst[at+i]),word)}
        for ;i<count;i+=1 {dst[at+i]=dst[at+i-distance]}
        return
    }
    for filled:=0;filled<count; {
        n:=min(distance+filled,count-filled)
        intrinsics.mem_copy_non_overlapping(&dst[at+filled],&dst[from],n)
        filled+=n
    }
}

@(private="file")
copy16 :: #force_inline proc "contextless" (dst,src:^u8) {
    word:=intrinsics.unaligned_load((^Bytes16)(src))
    intrinsics.unaligned_store((^Bytes16)(dst),word)
}

@(private="file")
copy8 :: #force_inline proc "contextless" (dst,src:^u8) {
    word:=intrinsics.unaligned_load((^u64)(src))
    intrinsics.unaligned_store((^u64)(dst),word)
}
