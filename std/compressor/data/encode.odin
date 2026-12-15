package data

import "base:intrinsics"
import "base:runtime"
import "core:mem"

@(private="file") HASH_BITS :: 19
// Slide the chains in batches, retaining the whole window before indexing a block.
@(private="file") CHAIN_STEP :: 4*BLOCK_BYTES
@(private="file") CHAIN_SIZE :: WINDOW+1+CHAIN_STEP
#assert((WINDOW+1)%BLOCK_BYTES==0)
@(private="file") SEARCH_LENGTH :: 96
@(private) COST_UNIT :: 16

@(private)
Sequence :: bit_field u64 {
    literals:u32 | 20,
    length:u32   | 20,
    distance:u32 | 24,
}

@(private="file")
Path :: struct {
    length,literals:u32,
    reps:Offsets,
}

// A pending literal run carries its own predictor until a match ends it.
// A cheaper match reaching the same position need not win the next tag.
@(private="file")
Arrival :: struct {
    cost:u32,
    literals:u32,
    reps:Offsets,
}

@(private="file")
ARRIVALS :: 6

// Short matches reach at most SEARCH_LENGTH ahead. Longer ones end the
// search at once and jump to their last thirteen endpoints, all in distinct slots.
@(private="file")
Frontier :: struct {
    costs:[]u32,
    paths:[128]Path,
}

@(private)
Encode_Work :: struct {
    head:[]u32,
    hash_shift:uint,
    origin:int,
    previous,long_previous:[]u32,
    decisions:[]Sequence,
    sequences:[]Sequence,
    sequence_count:int,
    scratch:[]u8,
    tags,offsets,literals,delta,length_extra,offset_bits,packed,filtered:[]u8,
    huff:Huff_Work,
    offset_counts:[]u16,
}

@(private)
Match :: struct {length,distance:int}

@(private="file")
hash_bits :: #force_inline proc "contextless" (size:int,profile:Profile) -> int {
    if profile==.Balanced {return clamp(high_bit(size)+1,6,19)}
    // A pair of two-byte heads per bucket must fit beside the symbol streams.
    if profile==.Fast {return clamp(high_bit(size-1),5,15)}
    if profile==.Speed {return 16 if size>131072 else clamp(high_bit(size),6,15)}
    return clamp(high_bit(size),6,HASH_BITS)
}

@(private="file")
index_words :: #force_inline proc "contextless" (size:int,profile:Profile) -> int {
    count:=1<<uint(hash_bits(size,profile))
    if profile==.Balanced {return count+count/2}
    return count*2 if size>65536 else count
}

@(private)
encode_memory :: proc(w:^Encode_Work,size:int,profile:Profile,a:runtime.Allocator) -> Error {
    n:=1<<uint(max(6,high_bit(min(size,BLOCK_BYTES)-1)+1))
    speed:=profile==.Speed
    need:=3*n+n/16+16 if speed else 5*n+24
    if len(w.scratch)<need {
        buf,err:=mem.alloc_bytes_non_zeroed(need,16,a)
        if err!=nil || buf==nil {return .Out_Of_Memory}
        delete(w.scratch,a)
        w.scratch=buf
    }
    buf:=w.scratch
    w.filtered=buf[:n]
    w.literals=buf[n:2*n+16]
    buf=buf[2*n+16:]
    w.packed=buf[:n]
    if speed {
        // A match pays for four command bytes and up to three offset bytes.
        // Without far offsets only length escapes use the second half (one
        // per 63 bytes), leaving the rest available for wide commands.
        w.length_extra=buf[n/2:n]
        w.delta=buf[n/2+n/32:n+n/16]
    } else {
        w.tags=buf[n:][:n/3]
        w.offsets=buf[n+n/3:][:n/3]
        w.length_extra=buf[n+2*(n/3):2*n]
        w.offset_bits=buf[2*n:3*n+8]
        w.delta=w.offset_bits
    }
    grow_scratch(&w.head,index_words(size,profile),a) or_return
    if profile==.Fast || profile==.Speed {return .None}
    grow_scratch(&w.sequences,n/MIN_MATCH+1,a) or_return
    grow_scratch(&w.offset_counts,min(size,WINDOW+1),a) or_return
    if profile==.Ultra {
        entries:=(size+1)/2 if size<=65536 else min(size,CHAIN_SIZE)
        grow_scratch(&w.previous,entries,a) or_return
        grow_scratch(&w.long_previous,entries,a) or_return
        grow_scratch(&w.decisions,min(size,BLOCK_BYTES)+1,a) or_return
    }
    return .None
}

