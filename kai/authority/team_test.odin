package authority

import "core:testing"
import "mirai:kai"

@(test)
team_version_5_migrates_once :: proc(t:^testing.T) {
    m:Memory
    defer memory_destroy(&m)
    b:=memory_backing(&m)
    id:=kai.Team_Id{0=1}
    testing.expect_value(t,team_create(b,id,"studio",{key={0=1},name="a",device="b"},1),
                         Error.None)
    o,_:=team_read(b,id)
    bytes,_:=team_bytes(&o)
    plan:=size_of(Doc_Head)+size_of(kai.Team_Id)
    old:=make([dynamic]u8,context.temp_allocator)
    append(&old,..bytes)
    inject_at(&old,plan,1)
    (^Doc_Head)(raw_data(old)).version=5
    _,e:=team_of_bytes(old[:])
    testing.expect_value(t,e,Error.Corrupt)
    for from in ([2][]u8{old[:],bytes}) {
        next,me:=doc_migrate(.Team,from)
        testing.expect(t,me==.None && string(next)==string(bytes))
    }
    // Neither another version nor a document cut short passes.
    _,e=doc_migrate(.Team,old[:len(old)-1])
    testing.expect_value(t,e,Error.Corrupt)
    for version in ([2]u16{4,7}) {
        (^Doc_Head)(raw_data(old)).version=version
        _,e=doc_migrate(.Team,old[:])
        testing.expect_value(t,e,Error.Corrupt)
    }
}

// Refs of versions 2 and 3 say nothing of a branch being protected.
@(test)
refs_before_protected_branches_migrate_once :: proc(t:^testing.T) {
    refs:=refs_make(context.temp_allocator)
    for k in 1..=3 {
        _,he:=refs_head_set(&refs,{0=u8(k)},{0=u8(k)},nil,1)
        testing.expect_value(t,he,Error.None)
    }
    bytes,_:=refs_bytes(&refs)
    head_bytes:=len(bytes)
    old:=make([dynamic]u8,context.temp_allocator)
    append(&old,..bytes)
    for name in ([2]string{"dev","main"}) {
        _,be:=refs_branch_move(&refs,name,{},{0=7},{0=1},1)
        testing.expect_value(t,be,Error.None)
    }
    bytes,_=refs_bytes(&refs)
    // The body of the old one: its branches, each without its last byte.
    BRANCH :: 2+32+32+8
    at:=size_of(Doc_Head)+5*2
    clear(&old)
    append(&old,..bytes[:at])
    for name in ([2]string{"dev","main"}) {
        append(&old,..bytes[at:][:BRANCH+len(name)])
        at+=BRANCH+len(name)+1
    }
    append(&old,..bytes[at:])
    testing.expect(t,len(old)==len(bytes)-2 && len(old)>head_bytes)
    for version in ([2]u16{2,3}) {
        (^Doc_Head)(raw_data(old)).version=version
        _,e:=refs_of_bytes(old[:])
        testing.expect_value(t,e,Error.Corrupt)
        for from in ([2][]u8{old[:],bytes}) {
            next,me:=doc_migrate(.Refs,from)
            testing.expect(t,me==.None && string(next)==string(bytes))
        }
        // One cut short is no document of any version.
        _,e=doc_migrate(.Refs,old[:size_of(Doc_Head)+40])
        testing.expect_value(t,e,Error.Corrupt)
    }
    for version in ([2]u16{1,5}) {
        (^Doc_Head)(raw_data(old)).version=version
        _,e:=doc_migrate(.Refs,old[:])
        testing.expect_value(t,e,Error.Corrupt)
    }
}
