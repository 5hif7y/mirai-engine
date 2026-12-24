package kai

import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import "mirai:std/base"
import "mirai:store"

// The records of Kai v1.0 (docs/KAI_FORMAT.md): the bytes, the meta and the
// address of one object of every kind, written out. A commit is signed over
// its bytes and named by its address, and names the rest by theirs, so no
// record is ever rewritten: every later version reads these. A kind whose
// format changes gets a new number in VERSIONS, a reader of its own and
// vectors in a file of their own, and here loses only the half that writes.
// A test that fails here is a break of the format, never a vector to update.

@(private="file")
V1 :: struct {
    kind:u8,       // of Object_Kind
    version:u16,
    extra:string,  // hex: the meta after Meta, the totals of a folder
    bytes:string,  // hex
    address:string,
}

// The key pair of test 1 of RFC 8032, 7.1.
@(private="file") V1_SEED :: "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
@(private="file") V1_KEY :: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"

@(private="file") V1_FOLDER := V1{kind=1,version=3,extra="06000000020000007212010000000000",
    address="2f54c951f0510fac55ef8bbc772f7a295560867d980b05d70fa67bb4edf1fb6a",
    bytes="0309636c6173682e747874111111111111111111111111111111111111111111111111111111111111111100000000000000000100000001000000a1a1a1a1a1"+
        "a1a1a1a1a1a1a1a1a1a1a10204646f63732222222222222222222222222222222222222222222222222222222222222222701101000000000003000000010000"+
        "00000000000000000000000000000000000005656d707479ce0e60b72173f8004be3de11186c23e88187f472944e1ffab223719911843e330000000000000000"+
        "0100000000000000a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2010672756e2e73683333333333333333333333333333333333333333333333333333333333333333"+
        "02010000000000000100000000000000a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3"}
@(private="file") V1_CONFLICT := V1{kind=2,version=3,
    address="ce7d78d71606f0da964ece2ced08c7ea51d4e50204adaa9ddd281dc072410ace",
    bytes="4b414931020044444444444444444444444444444444444444444444444444444444444444440500000000000000000e00646f63732f6d6f7665642e74787455"+
        "55555555555555555555555555555555555555555555555555555555555555040000000000000001000000000000000000000000000000000000000000000000"+
        "000000000000000000000000000000000000000000"}
@(private="file") V1_COMMIT := V1{kind=3,version=2,
    address="d5d7ccc4a63e5c1fdfb901c25fc8a0dac239229c0aaf9789853987066441bfbe",
    bytes="4b4149310000010101010101010101010101010101016666666666666666666666666666666666666666666666666666666666666666d75a980182b10ab7d54b"+
        "fed3c964073a0ee172f3daa62325af021a68f707511a00002a36fe9c971702cac471fe9c9717020101001f000000717171717171717171717171717171717171"+
        "71717171717171717171717171717272727272727272727272727272727272727272727272727272727272727272818181818181818181818181818181818181"+
        "8181818181818181818181818181414954529191919191919191919191919191919191919191919191919191919191919191476f6c64656e20636166c3a90a0a"+
        "54686520666972737420666f726d61742eae6dc9bdb6e7457e8bc6a13d4052e69e84149b6bd73279f6134631c66db7f4a41a922a7f2ae72f69d9fe4b8dcdf43c"+
        "b80db6fd74ab5edf116f3189a99bd88c09"}
@(private="file") V1_VIEW := V1{kind=4,version=2,
    address="6914c9381f9cf4ab81ddded712e0e8371aa2696ededaff9e9d034694015f2a0a",
    bytes="4b414931000002000000010000000200000004000000080000000101010101010101010101010101010101010101010101010101010101010101020202020202"+
        "02020202020202020202020202020202020202020202020202020a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a02020202020202020202020202020202020202020202"+
        "02020202020202020202000000000400010104000000040002000202020202020202020202020202020202020202020202020202020202020202010101010101"+
        "01010101010101010101010101010101010101010101010101010303030303030303030303030303030303030303030303030303030303030303020202020202"+
        "02020202020202020202020202020202020202020202020202026865726f6d61696e"}