@(private="file")
grow_scratch :: proc(buf:^[]$T,count:int,a:runtime.Allocator) -> Error {
    if len(buf^)>=count {return .None}
    next,error:=make([]T,count,a)
    if error!=nil {return .Out_Of_Memory}
    delete(buf^,a)
    buf^=next
    return .None
}

@(private)
index_begin :: proc "contextless" (w:^Encode_Work,size:int,profile:Profile) {
    w.origin=0
    w.hash_shift=uint(32-hash_bits(size,profile))
    intrinsics.mem_zero(raw_data(w.head),index_words(size,profile)*size_of(u32))
}

@(private)
encode_block :: proc "contextless" (w:^Encode_Work,profile:Profile,src:[]u8,first:int,
    dst:[]u8) -> int {
    if len(src)-first<MIN_MATCH {return 0}
    if profile==.Speed || profile==.Fast && len(src)<2048 {
        return write_speed(w,src,first,dst)
    }
    streams:Entropy_Streams
    if profile==.Fast {
        streams=parse_fast(w,src,first)
    } else if profile==.Balanced {
        parse_balanced(w,src,first)
        streams=build_symbols(w,src,first)
    } else {
        if len(src)<=65536 {return encode_ultra(w,src,first,dst,u16)}
        return encode_ultra(w,src,first,dst,u32)
    }
    return write_entropy(w,&streams,dst,src,first,profile)
}

// The final indexed position has at least three bytes left, so its one-based
// index fits in sixteen bits for the entire 64 KiB range.
@(private="file")
encode_ultra :: proc "contextless" (w:^Encode_Work,src:[]u8,first:int,dst:[]u8,$T:typeid) -> int {
    index_block(w,src,first,T)
    parse_greedy(w,src,first,T)
    streams:=build_symbols(w,src,first)
    size:=write_entropy(w,&streams,dst,src,first,.Ultra)
    // Reprice once from the winning parse. The second search sees its
    // actual dictionary and predictor, including the fixed sixteen-byte mode.
    for pass in 0..<2 {
        delta:=size>0 && dst[0]&3==u8(Block_Mode.Delta)
        fixed:=delta && dst[0]&DELTA_16!=0
        if pass>0 && delta && !fixed {
            literal_deltas(w,src,first,w.sequence_count,streams.literals,false)
        }
        prices:=symbol_prices(w,streams.literals,streams.length_bytes,delta)
        parse_optimal(w,src,first,&prices,&streams.dictionary,delta,fixed,T)
        streams=build_symbols(w,src,first)
        limit:=size if size>0 else len(dst)
        n:=write_entropy(w,&streams,dst[:limit],src,first,.Ultra,true)
        if n==0 {break}
        size=n
        if limit-n<max(4,n/256) || w.sequence_count<32 {break}
    }
    return size
}

@(private="file")
index_block :: proc "contextless" (w:^Encode_Work,src:[]u8,first:int,$T:typeid) {
    // Heads and links are absolute positions. Only the link array indices move.
    if first-w.origin==CHAIN_SIZE {
        for links in ([2][]u32{w.previous,w.long_previous}) {copy(links,links[CHAIN_STEP:])}
        w.origin+=CHAIN_STEP
    }
    head:=cast([^]T)raw_data(w.head)
    short:=cast([^]T)raw_data(w.previous)
    long:=cast([^]T)raw_data(w.long_previous)
    for at in first..=len(src)-MIN_MATCH {
        h:=hash_at(src,at,w.hash_shift)
        short[at-w.origin]=head[h]
        head[h]=T(at+1)
    }
    for at in first..=len(src)-8 {
        word:=u64(intrinsics.unaligned_load((^u64le)(&src[at])))
        h:=hash64(word,w.hash_shift)+(u32(1)<<(32-w.hash_shift))
        long[at-w.origin]=head[h]
        head[h]=T(at+1)
    }
}

