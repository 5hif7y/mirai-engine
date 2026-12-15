package data

import "base:intrinsics"
import "core:mem"

@(private) MIN_HUFF :: 32
@(private) Offsets :: [3]u32
@(private) INITIAL_OFFSETS :: Offsets{1,4,8}
@(private) ALIGN_BITS :: 4
@(private) OFFSET_NORMAL :: 3+WINDOW_BITS
@(private) DICTIONARY_SIZE :: 16
@(private) OFFSET_DICT :: OFFSET_NORMAL+WINDOW_BITS-ALIGN_BITS
@(private) OFFSET_WORDS :: OFFSET_DICT+DICTIONARY_SIZE
@(private) OFFSET_OCTETS :: OFFSET_WORDS+WINDOW_BITS-2
@(private) OFFSET_CLASSES :: OFFSET_OCTETS+WINDOW_BITS-3
@(private) Offset_Dictionary :: struct {
    distances:[DICTIONARY_SIZE]u32,
    count:int,
    lookup:[]u16,
    words,octets,vectors:int,
}

@(private)
Decode_Work :: struct {
    // Two codes cost at least three output bytes. Extensions cost at least
    // seven other bytes apiece. A full block leaves room for vector padding.
    symbols:[BLOCK_BYTES+BLOCK_BYTES/LITERAL_ESCAPE+32]u8,
    table:[1<<HUF_LOOKUP]u16,
}

@(private)
Stream :: enum {Tag,Offset,Literal,Length}

@(private)
Symbol_Cost :: [Stream][256]u16

@(private)
LITERAL_ESCAPE :: 7

@(private)
MATCH_ESCAPE :: 31+MIN_MATCH

@(private)
literal_code :: #force_inline proc "contextless" (n:int) -> int {
    return min(n,LITERAL_ESCAPE)
}

@(private)
match_code :: #force_inline proc "contextless" (n:int) -> int {
    return min(n,MATCH_ESCAPE)-MIN_MATCH
}

@(private)
high_bit :: #force_inline proc "contextless" (n:int) -> int {
    return 31-int(intrinsics.count_leading_zeros(u32(n)))
}

// Dropping low zero bits also splits the histogram. Require half of the
// distances to be words, then half the words to be vectors or two thirds
// of them to be eight-byte multiples before selecting that finer grid.
@(private="file")
count_alignment :: #force_inline proc "contextless" (dict:^Offset_Dictionary,d:u32) {
    word:=int(d&3==0)
    dict.words+=2*word-1
    octet:=int(d&7==0)
    dict.octets+=3*octet-2*word
    dict.vectors+=2*int(d&15==0)-word
}

@(private="file")
alignment :: #force_inline proc "contextless" (d:u32,dict:^Offset_Dictionary) -> int {
    if d&15==0 && (dict==nil || dict.vectors>=0) {return ALIGN_BITS}
    if d&7==0 && (dict==nil || dict.octets>=0 && dict.vectors<0) {return 3}
    if d&3==0 && (dict==nil || dict.words>=0) {return 2}
    return 0
}

@(private="file")
offset_base :: #force_inline proc "contextless" (shift:int) -> int {
    return OFFSET_NORMAL if shift==ALIGN_BITS else OFFSET_OCTETS if shift==3 else
           OFFSET_WORDS if shift==2 else 3
}

@(private="file")
offset_shift :: #force_inline proc "contextless" (slot:int) -> int {
    if slot>=OFFSET_OCTETS {return 3}
    if slot>=OFFSET_WORDS {return 2}
    if slot>=OFFSET_NORMAL && slot<OFFSET_DICT {return ALIGN_BITS}
    return 0
}

@(private)
offset_code :: #force_inline proc "contextless" (reps:Offsets,distance:u32,
    dict:^Offset_Dictionary=nil) -> int {
    if distance==reps[0] {return 0}
    if distance==reps[1] {return 1}
    if distance==reps[2] {return 2}
    if dict!=nil {
        key:=dict.lookup[distance]
        if key!=0 {return int(key)}
    }
    shift:=alignment(distance,dict)
    return offset_base(shift)+high_bit(int(distance>>uint(shift)))
}