@(private="file") V1_OPERATION := V1{kind=5,version=3,
    address="025da5d5bbb32635d691cf87108aae4bb4e264184a684e5e4626764b2c169d23",
    bytes="4b41493108016914c9381f9cf4ab81ddded712e0e8371aa2696ededaff9e9d034694015f2a0ab2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"+
        "b2b2b2b2b2b20a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a00945fadfe9c9717020000000b000000b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1"+
        "b1b1b1b1b1b103030303030303030303030303030303030303030303030303030303030303030101010101010101010101010101010101010101010101010101"+
        "01010101010102020202020202020202020202020202020202020202020202020202020202020000000000000000000000000000000000000000000000000000"+
        "000000000000756e646f20636f6d6d6974"}
@(private="file") V1_STAT_INDEX := V1{kind=6,version=1,
    address="d5dc30d71b3405ed6c7a0e6090b41bd5d348f7ac45a58ad7b0fb68c8d1411fb1",
    bytes="4b41493100000200000016000000701101000000000000000000000000000000000000000000c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1"+
        "c1c1c1c1c1c100000000100004000201000000000000015efae8fe9c97170504030201000000c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2"+
        "c2c2c2c2c2c210000000060003006173736574732f6865726f2e6d65736872756e2e7368"}
@(private="file") V1_NOTE := V1{kind=7,version=1,
    address="dbb4d1556e9ee698c26aca8b53ae3a2a67117edd73bd9b00f00018883a7e1fcc",
    bytes="030341646100066c6170746f70"}
@(private="file") V1_TOLD := V1{kind=8,version=1,
    address="4b3271070928b15d0d84e91976ec7f5c04dc3960a842fa5515ce90c66db26c8d",
    bytes="02000000d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2"+
        "d2d2d2d26120646f63756d656e74206f662074686520736572766572"}

@(private="file")
v1_of :: proc(text:string) -> []u8 {
    bytes,_:=hex.decode(transmute([]u8)text,context.temp_allocator)
    return bytes
}

// A value of T whose every byte is b.
@(private="file")
v1_fill :: proc($T:typeid,b:u8) -> (value:T) {
    for &x in mem.ptr_to_bytes(&value) {x=b}
    return
}

@(private="file")
v1_store :: proc(t:^testing.T,name:string) -> (s:store.Store,ok:bool) {
    folder:=base.test_folder(t,name)
    if folder=="" {return}
    e:store.Error
    s,e=store.open(folder)
    return s,testing.expect_value(t,e,store.Error.None)
}

// Puts the object v spells, its meta by hand and by no code of Kai: its address.
@(private="file")
v1_put :: proc(t:^testing.T,s:^store.Store,v:V1,loc:=#caller_location) -> store.Hash {
    meta:=make([dynamic]u8,context.temp_allocator)
    append(&meta,'K','A','I','1',v.kind,0,u8(v.version),u8(v.version>>8))
    append(&meta,..v1_of(v.extra))
    p,begin:=store.put_begin(s)
    testing.expect_value(t,begin,store.Error.None,loc=loc)
    testing.expect_value(t,store.put_write(&p,v1_of(v.bytes)),store.Error.None,loc=loc)
    address,_,finish:=store.put_finish(&p,meta[:])
    testing.expect_value(t,finish,store.Error.None,loc=loc)
    buffer:[64]u8
    testing.expect_value(t,store.hex(address,&buffer),v.address,loc=loc)
    return address
}

