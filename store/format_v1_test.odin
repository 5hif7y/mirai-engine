package store

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:testing"
import "core:time"
import "mirai:std/base"

// The formats of the store of Kai v1.0 (docs/KAI_FORMAT.md), as bytes written
// out here and in testdata/format_v1.pack, which no code of the store makes
// again. A store of any later version reads them: when a format changes, its
// vectors get a file of their own and the reading halves of these tests stay
// as they are. The addresses of everything a commit signs rest on them, so a
// test that fails here is a break of the format, never a vector to update.

@(private="file") V1_LAYOUT :: "mirai store 6\n"
@(private="file") V1_TIME :: 1_700_000_000_000_000_000 // ns
@(private="file") V1_PACK := #load("testdata/format_v1.pack")
@(private="file") V1_PACK_NAME :: "000102030405060708090a0b0c0d0e0f-00000000.pack"
@(private="file") V1_TEXT :: "kai v1.0 golden chunk\n"
@(private="file") V1_TEXT_ADDRESS :: "15d9800217a48ef11887d097196bd3b4514a6745de2bc08d069da87bd36bd9eb" // of the chunk V1_TEXT
@(private="file") V1_TEXT_OBJECT :: "6275c07c97cbebbe936199793be14dd0c0831ed652ecdc0fd447999d82662cf6" // of the object that holds it
@(private="file") V1_WORDS_ADDRESS :: "4843a98772acef5c442bcd49e9a7513200a6180df66ebe747e835d2a1ef3cc60" // of the chunk v1_words, in a frame of MDC3
// 1024 bytes, k/16 at each k, as MDC3 packs a column.
@(private="file") V1_RAMP := [?]u8{
    0x01,0x40,0x40,0x01,0x01,0x40,0x00,0x00,0x2c,0x00,
    0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07,0x08,0x09,0x0a,0x0b,0x0c,0x0d,0x0e,0x0f,
    0x10,0x11,0x12,0x13,0x14,0x15,0x16,0x17,0x18,0x19,0x1a,0x1b,0x1c,0x1d,0x1e,0x1f,
    0x20,0x21,0x22,0x23,0x24,0x25,0x26,0x27,0x28,0x29,0x2a,0x2b,0x2c,0x2d,0x2e,0x2f,
    0x30,0x31,0x32,0x33,0x34,0x35,0x36,0x37,0x38,0x39,0x3a,0x3b,0x3c,0x3d,0x3e,0x3f,
}
// Where the pack holds the frame of v1_words: its head and its data.
@(private="file") V1_WORDS_HEAD :: 64
@(private="file") V1_WORDS_DATA :: 128

// Text that MDC3 cuts into matches and codes by entropy.
@(private="file")
v1_words :: proc() -> []u8 {
    words:=[?]string{"mesh","texture","level","stream","entity","cell","alpha","beta","light","shadow","=","\n"}
    text:=make([]u8,4096,context.temp_allocator)
    at:=0
    for k:=u64(0);at<len(text);k+=1 {
        r:=base.hash_u64(k)
        at+=copy(text[at:],words[r%len(words)])
        if at<len(text) {text[at]=u8('a'+r>>32%26) if r>>40%4==0 else ' ';at+=1}
    }
    return text
}

// The frame of v1_words that the pack holds.
@(private="file")
v1_words_frame :: proc() -> []u8 {
    stored:=(^u32le)(raw_data(V1_PACK[V1_WORDS_HEAD+4:]))^
    return V1_PACK[V1_WORDS_DATA:][:stored]
}

@(private="file")
v1_hex :: proc(hash:Hash) -> string {
    buffer:[64]u8
    return fmt.tprint(hex(hash,&buffer))
}

// The cuts of a stream decide the address of every object over 32 KiB: the
// gear table, the bounds, where 1 MiB of splitmix64 is cut, and the addresses
// of a chunk, of the object of no bytes and of the whole.
@(test)
format_v1_cuts_and_addresses :: proc(t:^testing.T) {
    testing.expect_value(t,CHUNK_MIN,32768)
    testing.expect_value(t,CHUNK_AVG,65536)
    testing.expect_value(t,CHUNK_MAX,262144)
    testing.expect_value(t,v1_hex(address_of_bytes(mem.ptr_to_bytes(&GEAR))),"f6ec3c0ec84f15efad482a87bc88fe7bfa74eea1ee571998055613185b32347f")

    data:=make([]u8,1<<20,context.temp_allocator)
    random_fill(0x6b61692d76312e30,0,data)
    testing.expect_value(t,v1_hex(address_of_bytes(data)),"fe4a4ac948a0b5d71e32455c881000e52abbee2581a3ae169a8961a9fc1943ff")
    lengths:=make([dynamic]int,context.temp_allocator)
    for rest:=data;len(rest)>0; {
        n:=chunk_cut(rest)
        append(&lengths,n)
        rest=rest[n:]
    }
    want:=[?]int{110332,104163,45502,88983,92778,105431,73218,87990,94673,66627,106308,72571}
    testing.expectf(t,slice.equal(lengths[:],want[:]),"the cuts moved: %v",lengths[:])
    testing.expect_value(t,v1_hex(address_of_bytes(data[:lengths[0]])),"7d11fd6951a194ecf3faf46b976541e1a9500147184d040709a3b2272707632c")

    testing.expect_value(t,chunk_cut(make([]u8,CHUNK_MAX+1,context.temp_allocator)),CHUNK_MAX)

    folder:=base.test_folder(t,"store-format-v1-cuts");if folder=="" {return}
    s,ok:=test_store(t,folder);if !ok {return}
    defer close(&s)
    testing.expect_value(t,v1_hex(address_of_bytes(transmute([]u8)string(V1_TEXT))),V1_TEXT_ADDRESS)
    empty,_:=put(&s,nil)
    testing.expect_value(t,v1_hex(empty),"ce0e60b72173f8004be3de11186c23e88187f472944e1ffab223719911843e33")
    root,error:=put(&s,data)
    testing.expect_value(t,error,Error.None)
    testing.expect_value(t,v1_hex(root),"92867276289efc087d952c6e36a37977da6909ad44767f177f297de604629905")
    testing.expect(t,test_holds(&s,root,data),"the object reads as its bytes")
}