@(private)
offset_width :: #force_inline proc "contextless" (slot:int) -> int {
    if slot<OFFSET_NORMAL {return max(0,slot-3)}
    if slot<OFFSET_DICT {return slot-OFFSET_NORMAL}
    if slot>=OFFSET_OCTETS {return slot-OFFSET_OCTETS}
    return max(0,slot-OFFSET_WORDS)
}

@(private)
offset_push :: #force_inline proc "contextless" (reps:Offsets,slot:int,distance:u32) -> Offsets {
    return {
        distance,
        reps[0] if slot!=0 else reps[1],
        reps[1] if slot>1 else reps[2],
    }
}

@(private)
pack_simple :: proc "contextless" (w:^Huff_Work,src,dst:[]u8,saving:int,
    smallest:=false) -> []u8 {
    if len(src)<MIN_HUFF {return src}
    if len(src)<96 {
        for b in src[1:] {if b!=src[0] {return src}}
        return src[:1]
    }
    log:=u32(9 if len(src)<4096 else 11)
    n,err:=huf_compress(w,src,dst,log,smallest)
    return dst[:n] if err==.None && n>0 && n<=len(src)-saving else src
}

@(private)
unpack_simple :: proc "contextless" (w:^Decode_Work,src,dst:[]u8) -> ([]u8,bool) {
    if len(src)==len(dst) {return src,true}
    if len(src)==0 || len(src)>len(dst) || len(dst)<MIN_HUFF {return nil,false}
    if len(src)==1 {
        value:=src[0]
        for &byte in dst {byte=value}
        return dst,true
    }
    return dst,huf_decompress(w,src,dst)
}

@(private="file")
offset_dictionary :: proc "contextless" (w:^Encode_Work) -> (dict:Offset_Dictionary) {
    seqs:=w.sequences[:w.sequence_count]
    reps:=INITIAL_OFFSETS
    for s in seqs {
        slot:=offset_code(reps,s.distance)
        if slot>=3 {
            w.offset_counts[s.distance]+=1
            count_alignment(&dict,s.distance)
        }
        reps=offset_push(reps,slot,s.distance)
    }
    dict.lookup=w.offset_counts
    scores:[len(dict.distances)]int
    for s in seqs {
        count:=int(w.offset_counts[s.distance])
        if count==0 {continue}
        w.offset_counts[s.distance]=0
        score:=(count-1)*max(0,high_bit(int(s.distance))-1)
        if score<32 {continue}
        for old,i in scores {
            if score<=old {continue}
            for j:=len(scores)-1;j>i;j-=1 {
                scores[j]=scores[j-1]
                dict.distances[j]=dict.distances[j-1]
            }
            scores[i]=score
            dict.distances[i]=s.distance
            dict.count=min(dict.count+1,len(scores))
            break
        }
    }
    return dict
}

@(private)
Entropy_Streams :: struct {
    literals,length_bytes,offset_bytes:int,
    dictionary:Offset_Dictionary,
}

@(private)
Symbol_Writer :: struct {
    streams:Entropy_Streams,
    length_at:int,
    distances:Bit_Writer,
    reps:Offsets,
    pos,count:int,
}

@(private)
symbol_writer :: #force_inline proc "contextless" (w:^Encode_Work,first:int) -> Symbol_Writer {
    return {distances={bytes=raw_data(w.offset_bits[:])},
        reps=INITIAL_OFFSETS,pos=first}
}