@(private="file")
hash_at :: #force_inline proc "contextless" (src:[]u8,at:int,shift:uint) -> u32 {
    word:u32
    if at+4<=len(src) {
        word=u32(intrinsics.unaligned_load((^u32le)(&src[at])))
    } else {
        word=u32(src[at])|u32(src[at+1])<<8|u32(src[at+2])<<16
    }
    return hash32(word&0xffffff,shift)
}

@(private)
match_end :: #force_inline proc "contextless" (src:[]u8,
    left,right,start,limit:int) -> int #no_bounds_check {
    n:=start
    for n+8<=limit {
        a:=intrinsics.unaligned_load((^u64le)(&src[left+n]))
        b:=intrinsics.unaligned_load((^u64le)(&src[right+n]))
        if a!=b {return n+int(intrinsics.count_trailing_zeros(u64(a~b)))/8}
        n+=8
    }
    for n<limit && src[left+n]==src[right+n] {n+=1}
    return n
}

@(private="file")
Chain :: struct($T:typeid) {
    links:[^]T,
    next,remaining,origin:int,
}

@(private="file")
chain_begin :: #force_inline proc "contextless" (words:[]u32,at,depth,origin:int,
    $T:typeid) -> Chain(T) {
    links:=cast([^]T)raw_data(words)
    return {links,int(links[at-origin])-1,depth,origin}
}

@(private="file")
chain_match :: #force_inline proc "contextless" (chain:^Chain($T),src:[]u8,
    at,best,limit:int,skip:=0,
) -> Match {
    for chain.remaining>0 {
        from:=chain.next-skip
        distance:=at-from
        if from<0 || distance>WINDOW {break}
        chain.next=int(chain.links[chain.next-chain.origin])-1
        chain.remaining-=1
        if src[from+best]!=src[at+best] {continue}
        n:=match_end(src,from,at,0,limit)
        if n>best {return {n,distance}}
    }
    return {}
}

@(private="file")
emit :: #force_inline proc "contextless" (w:^Encode_Work,literals:int,m:Match) {
    w.sequences[w.sequence_count]={
        literals=u32(literals),length=u32(m.length),distance=u32(m.distance),
    }
    w.sequence_count+=1
}

@(private="file")
fast_index :: #force_inline proc "contextless" (head:[^]$T,hash:u32,at:int) -> int {
    previous:=head[hash]
    head[hash]=T(at)
    return int(previous)
}

@(private="file")
hash32 :: #force_inline proc "contextless" (word:u32,shift:uint) -> u32 {
    return (word*0x9e3779b1)>>shift
}

@(private)
hash64 :: #force_inline proc "contextless" (word:u64,shift:uint) -> u32 {
    return u32((word*0x9e3779b97f4a7c15)>>(shift+32))
}

@(private="file")
parse_fast :: proc "contextless" (w:^Encode_Work,src:[]u8,
    first:int) -> Entropy_Streams {
    if len(src)<=1<<16 {return fast_scan(w,src,first,u16)}
    return fast_scan(w,src,first,u32)
}