// Frames of the codec already on disk decode for ever. Its encoder may find
// smaller ones, as no address covers them, but only ones this decoder reads.
@(test)
format_v1_mdc3_frames_decode :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"store-format-v1-mdc3");if folder=="" {return}
    s,ok:=test_store(t,folder);if !ok {return}
    defer close(&s)
    testing.expect(t,CODEC_NONE==0 && CODEC_MDC3==6)
    ramp:[1024]u8
    for &b,k in ramp {b=u8(k/16)}
    c,error:=coder_new(&s)
    if !testing.expect_value(t,error,Error.None) {return}
    defer coder_free(&s,c)
    for x in ([]struct{frame,raw:[]u8}{{V1_RAMP[:],ramp[:]},{v1_words_frame(),v1_words()}}) {
        back:=make([]u8,len(x.raw),context.temp_allocator)
        testing.expect_value(t,chunk_decode(&s,6,x.frame,back),Error.None)
        testing.expect(t,string(back)==string(x.raw),"a frame of v1.0 decodes to its bytes")
        codec,stored:=frame_encode(c,x.raw)
        mem.zero_slice(back)
        testing.expect(t,codec==6 && frame_decode(c,codec,stored,back)==.None && string(back)==string(x.raw),"what is encoded now decodes")
    }
}

// A sealed pack of v1.0 opens and reads, and the same writes make it again
// byte for byte: a chunk as it is, one in a frame of MDC3, the node of an
// object, a ref, a touch, their commits, the trailer and the footer.
@(test)
format_v1_pack :: proc(t:^testing.T) {
    testing.expect_value(t,LAYOUT,V1_LAYOUT)
    folder:=base.test_folder(t,"store-format-v1-pack");if folder=="" {return}
    words:=v1_words()
    later:=i64(V1_TIME)+i64(2*time.Hour)

    // Its frames: three chunks, a ref, a commit, two touches and their commit.
    kinds:=[?]struct{at:int,kind:u8}{{64,1},{1408,1},{1496,1},{1728,2},{1800,5},{1920,3},{1968,3},{2016,5}}
    for k in kinds {testing.expectf(t,V1_PACK[k.at]==k.kind,"a frame of kind %d at %d",k.kind,k.at)}
    testing.expect(t,string(V1_PACK[:8])=="MIRPACK3" && string(V1_PACK[len(V1_PACK)-8:])=="MIRSEAL3")

    // What v1.0 left on disk.
    old:=fmt.tprintf("%s/old",folder)
    testing.expect(t,os.make_directory_all(fmt.tprintf("%s/packs",old))==nil)
    testing.expect(t,os.write_entire_file(fmt.tprintf("%s/LAYOUT",old),V1_LAYOUT)==nil)
    testing.expect(t,os.write_entire_file(fmt.tprintf("%s/packs/%s",old,V1_PACK_NAME),V1_PACK)==nil)
    {
        s,error:=open(old)
        if !testing.expect_value(t,error,Error.None) {return}
        defer close(&s)
        root,found:=ref_get(&s,"golden","v1")
        testing.expect_value(t,found,Error.None)
        testing.expect_value(t,v1_hex(root),V1_TEXT_OBJECT)
        testing.expect(t,test_holds(&s,root,transmute([]u8)string(V1_TEXT)),"the object of the ref reads")
        buffer:[4096]u8
        address,_:=parse_hex(V1_WORDS_ADDRESS)
        bytes,read:=chunk_read(&s,address,buffer[:])
        testing.expect(t,read==.None && string(bytes)==string(words),"the chunk in a frame of MDC3 reads")
    }

    // What the same writes leave now.
    now:=fmt.tprintf("%s/now",folder)
    {
        s,error:=open(now)
        if !testing.expect_value(t,error,Error.None) {return}
        for &b,i in s.state.writer.id {b=u8(i)}
        at:=time.Time{_nsec=V1_TIME}
        testing.expect_value(t,chunk_put_frame(&s,address_of_bytes(words),6,v1_words_frame(),words,at),Error.None)
        root,put_error:=put(&s,transmute([]u8)string(V1_TEXT),at)
        testing.expect_value(t,put_error,Error.None)
        testing.expect_value(t,ref_set(&s,"golden","v1",root,at),Error.None)
        _,put_error=test_put(&s,transmute([]u8)string(V1_TEXT),time.Time{_nsec=later})
        testing.expect_value(t,put_error,Error.None)
        close(&s)
    }
    layout,_:=os.read_entire_file(fmt.tprintf("%s/LAYOUT",now),context.temp_allocator)
    testing.expect_value(t,string(layout),V1_LAYOUT)
    made,read:=os.read_entire_file(fmt.tprintf("%s/packs/%s",now,V1_PACK_NAME),context.temp_allocator)
    if !testing.expect(t,read==nil && len(made)>32,"the writer names its pack by its id and number") {return}
    // The one field a clock sets: when the pack was made.
    created:=i64(V1_TIME)
    copy(made[24:32],mem.ptr_to_bytes(&created))
    for b,i in made {
        if i>=len(V1_PACK) || b!=V1_PACK[i] {
            testing.expectf(t,false,"the pack differs from byte %d on",i)
            break
        }
    }
    testing.expect_value(t,len(made),len(V1_PACK))
}
