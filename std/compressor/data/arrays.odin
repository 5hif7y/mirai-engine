package data

// A two-byte FSE weight table is impossible. Seven boundary bits partition
// a stream at eighths of its uncompressed length. No nested partitions.
@(private="file") PARTITIONED :: 2
@(private="file") TILES :: 8

@(private="file")
array_cuts :: proc "contextless" (src:[]u8) -> u8 {
    totals:[TILES][256]u32
    for &tile,i in totals {
        for b in src[i*len(src)/TILES:(i+1)*len(src)/TILES] {tile[b]+=1}
    }
    // Charge for another table and the jump lengths. The actual byte
    // count still has to beat encoding the entire array together.
    costs:[TILES+1]int
    masks:[TILES+1]u8
    for last in 1..=TILES {
        counts:[256]u32
        costs[last]=max(int)
        for first:=last-1;first>=0;first-=1 {
            size:=last*len(src)/TILES-first*len(src)/TILES
            bits:=size*log_cost(size)
            used:=0
            for &n,j in counts {
                n+=totals[first][j]
                if n==0 {continue}
                used+=1
                bits-=int(n)*log_cost(int(n))
            }
            header:=(40+used/3)*(8*COST_UNIT)
            price:=costs[first]+min(bits+header,size*(8*COST_UNIT))
            if price<costs[last] {
                costs[last]=price
                masks[last]=masks[first]
                if first>0 {masks[last]|=1<<uint(first-1)}
            }
        }
    }
    return masks[TILES]
}

@(private)
pack_symbols :: proc "contextless" (w:^Huff_Work,src,dst:[]u8,saving:int,
    smallest:=false,split:=false) -> []u8 {
    base:=pack_simple(w,src,dst,saving,smallest)
    if !split || len(src)<4096 || len(base)<96 {return base}
    mask:=array_cuts(src)
    if mask==0 {return base}
    header:[2+3*(TILES-1)]u8
    header[0],header[1]=PARTITIONED,mask
    start,at,h:=0,0,2
    for i in 1..=TILES {
        if i!=TILES && mask&(1<<uint(i-1))==0 {continue}
        end:=i*len(src)/TILES
        part:=src[start:end]
        encoded:=pack_simple(w,part,dst[at:][:len(part)],1,smallest)
        if i!=TILES {h+=length_write(header[h:],len(encoded))}
        at+=copy(dst[at:],encoded)
        start=end
    }
    if at+h+max(24,saving/8)<len(base) && at+h<=len(src)-saving {
        copy(dst[h:],dst[:at])
        copy(dst,header[:h])
        return dst[:h+at]
    }
    if len(base)==len(src) {return src}
    return pack_simple(w,src,dst,saving,smallest)
}

@(private)
unpack_symbols :: proc "contextless" (w:^Decode_Work,src,dst:[]u8) -> ([]u8,bool) {
    if len(src)>=len(dst) || len(src)<2 || src[0]!=PARTITIONED {
        return unpack_simple(w,src,dst)
    }
    mask:=src[1]
    if mask==0 || mask>=128 || len(dst)<4096 {return nil,false}
    sizes:[TILES]int
    at,total:=2,0
    for i in 0..<TILES-1 {
        if mask&(1<<uint(i))==0 {continue}
        n:=length_read(src,&at)
        if n<1 || n>len(src)-at-total {return nil,false}
        sizes[i]=n
        total+=n
    }
    sizes[TILES-1]=len(src)-at-total
    if sizes[TILES-1]<1 {return nil,false}
    start:=0
    for n,i in sizes {
        if n==0 {continue}
        end:=(i+1)*len(dst)/TILES
        part:=dst[start:end]
        decoded,ok:=unpack_simple(w,src[at:][:n],part)
        if !ok {return nil,false}
        if n==len(part) {copy(part,decoded)}
        at+=n
        start=end
    }
    return dst,true
}
