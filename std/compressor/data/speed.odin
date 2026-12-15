package data

import "base:intrinsics"

// A twelve-bit field covers the available history in units of one, four
// or sixteen bytes. Unaligned commands use a full sixteen-bit field.
// In either compact layout, zero introduces a three-byte distance before
// the two length extensions. Wide commands always have a nonzero distance.
@(private="file")
speed_shift :: #force_inline proc "contextless" (n:int) -> uint {
    return 0 if n<=4096 else 2 if n<=16384 else 4
}

@(private)
write_speed :: proc "contextless" (w:^Encode_Work,src:[]u8,first:int,dst:[]u8) -> int {
    if len(src)<=65536 {return speed_scan(w,src,first,dst,u16)}
    return speed_scan(w,src,first,dst,u32)
}

// Two recent positions per eight-byte hash. Longer distances must earn
// their extension bytes before displacing a local match.
@(private="file")
speed_match :: #force_inline proc "contextless" (src:[]u8,at,repeat:int,table:[^]$T,
    shift:uint,insert:bool) -> (m:Match,score:int) #no_bounds_check {
    word:=u64(intrinsics.unaligned_load((^u64le)(&src[at])))
    h:=hash64(word,shift)*2
    a,b:=table[h],table[h+1]
    if insert {table[h],table[h+1]=T(at),a}
    limit:=len(src)-at
    for from in ([3]int{at-repeat,int(a),int(b)}) {
        d:=at-from
        if d>WINDOW || d==m.distance {continue}
        if intrinsics.unaligned_load((^u64le)(&src[from]))!=u64le(word) {continue}
        far:=d>65535
        if far && limit<32 {continue}
        n:=match_end(src,from,at,8,limit)
        if far && n<32 {continue}
        price:=n-(6 if far else 0)-int(d<min(n,16))
        if price>score {m,score={n,d},price}
        if n>=96 {break}
    }
    return
}

@(private="file")
speed_scan :: proc "contextless" (w:^Encode_Work,src:[]u8,first:int,dst:[]u8,
    $T:typeid) -> int #no_bounds_check {
    commands,literals,ext:=0,0,0
    mask:=u32(0)
    quick:=len(src)<2048
    far:=false
    repeat:=1
    start,at:=first,max(1,first)
    shift:=w.hash_shift
    table:=cast([^]T)raw_data(w.head)
    last:=len(src)-8
    for at<=last {
        m,score:=speed_match(src,at,repeat,table,shift,true)
        if m.length==0 || !quick && at-start>32 && score<13 {
            at+=1+min((at-start)>>7,7)
            continue
        }
        probed:=at
        if !quick && m.length<64 {
            for next in at+1..=min(at+3,last) {
                alt,price:=speed_match(src,next,repeat,table,shift,false)
                if price>score+(next-at)/2 {m,score,at=alt,price,next}
            }
        }
        end:=at+m.length
        from:=at-m.distance
        for at>start && from>0 && src[at-1]==src[from-1] {at-=1;from-=1}
        repeat=at-from
        ll,ml:=at-start,end-at-8
        distance:=at-from
        when T==u32 {
            if distance>65535 {
                far=true
                write_size(w.length_extra[ext:],distance)
                ext+=3
                distance=0
            }
        }
        cmd:=u32(distance)|u32(min(ll,63))<<16|u32(min(ml,63))<<22
        mask|=cmd
        intrinsics.unaligned_store((^u32le)(&w.packed[commands*4]),u32le(cmd))
        commands+=1
        if ll>=63 {ext+=length_write(w.length_extra[ext:],ll-63)}
        if ml>=63 {ext+=length_write(w.length_extra[ext:],ml-63)}
        if ll<=16 && start<=len(src)-16 {
            x:=intrinsics.unaligned_load((^Bytes16)(&src[start]))
            intrinsics.unaligned_store((^Bytes16)(&w.literals[literals]),x)
        } else {
            intrinsics.mem_copy_non_overlapping(&w.literals[literals],&src[start],ll)
        }
        literals+=ll
        for off in max(probed+1,end-(4 if quick else 32))..<min(end,last+1) {
            seed:=u64(intrinsics.unaligned_load((^u64le)(&src[off])))
            h:=hash64(seed,shift)*2
            table[h+1],table[h]=table[h],T(off)
        }
        start,at=end,end
    }
    if commands==0 {return 0}
    alignment:=speed_shift(len(src))
    aligned:=mask&((1<<alignment)-1)==0
    // Two six-bit length codes follow the offset. Two unaligned commands
    // share seven bytes, with a zero high nibble when the count is odd.
    command_bytes:=3*commands if aligned else (commands*7+1)/2
    size:=1+length_size(commands*2)+command_bytes+length_size(ext)+ext+literals+len(src)-start
    limit:=len(dst)-max(1,(len(dst)-1)/100)
    // Four-byte commands can win on short runs or when many lengths overflow six bits.
    if !far && 4*commands+length_size(4*commands)<=size-1-literals-(len(src)-start) {
        count:=wide_commands(w,commands)
        wide:=1+length_size(count)+count+literals+len(src)-start
        if wide<=size && wide<=limit {
            dst[0]=u8(Block_Mode.LZ)
            pos:=1+length_write(dst[1:],count)
            pos+=copy(dst[pos:],w.delta[:count])
            pos+=copy(dst[pos:],w.literals[:literals])
            return pos+copy(dst[pos:],src[start:])
        }
    }
    if size>limit {return 0}
    dst[0]=u8(Block_Mode.LZ)|COMPACT
    pos:=1+length_write(dst[1:],commands*2+int(aligned))
    pos+=length_write(dst[pos:],ext)
    if aligned {
        for i in 0..<commands {
            word:=u32(intrinsics.unaligned_load((^u32le)(&w.packed[4*i])))
            cmd:=(word>>4)&~u32(4095)|((word&65535)>>alignment)
            intrinsics.unaligned_store((^u16le)(&dst[pos]),u16le(cmd))
            dst[pos+2]=u8(cmd>>16)
            pos+=3
        }
    } else {
        for i:=0;i+2<=commands;i+=2 {
            a:=u64(intrinsics.unaligned_load((^u64le)(&w.packed[4*i])))
            packed:=(a&0xfffffff)|((a>>4)&~u64(0xfffffff))
            intrinsics.unaligned_store((^u32le)(&dst[pos]),u32le(packed))
            intrinsics.unaligned_store((^u32le)(&dst[pos+3]),u32le(packed>>24))
            pos+=7
        }
        if commands&1!=0 {
            pos+=copy(dst[pos:],w.packed[4*(commands-1):][:4])
        }
    }
    pos+=copy(dst[pos:],w.length_extra[:ext])
    pos+=copy(dst[pos:],w.literals[:literals])
    return pos+copy(dst[pos:],src[start:])
}

