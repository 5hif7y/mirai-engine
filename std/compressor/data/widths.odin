package data

import "base:intrinsics"

// Each group packs eight vectors of signed residuals into W vectors.
// The sixteen byte lanes are independent bit streams, least significant bit first.
@(private="file")
width_group :: #force_inline proc "contextless" (src,dst:[]u8,$W:int,$DECODE:bool) {
    when W==0 {
        when DECODE {intrinsics.mem_zero(raw_data(dst),128)}
    } else when W==8 {
        copy(dst[:128],src[:128])
    } else {
        MASK :: u8((1<<uint(W))-1)
        BIAS :: u8(1<<uint(W-1))
        fields:[W]Bytes16
        when DECODE {
            #unroll for i in 0..<W {
                fields[i]=intrinsics.unaligned_load((^Bytes16)(&src[i*16]))
            }
        }
        #unroll for i in 0..<8 {
            index:=i*W/8
            shift:=u8(i*W%8)
            when DECODE {
                v:=intrinsics.simd_shr(fields[index],Bytes16(shift))
                if shift+u8(W)>8 {v|=intrinsics.simd_shl(fields[index+1],Bytes16(8-shift))}
                intrinsics.unaligned_store((^Bytes16)(&dst[16*i]),(v&MASK)-BIAS)
            } else {
                v:=(intrinsics.unaligned_load((^Bytes16)(&src[16*i]))+BIAS)&MASK
                fields[index]|=intrinsics.simd_shl(v,Bytes16(shift))
                if shift+u8(W)>8 {fields[index+1]|=intrinsics.simd_shr(v,Bytes16(8-shift))}
            }
        }
        when !DECODE {
            #unroll for i in 0..<W {
                intrinsics.unaligned_store((^Bytes16)(&dst[16*i]),fields[i])
            }
        }
    }
}

@(private="file")
width_convert :: #force_inline proc "contextless" (src,dst:[]u8,bits:int,$DECODE:bool) {
    switch bits {
    case 0: width_group(src,dst,0,DECODE)
    case 1: width_group(src,dst,1,DECODE)
    case 2: width_group(src,dst,2,DECODE)
    case 3: width_group(src,dst,3,DECODE)
    case 4: width_group(src,dst,4,DECODE)
    case 5: width_group(src,dst,5,DECODE)
    case 6: width_group(src,dst,6,DECODE)
    case 7: width_group(src,dst,7,DECODE)
    case 8: width_group(src,dst,8,DECODE)
    }
}

@(private)
pack_widths :: proc "contextless" (w:^Encode_Work,src,dst:[]u8) -> int {
    at,i:=0,0
    for ;i+128<=len(src);i+=128 {
        bits,nonzero:Bytes16
        #unroll for j in 0..<8 {
            a:=intrinsics.unaligned_load((^Bytes16)(&src[i+16*j]))
            nonzero|=a
            bits|=a~intrinsics.simd_lanes_gt(a,Bytes16(127))
        }
        width:=high_bit(int(intrinsics.simd_reduce_max(bits)))+2
        if intrinsics.simd_reduce_max(nonzero)==0 {width=0}
        if at+1+width*16>=min(len(w.packed),len(dst)) {return 0}
        w.packed[at]=u8(width)
        at+=1
        width_convert(src[i:],w.packed[at:],width,false)
        at+=width*16
    }
    size:=1+at+len(src)-i
    if size>=len(dst)-len(src)/24 {return 0}
    dst[0]=u8(Block_Mode.Planes)|COMPACT
    copy(dst[1:],w.packed[:at])
    copy(dst[1+at:],src[i:])
    return size
}

@(private)
unpack_widths :: proc "contextless" (src,dst:[]u8) -> bool {
    at,i:=0,0
    for ;i+128<=len(dst);i+=128 {
        if at>=len(src) {return false}
        width:=int(src[at])
        at+=1
        if width>8 || at+16*width>len(src) {return false}
        width_convert(src[at:],dst[i:],width,true)
        at+=width*16
    }
    if len(src)-at!=len(dst)-i {return false}
    copy(dst[i:],src[at:])
    return true
}