// The object at address, which a writer of now put, is the one v spells.
@(private="file")
v1_same :: proc(t:^testing.T,s:^store.Store,address:store.Hash,e:Error,v:V1,loc:=#caller_location) {
    testing.expect_value(t,e,Error.None,loc=loc)
    o,open:=store.object_open(s,address)
    if !testing.expect_value(t,open,store.Error.None,loc=loc) {return}
    defer store.object_close(&o)
    bytes:=make([]u8,int(store.object_size(&o)),context.temp_allocator)
    testing.expect_value(t,store.object_read(&o,0,bytes),store.Error.None,loc=loc)
    text,_:=hex.encode(bytes,context.temp_allocator)
    testing.expect_value(t,string(text),v.bytes,loc=loc)
    if meta:=store.object_meta(&o);testing.expect(t,len(meta)>=size_of(Meta),loc=loc) {
        extra,_:=hex.encode(meta[size_of(Meta):],context.temp_allocator)
        testing.expect_value(t,string(extra),v.extra,loc=loc)
        testing.expect_value(t,(^Meta)(raw_data(meta))^,Meta{magic=KAI_MAGIC,kind=Object_Kind(v.kind),version=v.version},loc=loc)
    }
    buffer:[64]u8
    testing.expect_value(t,store.hex(address,&buffer),v.address,loc=loc)
}

// A folder with an entry of every kind, each file by its File_Id, and a
// conflict with a side that renamed the file and one that deleted it.
@(test)
format_v1_folder_and_conflict :: proc(t:^testing.T) {
    s,ok:=v1_store(t,"kai-format-v1-tree")
    if !ok {return}
    defer store.close(&s)
    testing.expect(t,u8(Entry_Kind.File)==0 && u8(Entry_Kind.Executable)==1 && u8(Entry_Kind.Folder)==2 && u8(Entry_Kind.Conflict)==3)
    entries:=[?]Tree_Entry{
        {name="clash.txt",kind=.Conflict,address=v1_fill(store.Hash,0x11),files=1,conflicts=1,id=v1_fill(File_Id,0xa1)},
        {name="docs",kind=.Folder,address=v1_fill(store.Hash,0x22),size=70000,files=3,conflicts=1},
        {name="empty",kind=.File,address=empty_address(),files=1,id=v1_fill(File_Id,0xa2)},
        {name="run.sh",kind=.Executable,address=v1_fill(store.Hash,0x33),size=258,files=1,id=v1_fill(File_Id,0xa3)},
    }
    folder,put:=folder_put(&s,entries[:])
    v1_same(t,&s,folder.address,put,V1_FOLDER)
    read:=make([dynamic]Tree_Entry,context.temp_allocator)
    totals,e:=folder_get(&s,v1_put(t,&s,V1_FOLDER),&read,allocator=context.temp_allocator)
    testing.expect_value(t,e,Error.None)
    testing.expect_value(t,totals,Totals{files=6,conflicts=2,size=70258})
    testing.expectf(t,slice.equal(read[:],entries[:]),"%v",read[:])

    terms:=terms_make(Term,context.temp_allocator)
    append(&terms.adds,Term{address=v1_fill(store.Hash,0x44),size=5,kind=.File,path="docs/moved.txt"},Term{})
    append(&terms.removes,Term{address=v1_fill(store.Hash,0x55),size=4,kind=.Executable})
    conflict,made:=conflict_put(&s,&terms)
    v1_same(t,&s,conflict.address,made,V1_CONFLICT)
    back:=terms_make(Term,context.temp_allocator)
    testing.expect_value(t,conflict_get(&s,v1_put(t,&s,V1_CONFLICT),&back),Error.None)
    testing.expectf(t,slice.equal(back.adds[:],terms.adds[:]) && slice.equal(back.removes[:],terms.removes[:]),"%v",back)
}