// Each probe and its neighbor have eight available bytes. The table contains
// only earlier positions, with two-byte entries only for a single 64 KiB range.
@(private="file")
fast_scan :: proc "contextless" (w:^Encode_Work,src:[]u8,
    first:int,$T:typeid) -> Entropy_Streams #no_bounds_check {
    head:=cast([^]T)raw_data(w.head)
    writer:=symbol_writer(w,first)
    start,at:=first,max(first,1)
    rep:=1
    shift:=w.hash_shift
    last:=len(src)-9
    for at<=last {
        word:=u64(intrinsics.unaligned_load((^u64le)(&src[at])))
        h:=hash64(word,shift)+(u32(1)<<(32-shift))
        long:=fast_index(head,h,at)
        short:=fast_index(head,hash32(u32(word),shift),at)
        next:=fast_index(head,hash32(u32(word>>8),shift),at+1)
        repeated:=u64(intrinsics.unaligned_load((^u64le)(&src[at-rep])))~word
        diff:=u64(intrinsics.unaligned_load((^u64le)(&src[short])))~word
        second:=u64(intrinsics.unaligned_load((^u64le)(&src[next])))~
            u64(intrinsics.unaligned_load((^u64le)(&src[at+1])))
        from:=short
        if u64(intrinsics.unaligned_load((^u64le)(&src[long])))==word && at-long<=WINDOW {
            from,diff=long,0
        } else if diff<<8!=0 && second<<8==0 {
            at+=1
            from,diff=next,second
        } else if u32(repeated)==0 {
            from,diff=at-rep,repeated
        } else if u32(diff)!=0 {
            if u32(second)!=0 {
                at+=2+min((at-start)>>4,15)
                continue
            }
            at+=1
            from,diff=next,second
        }
        if at-from>WINDOW {at+=2;continue}
        n:=int(intrinsics.count_trailing_zeros(diff))>>3
        if n==8 {n=match_end(src,from,at,8,len(src)-at)}
        end:=at+n
        for at>start && from>0 && src[at-1]==src[from-1] {at-=1;from-=1}
        rep=at-from
        symbol_write(w,&writer,src,at-start,end-at,u32(rep),false)
        if end<=last {
            seed:=u64(intrinsics.unaligned_load((^u64le)(&src[end-2])))
            fast_index(head,hash64(seed,shift)+(u32(1)<<(32-shift)),end-2)
            fast_index(head,hash32(u32(seed),shift),end-2)
            fast_index(head,hash32(u32(seed>>8),shift),end-1)
        }
        start,at=end,end
    }
    return symbol_finish(w,&writer,src)
}

@(private="file")
Row :: #simd[4]u32

// Four entries per row, each with an eight-bit fingerprint above a rolling
// 24-bit position. A hit still requires a window check and a byte comparison.
@(private="file")
row_insert :: #force_inline proc "contextless" (w:^Encode_Work,
    word:u32,at:int) -> (Row,u32) #no_bounds_check {
    mix:=word*0x9e3779b1
    bucket:=(mix>>w.hash_shift)&~u32(3)
    tag:=(mix<<18)&0xff000000
    entry:=(^Row)(&w.head[bucket])
    prev:=intrinsics.unaligned_load(entry)
    next:=intrinsics.simd_shuffle(Row(tag|(u32(at)&0xffffff)),prev,0,4,5,6)
    intrinsics.unaligned_store(entry,next)
    return prev,tag
}

// Positions with identical four-byte prefixes often have unrelated continuations.
// An independent eight-byte index reaches past those collisions in the row.
@(private="file")
long_insert :: #force_inline proc "contextless" (w:^Encode_Work,src:[]u8,at:int) -> int {
    word:=u64(intrinsics.unaligned_load((^u64le)(&src[at])))
    index:=(u32(1)<<(32-w.hash_shift))+hash64(word,w.hash_shift+1)
    return fast_index(raw_data(w.head),index,at)
}

@(private="file")
balanced_match :: #force_inline proc "contextless" (w:^Encode_Work,src:[]u8,at:int,
    reps:Offsets) -> (m:Match,score:int) #no_bounds_check {
    word:=u32(intrinsics.unaligned_load((^u32le)(&src[at])))
    row,tag:=row_insert(w,word,at)
    cmp:=intrinsics.simd_lanes_eq(row&0xff000000,Row(tag))
    candidates:=intrinsics.simd_reduce_add_ordered(cmp&Row{1,2,4,8})
    limit:=min(len(src)-at,SEARCH_LENGTH)
    from8:=long_insert(w,src,at) if limit>=8 else at
    for distance in reps {
        r:=int(distance)
        if at<r {continue}
        prefix:=u32(intrinsics.unaligned_load((^u32le)(&src[at-r])))
        if (prefix~word)&0xffffff!=0 {continue}
        n:=match_end(src,at-r,at,3,limit)
        if n>m.length {m,score={n,r},6*n-10}
        if n==limit {return}
    }
    if from8<at && at-from8<=WINDOW && m.length<limit &&
       src[from8+m.length]==src[at+m.length] {
        n:=match_end(src,from8,at,0,limit)
        if n>=8 {
            price:=6*n-10-offset_width(offset_code(reps,u32(at-from8)))
            if price>score {m,score={n,at-from8},price}
        }
    }
    best:=max(3,m.length)
    for candidates!=0 && best<limit {
        index:=intrinsics.count_trailing_zeros(candidates)
        candidates&=candidates-1
        distance:=int((u32(at)-intrinsics.simd_extract(row,uint(index)))&0xffffff)
        if distance==0 || distance>min(at,WINDOW) {continue}
        from:=at-distance
        if src[from+best]!=src[at+best] {continue}
        n:=match_end(src,from,at,0,limit)
        if n>best {
            price:=6*n-10-offset_width(offset_code(reps,u32(distance)))
            if price>score {m,score={n,distance},price}
            best=n
        }
    }
    return
}

