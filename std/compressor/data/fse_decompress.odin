#+private
package data

// FSE is used for the Huffman weights. Its alphabet fits in thirteen symbols,
// the normalized table in 64 states, and each transition reads at most six bits.
@(private="file")
Weight_State :: struct {symbol,bits,base:u8}

@(private="file")
weight_bits :: #force_inline proc "contextless" (src:[]u8,at,width:int) -> int {
    byte:=min(at>>3,len(src)-2)
    value:=read16(&src[byte])
    return int(value>>uint(at-8*byte))&((1<<uint(width))-1)
}

fse_read_weights :: proc "contextless" (src,dst:[]u8) -> int {
    if len(src)<3 || src[len(src)-1]==0 {return 0}
    log:=int(src[0]&15)+FSE_MIN_TABLELOG
    if log>MAX_FSE_TABLELOG_FOR_HUFF_HEADER {return 0}
    size:=1<<uint(log)
    // Normalized frequencies run forwards. The two final states and their
    // transitions run backwards from the highest set bit of the last byte.
    end:=(len(src)-1)*8+high_bit(int(src[len(src)-1]))
    limit:=end-2*log
    counts:[HUF_TABLELOG_MAX+1]i16
    at,symbol,remaining:=4,0,size+1
    for remaining>1 {
        if symbol>=len(counts) || at>=limit {return 0}
        width:=high_bit(remaining)
        threshold:=1<<uint(width)
        split:=2*threshold-1-remaining
        value:=weight_bits(src,at,width+1)
        at+=width
        if value&(threshold-1)<split {
            value&=threshold-1
        } else {
            at+=1
            if value>=threshold {value-=split}
        }
        n:=value-1
        remaining-=abs(n)
        counts[symbol]=i16(n)
        symbol+=1
        if n==0 {
            for {
                if at>=limit {return 0}
                skip:=weight_bits(src,at,2)
                symbol+=skip
                at+=2
                if skip!=3 {break}
            }
        }
    }
    first:=(at+7)&~7
    if first>limit || remaining!=1 {return 0}

    alphabet:[1<<MAX_FSE_TABLELOG_FOR_HUFF_HEADER]u8
    fse_spread(counts[:symbol],alphabet[:size])
    table:[len(alphabet)]Weight_State
    for &n in counts[:symbol] {n=abs(n)}
    for code,i in alphabet[:size] {
        next:=int(counts[code])
        bits:=log-high_bit(next)
        table[i]={code,u8(bits),u8((next<<uint(bits))-size)}
        counts[code]+=1
    }
    a,b:=weight_bits(src,end-log,log),weight_bits(src,limit,log)
    cursor:=limit
    // Both states are below size. A state covers the interval from
    // (next << bits) - size up to ((next+1) << bits) - size, always within the table.
    for i in 0..<len(dst)-1 {
        state:=table[a]
        dst[i]=state.symbol
        cursor-=int(state.bits)
        if cursor<first {
            dst[i+1]=table[b].symbol
            return i+2
        }
        a,b=b,int(state.base)+weight_bits(src,cursor,int(state.bits))
    }
    return 0
}