@(private)
symbol_write :: #force_inline proc "contextless" (w:^Encode_Work,b:^Symbol_Writer,src:[]u8,
    ll,ml:int,distance:u32,$DICTIONARY:bool) #no_bounds_check {
    l,m:=literal_code(ll),match_code(ml)
    slot:=0
    when DICTIONARY {
        slot=offset_code(b.reps,distance,&b.streams.dictionary)
        if slot>=3 && (slot<OFFSET_DICT || slot>=OFFSET_WORDS) {
            width:=offset_width(slot)
            shift:=offset_shift(slot)
            bit_write(&b.distances,int(distance>>uint(shift))-(1<<uint(width)),width)
        }
    } else {
        dict:=&b.streams.dictionary
        count_alignment(dict,distance)
        shift:=alignment(distance,dict)
        d:=int(distance>>uint(shift))
        width:=high_bit(d)
        normal:=width+offset_base(shift)
        slot=2 if b.reps[2]==distance else normal
        if b.reps[1]==distance {slot=1}
        if b.reps[0]==distance {slot=0}
        if slot<3 {width=0}
        bit_write(&b.distances,d&((1<<uint(width))-1),width)
    }
    w.tags[b.count]=u8(l<<5|m)
    w.offsets[b.count]=u8(slot)
    b.count+=1
    if ll>=LITERAL_ESCAPE {
        b.length_at+=length_write(w.length_extra[b.length_at:],ll-LITERAL_ESCAPE)
    }
    if ml>=MATCH_ESCAPE {
        b.length_at+=length_write(w.length_extra[b.length_at:],ml-MATCH_ESCAPE)
    }
    b.reps=offset_push(b.reps,slot,distance)
    if ll<=16 && b.pos<=len(src)-16 {
        word:=intrinsics.unaligned_load((^Bytes16)(&src[b.pos]))
        intrinsics.unaligned_store((^Bytes16)(&w.literals[b.streams.literals]),word)
    } else {
        copy(w.literals[b.streams.literals:],src[b.pos:][:ll])
    }
    b.streams.literals+=ll
    b.pos+=ll+ml
}

@(private)
symbol_finish :: #force_inline proc "contextless" (w:^Encode_Work,b:^Symbol_Writer,
    src:[]u8) -> Entropy_Streams {
    w.sequence_count=b.count
    b.streams.literals+=copy(w.literals[b.streams.literals:],src[b.pos:])
    b.streams.length_bytes=b.length_at
    b.streams.offset_bytes=bit_finish(&b.distances)
    return b.streams
}

@(private)
dictionary_index :: proc "contextless" (dict:^Offset_Dictionary,$SET:bool) {
    for d,i in dict.distances[:dict.count] {
        dict.lookup[d]=u16(OFFSET_DICT+i) if SET else 0
    }
}

@(private)
build_symbols :: proc "contextless" (w:^Encode_Work,src:[]u8,first:int) -> Entropy_Streams {
    writer:=symbol_writer(w,first)
    writer.streams.dictionary=offset_dictionary(w)
    dictionary_index(&writer.streams.dictionary,true)
    defer dictionary_index(&writer.streams.dictionary,false)
    for s in w.sequences[:w.sequence_count] {
        symbol_write(w,&writer,src,int(s.literals),int(s.length),s.distance,true)
    }
    return symbol_finish(w,&writer,src)
}

@(private)
literal_deltas :: proc "contextless" (w:^Encode_Work,src:[]u8,
    first,count,literals:int,$FIXED:bool) {
    out,lit:=first,0
    rep:=16 if FIXED else int(INITIAL_OFFSETS[0])
    for sequence in w.sequences[:count] {
        n:=int(sequence.literals)
        subtract_literals(w.delta[lit:][:n],src,out,rep)
        lit+=n
        out+=n+int(sequence.length)
        when !FIXED {rep=int(sequence.distance)}
    }
    subtract_literals(w.delta[lit:literals],src,out,rep)
}