@(private="file")
parse_balanced :: proc "contextless" (w:^Encode_Work,src:[]u8,first:int) {
    w.sequence_count=0
    reps:=INITIAL_OFFSETS
    at,start:=first,first
    last:=len(src)-4
    for at<=last {
        m,score:=balanced_match(w,src,at,reps)
        if m.length==0 {
            at+=1+min((at-start)>>6,15)
            continue
        }
        indexed:=at+1
        if m.length<32 {
            for probe in at+1..=min(last,at+2) {
                next,price:=balanced_match(w,src,probe,reps)
                indexed+=1
                if price>score+5*(probe-at) {at,m,score=probe,next,price}
            }
        }
        end:=at+m.length
        if m.length==SEARCH_LENGTH {
            end=at+match_end(src,at-m.distance,at,m.length,len(src)-at)
        }
        for at>start && at>m.distance && src[at-1]==src[at-m.distance-1] {at-=1}
        emit(w,at-start,{end-at,m.distance})
        distance:=u32(m.distance)
        reps=offset_push(reps,offset_code(reps,distance),distance)
        for i in indexed..<min(end,last-3) {long_insert(w,src,i)}
        for i in max(indexed,end-24)..<min(end,last+1) {
            row_insert(w,u32(intrinsics.unaligned_load((^u32le)(&src[i]))),i)
        }
        start,at=end,end
    }
}

@(private="file")
greedy_match :: proc "contextless" (w:^Encode_Work,src:[]u8,at:int,
    reps:Offsets,$T:typeid) -> Match {
    limit:=min(SEARCH_LENGTH,len(src)-at)
    m:Match
    length:=MIN_MATCH-1
    chain:=chain_begin(w.previous,at,16,w.origin,T)
    for length<limit {
        match:=chain_match(&chain,src,at,length,limit)
        if match.length==0 {break}
        m,length=match,match.length
    }
    score:=match_score(m,reps)
    if score<=0 {m={};score=0}
    for distance in reps {
        if int(distance)>at {continue}
        rep:=int(distance)
        n:=match_end(src,at-rep,at,0,limit)
        candidate:=Match{n,rep}
        if n<MIN_MATCH {continue}
        candidate_score:=7*n-18
        if candidate_score>=score {
            m,score=candidate,candidate_score
        }
    }
    return m
}

@(private="file")
match_score :: #force_inline proc "contextless" (m:Match,reps:Offsets) -> int {
    if m.length==0 {return 0}
    slot:=offset_code(reps,u32(m.distance))
    return 7*m.length-18-offset_width(slot)
}

@(private="file")
parse_greedy :: proc "contextless" (w:^Encode_Work,src:[]u8,first:int,$T:typeid) {
    w.sequence_count=0
    start,at:=first,first
    reps:=INITIAL_OFFSETS
    last:=len(src)-MIN_MATCH
    for at<=last {
        m:=greedy_match(w,src,at,reps,T)
        if m.length==0 {at+=1;continue}
        if at<last && m.length<32 {
            next:=greedy_match(w,src,at+1,reps,T)
            if match_score(next,reps)>match_score(m,reps)+7 {at+=1;continue}
        }
        if m.length==SEARCH_LENGTH {m.length=match_end(src,at-m.distance,at,m.length,len(src)-at)}
        emit(w,at-start,m)
        distance:=u32(m.distance)
        reps=offset_push(reps,offset_code(reps,distance),distance)
        start=at+m.length
        at=start
    }
}