@(private="file")
wide_commands :: proc "contextless" (w:^Encode_Work,count:int) -> int {
    at,ext:=0,0
    for i in 0..<count {
        word:=u32(intrinsics.unaligned_load((^u32le)(&w.packed[i*4])))
        ll,ml:=int(word>>16&63),int(word>>22)
        if ll==63 {ll+=length_read(w.length_extra,&ext)}
        if ml==63 {ml+=length_read(w.length_extra,&ext)}
        ml+=8-SPEED_MIN
        cmd:=(word&65535)|u32(min(ll,255))<<16|u32(min(ml,255))<<24
        intrinsics.unaligned_store((^u32le)(&w.delta[at]),u32le(cmd))
        at+=4
        if ll>=255 {at+=length_write(w.delta[at:],ll-255)}
        if ml>=255 {at+=length_write(w.delta[at:],ml-255)}
    }
    return at
}

@(private)
decode_speed :: proc "contextless" (body,dst:[]u8,first:int,packed:bool) -> bool {
    header:=0
    n:=length_read(body,&header)
    if n<1 || n>len(body)-header {return false}
    if packed {
        aligned:=n&1!=0
        n>>=1
        if n==0 {return false}
        amount:=length_read(body,&header)
        if aligned {
            cmds:=3*n
            if amount<0 || amount+cmds>len(body)-header {return false}
            // Include the preceding header byte for a word load at every triplet.
            return execute_speed(body[header-1:][:cmds+1],body[header+cmds+amount:],dst,first,
                body[header+cmds:][:amount],n,true,true)
        }
        cmds:=(n*7+1)/2
        if amount<0 || amount+cmds>len(body)-header {return false}
        if n&1!=0 && body[header+cmds-1]>=16 {return false}
        return execute_speed(body[header:][:cmds],body[header+cmds+amount:],dst,first,
            body[header+cmds:][:amount],n,true,false)
    }
    if n<4 {return false}
    return execute_speed(body[header:][:n],body[header+n:],dst,first,nil,0,false,false)
}

@(private="file")
execute_speed :: proc "contextless" (commands,literals,dst:[]u8,
    first:int,extra:[]u8,amount:int,$PACKED,$ALIGNED:bool) -> bool #no_bounds_check {
    cursor:=0
    ip,lit,out,at:=0,0,first,0
    align:=speed_shift(len(dst))
    for (at<amount if PACKED else ip<=len(commands)-4) {
        when PACKED {ip=at*3 if ALIGNED else (at*7)>>1}
        command:=u32(intrinsics.unaligned_load((^u32le)(&commands[ip])))
        ll,ml,distance:int
        when PACKED {
            when ALIGNED {
                distance=int(command>>8&4095)<<align
                ll=int(command>>20&63)
                ml=int(command>>26)+8
            } else {
                command>>=uint((at&1)*4)
                distance=int(command&65535)
                ll=int(command>>16&63)
                ml=int(command>>22&63)+8
            }
            at+=1
        } else {
            ip+=4
            distance=int(command&65535)
            ll,ml=int((command>>16)&255),int(command>>24)+SPEED_MIN
        }
        if !copy_short_sequence(dst,literals,out,lit,ll,ml,distance,0,false,false) {
            when PACKED {
                if distance==0 {
                    if len(extra)-cursor<3 {return false}
                    distance=read_size(extra[cursor:])
                    cursor+=3
                    if distance<65536 || distance>WINDOW {return false}
                }
                if ll==63 {
                    n:=length_read(extra,&cursor)
                    if n<0 {return false}
                    ll+=n
                }
                if ml==71 {
                    n:=length_read(extra,&cursor)
                    if n<0 {return false}
                    ml+=n
                }
            } else {
                if ll==255 {
                    n:=length_read(commands,&ip)
                    if n<0 {return false}
                    ll+=n
                }
                if ml==255+SPEED_MIN {
                    n:=length_read(commands,&ip)
                    if n<0 {return false}
                    ml+=n
                }
            }
            if !copy_sequence_tail(dst,literals,out,lit,ll,ml,distance,0,false,false) {return false}
        }
        lit+=ll
        out+=ll+ml
    }
    when PACKED {
        if cursor!=len(extra) {return false}
    } else {if ip!=len(commands) {return false}}
    if len(literals)-lit!=len(dst)-out {return false}
    copy(dst[out:],literals[lit:])
    return true
}
