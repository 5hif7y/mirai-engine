#+private
package data

import "base:intrinsics"

MAX_FSE_TABLELOG_FOR_HUFF_HEADER :: 6
HUF_GROUPS :: 1 // Shorter than any FSE weight table.

// The signed frequencies sum in magnitude to the power-of-two table size.
// Low probability symbols (-1) occupy the top cells, each once.
fse_spread :: proc "contextless" (counts:[]i16,table:[]u8) {
    high:=len(table)
    for n,symbol in counts {
        if n== -1 {high-=1;table[high]=u8(symbol)}
    }
    size:=len(table)
    step:=(size>>1)+(size>>3)+3
    pos:=0
    for n,symbol in counts {
        for j:=0;j<int(n);j+=1 {
            table[pos]=u8(symbol)
            pos=(pos+step)&(size-1)
            for pos>=high {pos=(pos+step)&(size-1)}
        }
    }
}

huf_read_stats :: proc "contextless" (src:[]u8,weights:^[256]u8,
    ranks:^[HUF_TABLELOG_MAX+1]u32) -> (head:int,n,log:u32) {
    if len(src)<2 {return 0,0,0}
    size:=int(src[0])
    count:=0
    if size==HUF_GROUPS {
        count=int(src[1])
        if count==0 {return 0,0,0}
        size=2+(count+31)/32
        if size>len(src) {return 0,0,0}
        used:=uint((((count-1)/8)&3)*2+2)
        if src[size-1]>>used!=0 {return 0,0,0}
        for i:=0;i<count;i+=8 {
            code:=(src[2+i/32]>>uint((i/4)&6))&3
            if code==0 {continue}
            // The jump table follows the weights, so even a one-byte group
            // can be read as a complete word.
            if len(src)-size<4 {return 0,0,0}
            step:=1<<uint(code-1)
            word:=u32(intrinsics.unaligned_load((^u32le)(&src[size])))
            mask:=(u32(1)<<uint(step))-1
            #unroll for j in 0..<8 {weights[i+j]=u8((word>>uint(j*step))&mask)}
            size+=step
        }
        for v in weights[count:(count+7)&~7] {if v!=0 {return 0,0,0}}
        size-=1
    } else if size>=128 {
        count=size-127
        size=(count+1)/2
        if size>=len(src) {return 0,0,0}
        for i in 0..<count {
            weights[i]=(src[1+i/2]>>uint(4-4*(i&1)))&15
        }
    } else {
        if size>=len(src) {return 0,0,0}
        count=fse_read_weights(src[1:][:size],weights[:255])
        if count==0 {return 0,0,0}
    }

    total:=0
    for weight in weights[:count] {
        if weight>HUF_TABLELOG_MAX {return 0,0,0}
        ranks[weight]+=1
        total+=(1<<weight)>>1
    }
    if total==0 {return 0,0,0}
    log=u32(high_bit(total)+1)
    if log>HUF_TABLELOG_MAX {return 0,0,0}
    rest:=(1<<log)-total
    if rest&(rest-1)!=0 {return 0,0,0}
    last:=high_bit(rest)+1
    weights[count]=u8(last)
    ranks[last]+=1
    if ranks[1]<2 || ranks[1]&1!=0 {return 0,0,0}
    return size+1,u32(count+1),log
}