@(private)
log_cost :: #force_inline proc "contextless" (n:int) -> int {
    bit:=high_bit(n)
    x:=((n<<8)>>uint(bit))-256
    return bit*COST_UNIT+((x*(352-x*3/8)+2048)>>12)
}

@(private="file")
symbol_prices :: proc "contextless" (w:^Encode_Work,
    literal_bytes,length_bytes:int,delta:bool) -> Symbol_Cost {
    streams:=[Stream][]u8{
        .Tag=w.tags[:w.sequence_count],
        .Length=w.length_extra[:length_bytes],
        .Offset=w.offsets[:w.sequence_count],
        .Literal=w.delta[:literal_bytes] if delta else w.literals[:literal_bytes],
    }
    result:Symbol_Cost
    for stream in Stream {
        counts:[256]int
        for symbol in streams[stream] {counts[symbol]+=1}
        size:=len(streams[stream])
        total:=log_cost(2*(size+16))
        for count,i in counts {
            if stream==.Literal && count==0 {result[stream][i]=10*COST_UNIT;continue}
            price:=max(COST_UNIT/2,total-log_cost(count*2+1))
            if stream==.Length && size<96 {price=8*COST_UNIT}
            result[stream][i]=u16(min(11*COST_UNIT,price))
        }
    }
    return result
}

@(private="file")
parse_optimal :: proc "contextless" (w:^Encode_Work,src:[]u8,first:int,
    prices:^Symbol_Cost,dict:^Offset_Dictionary,delta,fixed:bool,$T:typeid) {
    dictionary_index(dict,true)
    defer dictionary_index(dict,false)
    extent:=len(src)-first
    // The four symbol buffers are idle between estimating prices and writing
    // the selected path. Only the filtered input at the front stays live.
    ptr:=cast([^]u32)raw_data(w.scratch[len(w.filtered):])
    f:=Frontier{costs=ptr[:extent+1]}
    for &c in f.costs {c=max(u32)}
    f.costs[0]=0
    f.paths[0].reps=INITIAL_OFFSETS
    last:=len(src)-MIN_MATCH
    candidates:[ARRIVALS]Arrival
    for &c in candidates {c.cost=max(u32)}
    end:=extent
    for at:=first;at<=len(src); {
        i:=at-first
        path:=f.paths[i&127]
        candidates[0]={f.costs[i],0,path.reps}
        if f.costs[i]!=max(u32) {
            w.decisions[i]={literals=path.literals,length=path.length,distance=path.reps[0]}
        }
        cheapest:=max(u32)
        for c in candidates {cheapest=min(cheapest,c.cost)}
        if at==len(src) {
            for c in candidates {
                if c.cost==cheapest {end=i-int(c.literals);break}
            }
            break
        }
        for &c in candidates {
            if c.cost>cheapest+12*COST_UNIT {c.cost=max(u32)}
        }
        limit:=min(len(src)-at,SEARCH_LENGTH)
        priced:[ARRIVALS]Priced_Match
        best:=MIN_MATCH-1
        if at<=last {
            word:=u32(src[at])|u32(src[at+1])<<8|u32(src[at+2])<<16
            REPEATS :: len(Offsets)*ARRIVALS
            for index in 0..<REPEATS+min(8,dict.count) {
                distance:u32
                if index<REPEATS {
                    j,k:=index/len(Offsets),index%len(Offsets)
                    c:=candidates[j]
                    if c.cost==max(u32) {continue}
                    distance=c.reps[k]
                    if j>0 && candidates[0].cost!=max(u32) &&
                       distance==candidates[0].reps[k] {continue}
                } else {distance=dict.distances[index-REPEATS]}
                if int(distance)>at {continue}
                rep:=int(distance)
                prefix:=u32(intrinsics.unaligned_load((^u32le)(&src[at-rep])))
                if prefix&0xffffff!=word {continue}
                n:=match_end(src,at-rep,at,3,limit)
                span:=offer(&f,src,first,at,Match{n,rep},limit,prices,dict,&priced,&candidates)
                best=max(best,span)
                if best>=limit {break}
            }
            for k in 0..<3 {
                if best>=limit || k!=0 && at>len(src)-8 {break}
                // A common eight-byte prefix can fill a chain. Search an
                // interior key covering the first byte that failed instead.
                skip:=best-7 if k==2 else 0
                if skip<1 && k==2 {break}
                links:=w.previous if k==0 else w.long_previous
                depth:=48 if k==0 else 32
                chain:=chain_begin(links,at+skip,depth,w.origin,T)
                for best<limit {
                    m:=chain_match(&chain,src,at,best,limit,skip)
                    if m.length==0 {break}
                    best=offer(&f,src,first,at,m,limit,prices,dict,&priced,&candidates)
                }
            }
        }
        // A long match offers its last thirteen endpoints. Restart at the first one.
        if best>=64 {
            at+=best-12
            for &c in candidates {c.cost=max(u32)}
            continue
        }
        for j:=ARRIVALS-1;j>=0;j-=1 {
            c:=candidates[j]
            if c.cost==max(u32) {continue}
            symbol:=src[at]
            predictor:=16 if fixed else int(c.reps[0])
            if delta && at>=predictor {symbol-=src[at-predictor]}
            c.cost+=u32(prices[.Literal][symbol])
            c.literals+=1
            next:=min(j+1,ARRIVALS-1)
            if j==next || c.cost<candidates[next].cost {candidates[next]=c}
            if j!=next {candidates[j].cost=max(u32)}
        }
        at+=1
    }

    w.sequence_count=0
    for at:=end;at>0; {
        seq:=w.decisions[at]
        w.sequences[w.sequence_count]=seq
        w.sequence_count+=1
        at-=int(seq.length+seq.literals)
    }
    for i in 0..<w.sequence_count/2 {
        j:=w.sequence_count-1-i
        w.sequences[i],w.sequences[j]=w.sequences[j],w.sequences[i]
    }
}

