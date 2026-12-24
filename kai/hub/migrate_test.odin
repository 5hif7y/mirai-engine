package hub

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:kai/remote"
import "mirai:std/base"

// Every document under state, by name.
@(private="file")
documents :: proc(t:^testing.T,f:^Folder) -> map[string]string {
    all:=make(map[string]string,context.temp_allocator)
    names,e:=folder_list(f,"",context.temp_allocator)
    testing.expect_value(t,e,authority.Error.None)
    for name in names {
        bytes,_,ge:=folder_get(f,name,context.temp_allocator)
        testing.expect_value(t,ge,authority.Error.None)
        all[name]=string(bytes)
    }
    return all
}

// A folder of a server of the version before opens after one --migrate with
// all it held, and none of it before.
@(test)
a_folder_of_the_version_before_migrates_once :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-migrate")
    root:=rig_root(folder)
    sv:Server
    if !rig_start(t,&sv,folder) {return}
    running:=true
    defer if running {server_stop(&sv)}
    a,b:Machine
    if !machine_open(t,&a,rig_name(&sv),folder,"ana") {return}
    defer machine_close(&a)
    team,repo,_:=rig_team(t,&a)
    if !machine_open(t,&b,rig_name(&sv),folder,"ben") {return}
    defer machine_close(&b)
    secret,ie:=remote.invite_make(&a.l,team,.Writer,"Ben",3600)
    testing.expect_value(t,ie,kai.Error.None)
    _,je:=remote.invite_redeem(&b.l,team,secret,"Ben","laptop")
    testing.expect_value(t,je,kai.Error.None)
    second:=kai.random_id(kai.Team_Id)
    testing.expect_value(t,remote.team_create(&b.l,second,"second","Ben","laptop",{}),kai.Error.None)
    main:=rig_commit(t,&a.s,&a.identity,{{"readme","kept"}})
    testing.expect_value(t,remote.push_head(&a.l,&a.s,team,repo,main,nil),kai.Error.None)
    _,me:=remote.branch_move(&a.l,team,repo,"main",{},main)
    testing.expect_value(t,me,kai.Error.None)
    server_stop(&sv)
    running=false

    // Its folder as the version before kept it.
    f:Folder
    testing.expect(t,folder_init(&f,strings.concatenate({root,"/state"},context.temp_allocator),context.allocator))
    defer folder_destroy(&f)
    kept:=documents(t,&f)
    teams:=0
    refs_kept:=0
    for name,text in kept {
        old:=make([dynamic]u8,context.temp_allocator)
        append(&old,text)
        switch {
        case strings.has_prefix(name,"org/"):
            teams+=1
            inject_at(&old,24,1) // the plan after the head and the id
            old[6]=5
        case strings.has_prefix(name,"refs/"):
            refs_kept+=1
            // Its one branch, main, with nothing after when it moved.
            ordered_remove(&old,authority.DOC_HEAD_BYTES+5*2+2+len("main")+2*32+8)
            old[6]=2
        case: continue
        }
        _,version,_:=folder_get(&f,name,context.temp_allocator)
        _,e:=folder_put(&f,name,old[:],version)
        testing.expect_value(t,e,authority.Error.None)
    }
    testing.expect(t,teams==2 && refs_kept==1)
    // A server refuses it, and so does the step while a team does not read;
    // neither changes it.
    why,ok:=server_start(&sv,{root=root,host="127.0.0.1",port=-1})
    testing.expect(t,!ok && strings.contains(why,"--migrate"))
    broken:="org/00000000000000000000000000000001"
    _,pe:=folder_put(&f,broken,{1,2,3},{})
    testing.expect_value(t,pe,authority.Error.None)
    before:=documents(t,&f)
    testing.expect(t,strings.contains(server_migrate(root),broken))
    for name,text in documents(t,&f) {testing.expect_value(t,text,before[name])}
    os.remove(strings.concatenate({root,"/state/",broken},context.temp_allocator))

    for _ in 0..<2 {testing.expect_value(t,serve_command({"--migrate","--root",root}),0)}
    after:=documents(t,&f)
    testing.expect_value(t,len(after),len(kept))
    for name,text in kept {testing.expectf(t,after[name]==text,"%s is as it was",name)}
    verify_clean(t,folder)

    // A document restored from another version beside these is named,
    // and nothing is served; one that does not read stops nobody else's.
    for name,text in kept {
        refs:=strings.has_prefix(name,"refs/")
        if !refs && !strings.has_prefix(name,"org/") {continue}
        for x in ([]struct {step:i8,said:string}{{-1,"--migrate"},{1,"newer"}}) {
            other:=make([dynamic]u8,context.temp_allocator)
            append(&other,text)
            other[6]=u8(i8(other[6])+x.step)
            _,version,_:=folder_get(&f,name,context.temp_allocator)
            folder_put(&f,name,other[:],version)
            why,ok=server_start(&sv,{root=root,host="127.0.0.1",port=-1})
            testing.expectf(t,!ok && strings.contains(why,name) && strings.contains(why,x.said),
                            "%d: %s",x.step,why)
            if ok {server_stop(&sv)}
            _,version,_=folder_get(&f,name,context.temp_allocator)
            folder_put(&f,name,transmute([]u8)text,version)
        }
    }
    _,pe=folder_put(&f,broken,{1,2,3},{})
    testing.expect_value(t,pe,authority.Error.None)

    remote.session_close(&a.l)
    remote.session_close(&b.l)
    if !rig_start(t,&sv,folder) {return}
    running=true
    testing.expect_value(t,remote.session_open(&a.l,rig_name(&sv),a.identity),kai.Error.None)
    testing.expect_value(t,remote.session_open(&b.l,rig_name(&sv),b.identity),kai.Error.None)
    o,_,oe:=remote.team_read(&a.l,team)
    testing.expect(t,oe==.None && o.name=="studio" && len(o.members)==2 && len(o.repos)==1)
    refs,_,fe:=remote.refs_read(&b.l,team,repo)
    testing.expect(t,fe==.None && len(refs.branches)==1 && refs.branches[0].target==main)
}