@(private)
write_entropy :: proc "contextless" (w:^Encode_Work,streams:^Entropy_Streams,dst:[]u8,
    src:[]u8,first:int,profile:Profile,refine:=false,required:^int=nil) -> int {
    literal_bytes:=streams.literals
    length_bytes,offset_bytes:=streams.length_bytes,streams.offset_bytes
    dict:=&streams.dictionary
    count:=w.sequence_count
    smallest:=profile==.Ultra
    split:=profile!=.Fast
    tags:=pack_symbols(&w.huff,w.tags[:count],w.packed[:count],1,smallest,split)
    offsets:=pack_symbols(&w.huff,w.offsets[:count],
        w.packed[count:][:count],1,smallest,split)
    saving:=max(1,literal_bytes/(16 if profile==.Balanced else 50))
    literals:=pack_symbols(&w.huff,w.literals[:literal_bytes],
        w.packed[2*count:][:literal_bytes],saving,smallest,split)
    mode:=Block_Mode.Entropy
    fixed:=false
    if profile!=.Fast && literal_bytes>=MIN_HUFF && count>0 {
        // A live sequence covers at least three bytes. Unused sequence slots
        // can therefore hold a residual byte for every remaining literal.
        w.delta=mem.slice_to_bytes(w.sequences[count:])[:literal_bytes]
        literal_deltas(w,src,first,count,literal_bytes,false)
        // Every offset uses at most 21 bits for at least three matched bytes.
        // Unused offset space therefore holds a full candidate literal stream.
        spare:=w.offset_bits[offset_bytes:][:literal_bytes]
        delta:=pack_symbols(&w.huff,w.delta[:literal_bytes],spare,saving,smallest,split)
        // A dependent add costs a pass over the literals. Fixed-stride
        // prediction also spends that pass on long, high-entropy runs.
        if len(delta)+literal_bytes/(14 if profile==.Balanced else 200)<len(literals) {
            literals,mode=delta,.Delta
            spare=w.packed[2*count:][:literal_bytes]
        }
        if (refine || profile==.Balanced) && literal_bytes>=512 &&
           len(literals)>literal_bytes/2 {
            literal_deltas(w,src,first,count,literal_bytes,true)
            vector:=pack_symbols(&w.huff,w.delta[:literal_bytes],spare,saving,smallest,split)
            if len(vector)+literal_bytes/(100 if smallest else 5)<len(literals) {
                literals,mode,fixed=vector,.Delta,true
            }
        }
    }
    lengths:=w.length_extra[:length_bytes]
    // Extensions cover at least seven source bytes each. Their packed copy
    // therefore fits beside the originals in the one-third block reserved for lengths.
    if length_bytes>=64 {
        space:=w.length_extra[length_bytes:]
        saving:=length_size(length_bytes)+1
        if profile!=.Ultra {saving=max(saving,length_bytes/8)}
        lengths=pack_symbols(&w.huff,lengths,space[:length_bytes],saving,smallest)
    }
    header:=[?]int{count,literal_bytes,len(tags),len(offsets),len(literals),dict.count,length_bytes}
    size:=1+len(tags)+len(offsets)+len(literals)+len(lengths)+offset_bytes
    if len(lengths)<length_bytes {size+=length_size(len(lengths))}
    for n in header {size+=length_size(n)}
    for d in dict.distances[:dict.count] {size+=length_size(int(d))}
    if required!=nil {required^=size}
    if size>=len(dst) {return 0}
    dst[0]=u8(mode)
    if fixed {dst[0]|=DELTA_16}
    at:=1
    for n in header {at+=length_write(dst[at:],n)}
    if len(lengths)<length_bytes {
        dst[0]|=PACKED_LENGTHS
        at+=length_write(dst[at:],len(lengths))
    }
    for d in dict.distances[:dict.count] {at+=length_write(dst[at:],int(d))}
    at+=copy(dst[at:],tags)
    at+=copy(dst[at:],offsets)
    at+=copy(dst[at:],literals)
    at+=copy(dst[at:],lengths)
    return at+copy(dst[at:],w.offset_bits[:offset_bytes])
}

@(private="file")
Bit_Writer :: struct {bytes:[^]u8,at,width:int,value:u32}

@(private="file")
bit_write :: #force_inline proc "contextless" (w:^Bit_Writer,value,width:int) #no_bounds_check {
    combined:=w.value|u32(value)<<uint(w.width)
    total:=w.width+width
    intrinsics.unaligned_store((^u32le)(&w.bytes[w.at]),u32le(combined))
    w.at+=total>>3
    w.value=combined>>uint(total&~7)
    w.width=total&7
}

@(private="file")
bit_finish :: proc "contextless" (w:^Bit_Writer) -> int {
    if w.width==0 {return w.at}
    w.bytes[w.at]=u8(w.value)
    return w.at+1
}