@(private="file")
extension_cost :: #force_inline proc "contextless" (n:int,prices:^Symbol_Cost) -> int {
    cost:=0
    rest:=n
    for rest>=128 {
        cost+=int(prices[.Length][u8(rest)|128])
        rest>>=7
    }
    return cost+int(prices[.Length][rest])
}

@(private="file")
Priced_Match :: struct {
    length:int,
    cost:u32,
}

@(private="file")
offer :: #force_inline proc "contextless" (f:^Frontier,src:[]u8,first,at:int,
    match:Match,limit:int,prices:^Symbol_Cost,dict:^Offset_Dictionary,
    prev:^[ARRIVALS]Priced_Match,candidates:^[ARRIVALS]Arrival) -> int {
    i:=at-first
    full:=match.length
    if full==limit && limit<len(src)-at {
        full=match_end(src,at-match.distance,at,limit,len(src)-at)
    }
    for path,j in candidates {
        if path.cost==max(u32) {continue}
        priced:=&prev[j]
        literals:=int(path.literals)
        l:=literal_code(literals)
        extra:=0
        if l==LITERAL_ESCAPE {extra=extension_cost(literals-LITERAL_ESCAPE,prices)}
        distance:=u32(match.distance)
        slot:=offset_code(path.reps,distance,dict)
        width:=offset_width(slot)
        // Very short overlapping copies and distant matches cost more to replay.
        tax:=4+8*int(match.distance<16)+4*int(match.distance>=65536)
        price:=path.cost+u32(prices[.Offset][slot])+u32(extra+COST_UNIT*width+tax)
        reps:=offset_push(path.reps,slot,distance)
        // At a fixed position the tag and extension costs depend only on length.
        // A cheaper distance covering the same prefix already offered those paths.
        begin:=full-12 if full>=64 else MIN_MATCH
        if price>=priced.cost {begin=max(begin,priced.length+1)}
        if full>=priced.length {priced^={full,price}}
        for n:=begin;n<=full;n+=1 {
            m:=match_code(n)
            tail:=0
            if n>=MATCH_ESCAPE {tail=extension_cost(n-MATCH_ESCAPE,prices)}
            cost:=price+u32(prices[.Tag][l<<5|m])+u32(tail)
            if cost<f.costs[i+n] {
                f.costs[i+n]=cost
                f.paths[(i+n)&127]={u32(n),path.literals,reps}
            }
        }
    }
    return full
}