// A commit with every list, its signature the same for the same key and
// bytes, and refused once any of them changes.
@(test)
format_v1_commit_and_signature :: proc(t:^testing.T) {
    s,ok:=v1_store(t,"kai-format-v1-commit")
    if !ok {return}
    defer store.close(&s)
    author:Identity
    copy(author.seed[:],v1_of(V1_SEED))
    testing.expect(t,identity_derive(&author) && slice.equal(author.key[:],v1_of(V1_KEY)),"a seed gives its key")
    c:=Commit{
        id=v1_fill(Commit_Id,0x01),tree=v1_fill(store.Hash,0x66),author=author.key,
        created=1_700_000_000_000_000_000,written=1_700_000_001_000_000_002,
        parents={v1_fill(Revision,0x71),v1_fill(Revision,0x72)},
        coauthors={v1_fill(Key,0x81)},
        attachments={{type=u32('A')|u32('I')<<8|u32('T')<<16|u32('R')<<24,object=v1_fill(store.Hash,0x91)}},
        description="Golden caf\xc3\xa9\n\nThe first format.",
    }
    revision,put:=commit_put(&s,&c,&author)
    v1_same(t,&s,revision,put,V1_COMMIT)
    read,e:=commit_get(&s,v1_put(t,&s,V1_COMMIT),context.temp_allocator)
    testing.expect_value(t,e,Error.None)
    testing.expect(t,read.id==c.id && read.tree==c.tree && read.author==c.author && read.created==c.created && read.written==c.written)
    testing.expect(t,slice.equal(read.parents,c.parents) && slice.equal(read.coauthors,c.coauthors) && slice.equal(read.attachments,c.attachments))
    testing.expect_value(t,read.description,c.description)
    testing.expect(t,read.signature==c.signature,"one key signs one text one way")

    bytes:=v1_of(V1_COMMIT.bytes)
    testing.expect(t,commit_verify(bytes),"a signature of v1.0 holds")
    for at in 0..<len(bytes) {
        bytes[at]~=1
        if !testing.expectf(t,!commit_verify(bytes),"the signature covers byte %d",at) {break}
        bytes[at]~=1
    }
}

// A view with a workspace, a protected branch and one moved apart, and the
// operation that undoes another.
@(test)
format_v1_view_and_operation :: proc(t:^testing.T) {
    s,ok:=v1_store(t,"kai-format-v1-view")
    if !ok {return}
    defer store.close(&s)
    one,two,three:=v1_fill(Revision,0x01),v1_fill(Revision,0x02),v1_fill(Revision,0x03)
    v:View
    view_init(&v,context.temp_allocator)
    append(&v.heads,one,two)
    append(&v.workspaces,View_Workspace{v1_fill(Workspace_Id,0x0a),two})
    testing.expect_value(t,branch_add(&v,"hero",{two},{},true),Error.None)
    testing.expect_value(t,branch_add(&v,"main",{one,two},{three}),Error.None)
    address,put:=view_put(&s,&v)
    v1_same(t,&s,address,put,V1_VIEW)
    read:View
    view_init(&read,context.temp_allocator)
    testing.expect_value(t,view_get(&s,v1_put(t,&s,V1_VIEW),&read),Error.None)
    testing.expect(t,slice.equal(read.heads[:],v.heads[:]) && slice.equal(read.workspaces[:],v.workspaces[:]))
    if testing.expect_value(t,len(read.branches),2) {
        for b,k in read.branches {
            a:=v.branches[k]
            testing.expectf(t,a.name==b.name && a.protected==b.protected && slice.equal(a.terms.adds[:],b.terms.adds[:]) && slice.equal(a.terms.removes[:],b.terms.removes[:]),"%v",b)
        }
        testing.expect(t,read.branches[0].protected && !read.branches[1].protected)
    }

    kinds:=[?]Op_Kind{.Snapshot,.New,.Describe,.Rewrite,.Merge,.Restore,.Branch,.Workspace,.Undo,.Prune,.Files}
    for kind,k in kinds {testing.expectf(t,int(kind)==k,"%v is %d on disk",kind,k)}
    op:=Operation{
        kind=.Undo,parents={v1_fill(store.Hash,0xb1)},view=address,undone=v1_fill(store.Hash,0xb2),
        workspace=v1_fill(Workspace_Id,0x0a),time=1_700_000_002_000_000_000,
        rewrites={{from=three,to=one},{from=two}},description="undo commit",
    }
    bytes,encoded:=op_encode(&op,context.temp_allocator)
    testing.expect_value(t,encoded,Error.None)
    made,e:=object_put(&s,.Operation,bytes)
    v1_same(t,&s,made,e,V1_OPERATION)
    old,got:=op_get(&s,v1_put(t,&s,V1_OPERATION),context.temp_allocator)
    testing.expect_value(t,got,Error.None)
    testing.expect(t,old.kind==op.kind && old.view==op.view && old.undone==op.undone && old.workspace==op.workspace && old.time==op.time)
    testing.expect(t,slice.equal(old.parents,op.parents) && slice.equal(old.rewrites,op.rewrites) && old.description==op.description)
}