@(private="file")
bit_end :: #force_inline proc "contextless" (bits:[]u8,at:int) -> bool {
    if (at+7)/8!=len(bits) {return false}
    return at&7==0 || bits[len(bits)-1]>>uint(at&7)==0
}

@(private)
decode_entropy :: proc "contextless" (w:^Decode_Work,src,dst:[]u8,
    first:int,delta,packed,fixed:bool) -> bool {
    at:=0
    count:=length_read(src,&at)
    raw:=length_read(src,&at)
    nt,no,nl:=length_read(src,&at),length_read(src,&at),length_read(src,&at)
    dict:Offset_Dictionary
    dict.count=length_read(src,&at)
    length_bytes:=length_read(src,&at)
    wire_length:=length_bytes
    if packed {
        wire_length=length_read(src,&at)
        if wire_length<1 || wire_length>=length_bytes {return false}
    }
    if dict.count<0 || dict.count>len(dict.distances) {return false}
    for &distance in dict.distances[:dict.count] {
        value:=length_read(src,&at)
        if value<=0 || value>WINDOW {return false}
        distance=u32(value)
    }
    extent:=len(dst)-first
    if count<0 || raw<0 || count>(extent-raw)/MIN_MATCH || raw>extent ||
       nt<0 || no<0 || nl<0 || length_bytes<0 || nt+no+nl+wire_length>len(src)-at {return false}
    if count==0 {
        if delta || packed || length_bytes!=0 || nt!=0 || no!=0 ||
           raw!=extent || at+nl!=len(src) {return false}
        literals,ok:=unpack_symbols(w,src[at:],dst[first:])
        if ok && nl==raw {copy(dst[first:],literals)}
        return ok
    }
    if length_bytes>(extent-MIN_MATCH*count)/LITERAL_ESCAPE {return false}
    storage:=w.symbols[:]
    meta:=storage[raw:]
    tags,a:=unpack_symbols(w,src[at:][:nt],meta[:count])
    if !a {return false}
    at+=nt
    offsets,b:=unpack_symbols(w,src[at:][:no],meta[count:][:count])
    if !b {return false}
    at+=no
    literals,c:=unpack_symbols(w,src[at:][:nl],storage[:raw])
    if !c {return false}
    if nl==raw {copy(storage,literals)}
    lengths:=meta[2*count:][:length_bytes+1]
    at+=nl
    if packed {
        _,ok:=unpack_symbols(w,src[at:][:wire_length],lengths[:length_bytes])
        if !ok {return false}
    } else {
        copy(lengths,src[at:][:wire_length])
    }
    lengths[length_bytes]=128 // A missing extension enters the checked reader.
    offset_at:=(at+wire_length)*8
    if delta {
        return execute_entropy(tags,offsets,storage,lengths,src,raw,offset_at,
            dst,first,&dict,true,fixed)
    }
    return execute_entropy(tags,offsets,storage,lengths,src,raw,offset_at,
        dst,first,&dict,false,false)
}