// What a machine keeps for itself: the index of a working copy, a note and
// what a server said last.
@(test)
format_v1_stat_index_note_and_told :: proc(t:^testing.T) {
    s,ok:=v1_store(t,"kai-format-v1-machine")
    if !ok {return}
    defer store.close(&s)
    index,read:Stat_Index
    for i in ([]^Stat_Index{&index,&read}) {
        i.rows=make([dynamic]Stat_Row,context.temp_allocator)
        i.pool=make([dynamic]u8,context.temp_allocator)
    }
    testing.expect(t,STAT_EXECUTABLE==1 && STAT_RACY==2 && STAT_ABSENT==4)
    testing.expect(t,stat_append(&index,"assets/hero.mesh",{size=70000,address=v1_fill(store.Hash,0xc1),flags=STAT_ABSENT}))
    testing.expect(t,stat_append(&index,"run.sh",{size=258,mtime_ns=1_700_000_003_000_000_001,inode=0x0102030405,address=v1_fill(store.Hash,0xc2),flags=STAT_EXECUTABLE|STAT_RACY}))
    bytes,e:=stat_encode(&index,context.temp_allocator)
    testing.expect_value(t,e,Error.None)
    address,put:=object_put(&s,.Stat_Index,bytes)
    v1_same(t,&s,address,put,V1_STAT_INDEX)
    bytes,e=object_get(&s,v1_put(t,&s,V1_STAT_INDEX),.Stat_Index,context.temp_allocator)
    testing.expect_value(t,e,Error.None)
    testing.expect_value(t,stat_decode(bytes,&read),Error.None)
    testing.expect(t,slice.equal(read.rows[:],index.rows[:]) && slice.equal(read.pool[:],index.pool[:]))

    texts:=[]string{"Ada","","laptop"}
    testing.expect_value(t,note_set(&s,"golden",texts),Error.None)
    note,found:=store.ref_get(&s,MACHINE_NAMESPACE,"golden")
    v1_same(t,&s,note,store_error(found),V1_NOTE)
    testing.expect_value(t,store.ref_set(&s,MACHINE_NAMESPACE,"old",v1_put(t,&s,V1_NOTE)),store.Error.None)
    out:=make([dynamic]string,context.temp_allocator)
    testing.expect_value(t,note_get(&s,"old",&out),Error.None)
    testing.expectf(t,slice.equal(out[:],texts),"%v",out[:])

    revisions:=[]Revision{v1_fill(Revision,0xd1),v1_fill(Revision,0xd2)}
    doc:="a document of the server"
    testing.expect_value(t,told_set(&s,"golden",revisions,transmute([]u8)doc),Error.None)
    told,there:=store.ref_get(&s,SERVER_NAMESPACE,"golden")
    v1_same(t,&s,told,store_error(there),V1_TOLD)
    testing.expect_value(t,store.ref_set(&s,SERVER_NAMESPACE,"old",v1_put(t,&s,V1_TOLD)),store.Error.None)
    names,said,got:=told_get(&s,"old")
    testing.expect_value(t,got,Error.None)
    testing.expect(t,slice.equal(names,revisions) && string(said)==doc)
}