@(private="file")
execute_entropy :: proc "contextless" (tags,offsets,literals,lengths,offset_bits:[]u8,
    literal_end,offset_start:int,dst:[]u8,first:int,dict:^Offset_Dictionary,$DELTA:bool,fixed:bool,
) -> bool #no_bounds_check {
    length_at:=0
    length_end:=len(lengths)-1
    offset_at:=offset_start
    // An unused slot has a zero base and is rejected by the distance check.
    // The low word holds the extra bit count, alignment shift and mask.
    slots:[256]u64
    #assert(OFFSET_CLASSES<=len(slots))
    for distance,i in INITIAL_OFFSETS {slots[i]=u64(distance)<<32}
    #unroll for i in 3..<OFFSET_CLASSES-DICTIONARY_SIZE {
        slot:=i if i<OFFSET_DICT else i+DICTIONARY_SIZE
        shift:=offset_shift(slot)
        width:=offset_width(slot)
        base:=u64(1)<<uint(width+shift)
        mask:=base-(1<<uint(shift))
        slots[slot]=base<<32|mask<<8|u64(shift)<<5|u64(width)
    }
    for distance,i in dict.distances[:dict.count] {slots[OFFSET_DICT+i]=u64(distance)<<32}
    lit,out:=0,first
    for token,i in tags {
        literal,match:=int(token>>5),int(token&31)+MIN_MATCH
        slot:=int(offsets[i])
        escape:=int(literal==LITERAL_ESCAPE)
        short_len:=int(lengths[length_at])*escape
        literal+=short_len
        if short_len>=128 {
            extra:=length_read(lengths[:length_end],&length_at)
            if extra<0 {return false}
            literal=LITERAL_ESCAPE+extra
        } else {
            length_at+=escape
        }
        if match==MATCH_ESCAPE {
            extra:=length_read(lengths[:length_end],&length_at)
            if extra<0 {return false}
            match+=extra
        }
        code:=slots[slot]
        distance:=u32(code>>32)
        width:=uint(code&31)
        // The validated header precedes the bits. Clamp even a corrupt cursor
        // to a complete word, then require an exact final bit count.
        byte:=min(offset_at>>3,len(offset_bits)-4)
        word:=u32(intrinsics.unaligned_load((^u32le)(&offset_bits[byte])))
        extra:=word>>uint((offset_at-byte*8)&31)
        distance|=(extra<<uint(code>>5&7))&(u32(code)>>8)
        offset_at+=int(width)
        rep:=16 if fixed else int(slots[0]>>32)
        slots[2]=slots[1] if slot>1 else slots[2]
        slots[1]=slots[0] if slot!=0 else slots[1]
        slots[0]=u64(distance)<<32
        if !copy_short_sequence(dst,literals,out,lit,literal,match,int(distance),rep,DELTA) {
            if !copy_sequence_tail(dst,literals,out,lit,literal,match,int(distance),rep,DELTA) {
                return false
            }
        }
        lit+=literal
        out+=literal+match
    }
    if length_at!=length_end || !bit_end(offset_bits,offset_at) ||
       literal_end-lit!=len(dst)-out {return false}
    when DELTA {
        add_literals(dst,literals,out,lit,literal_end-lit,16 if fixed else int(slots[0]>>32))
    } else {
        copy(dst[out:],literals[lit:literal_end])
    }
    return true
}

@(private)
subtract_literals :: #force_inline proc "contextless" (dst,src:[]u8,
    start,rep:int) #no_bounds_check {
    out:=0
    for ;start+out<rep && out<len(dst);out+=1 {dst[out]=src[start+out]}
    for ;out+16<=len(dst);out+=16 {
        lit:=intrinsics.unaligned_load((^Bytes16)(&src[start+out]))
        prev:=intrinsics.unaligned_load((^Bytes16)(&src[start+out-rep]))
        intrinsics.unaligned_store((^Bytes16)(&dst[out]),lit-prev)
    }
    for ;out<len(dst);out+=1 {dst[out]=src[start+out]-src[start+out-rep]}
}

@(private)
add16 :: #force_inline proc "contextless" (dst,src:[^]u8,out,lit,rep:int) {
    residual:=intrinsics.unaligned_load((^Bytes16)(&src[lit]))
    reference:=intrinsics.unaligned_load((^Bytes16)(&dst[out-rep]))
    intrinsics.unaligned_store((^Bytes16)(&dst[out]),residual+reference)
}

@(private)
add_literals :: proc "contextless" (dst,src:[]u8,out,lit,count,rep:int) #no_bounds_check {
    i:=0
    for ;out+i<rep && i<count;i+=1 {dst[out+i]=src[lit+i]}
    if rep>=16 {
        // Intermediate runs may use the same bounded vector tail as match copies.
        limit:=count-15
        if out+count+15<=len(dst) && lit+count+15<=len(src) {limit=count}
        for ;i<limit;i+=16 {add16(raw_data(dst),raw_data(src),out+i,lit+i,rep)}
    }
    for ;i<count;i+=1 {dst[out+i]=src[lit+i]+dst[out+i-rep]}
}
