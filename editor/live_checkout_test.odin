package editor

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mirai:cook/build"
import "mirai:cook/workspace"
import vcs "mirai:kai"
import "mirai:project"
import "mirai:std/base"
import "mirai:store"

@(test)
live_code_hash_names_sources_by_content_and_relative_path :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    folder:=base.test_folder(t,"live-hash")
    if folder=="" {return}
    host,guest:=project.path(folder,"host"),project.path(folder,"guest")
    files:=[?]string{
        project.PROJECT_FILE,"game/a.odin","editor/b.odin","plugins/p/plugin.mirai",
        "plugins/p/runtime/sub/c.odin","plugins/p/shaders/d.slang","shaders/e.slang",
    }
    write :: proc(t:^testing.T,root,name,text:string) {
        path:=project.path(root,name)
        testing.expect_value(t,base.make_directory_all(os.dir(path)),nil)
        testing.expect_value(t,os.write_entire_file(path,transmute([]u8)text),nil)
    }
    for path in files {write(t,host,path,"one\ntwo")}
    for i:=len(files)-1;i>=0;i-=1 {write(t,guest,files[i],"one\r\ntwo")}
    hash,ok:=live_code_hash(host)
    if !testing.expect(t,ok) {return}
    for path in ([]string{"assets/sky.png",".mirai/gen/world.odin","game/worlds_gen_test.odin"}) {
        write(t,guest,path,"different")
    }
    same,read:=live_code_hash(guest)
    testing.expect(t,read && same==hash)
    // A test edit does not change a running library, but it changes which
    // candidate we can safely install. A package runs only once.
    write(t,guest,"game/a_test.odin","test")
    write(t,guest,"game/b_test.odin","other test")
    write(t,guest,"editor/sub/tools_test.odin","editor test")
    write(t,guest,"game/shaders/worlds_gen_test.odin","generated")
    packages:=make([dynamic]string)
    checked_tests,verified:=live_code_hash(guest,packages=&packages)
    testing.expect(t,verified && checked_tests!=hash)
    testing.expect(t,len(packages)==2 && packages[0]=="editor/sub" && packages[1]=="game")
    write(t,guest,"game/b_test.odin","revised")
    revised,complete:=live_code_hash(guest)
    testing.expect(t,complete && revised!=checked_tests)
    for name in ([]string{"game/a_test.odin","game/b_test.odin","editor/sub/tools_test.odin"}) {
        testing.expect_value(t,os.remove(project.path(guest,name)),nil)
    }
    for path in files {
        write(t,guest,path,"two\r\none")
        changed,found:=live_code_hash(guest)
        testing.expectf(t,found && changed!=hash,"%s affects the hash",path)
        write(t,guest,path,"one\ntwo")
    }
    // A mixed proposal adds one file, replaces one and keeps the bytes
    // under review, even where the digest normalizes line endings.
    changes:=[?]Live_Change{
        {path="game/a.odin",data=transmute([]u8)string("new\r\nbody")},
        {path="game/new.odin",data=transmute([]u8)string("added")},
        {path="assets/sky.png",data=transmute([]u8)string("other")},
        {path="game/a_test.odin",data=transmute([]u8)string("test")},
    }
    checked,combined:=live_code_hash(host,changes[:])
    testing.expect_value(t,string(changes[0].data),"new\r\nbody")
    write(t,guest,"game/a.odin","new\nbody")
    write(t,guest,"game/new.odin","added")
    write(t,guest,"game/a_test.odin","test")
    built,matches:=live_code_hash(guest)
    testing.expect(t,combined && matches && built==checked && checked!=hash)
    write(t,guest,"game/a.odin","one\ntwo")
    testing.expect_value(t,os.remove(project.path(guest,"game/new.odin")),nil)
    source:=project.path(guest,"game/a.odin")
    testing.expect_value(t,os.rename(source,project.path(guest,"game/renamed.odin")),nil)
    renamed,found:=live_code_hash(guest)
    testing.expect(t,found && renamed!=hash)
    if os.symlink(project.path(host,"game/a.odin"),source)==nil {
        _,linked:=live_code_hash(guest)
        testing.expect(t,!linked)
    }
}

@(test)
a_failed_incremental_guest_build_restores_the_previous_sources :: proc(t:^testing.T) {
    parent:=base.test_folder(t,"live-update")
    if parent=="" {return}
    a:=context.temp_allocator
    db,e:=store.open(project.path(parent,"store",allocator=a))
    if !testing.expect_value(t,e,store.Error.None) {return}
    defer store.close(&db)
    author:=vcs.identity_make()
    revision :: proc(t:^testing.T,s:^store.Store,author:^vcs.Identity,code,extra:string,
                    executable:=false,content:="package sample") -> vcs.Revision {
        files:=make([dynamic]vcs.File,context.temp_allocator)
        for item in ([3][2]string{{"game/main.odin",code},{extra,content},{"project.mirai",`{"name":"Guest"}`}}) {
            path,text:=item[0],item[1]
            address,put:=store.put(s,transmute([]u8)text)
            if !testing.expect_value(t,put,store.Error.None) {return {}}
            kind:=vcs.Entry_Kind.Executable if path==extra && executable else vcs.Entry_Kind.File
            append(&files,vcs.File{path=path,kind=kind,address=address,size=u64(len(text))})
        }
        slice.sort_by(files[:],proc(left,right:vcs.File) -> bool {return left.path<right.path})
        tree,built:=vcs.tree_build(s,files[:])
        if !testing.expect_value(t,built,vcs.Error.None) {return {}}
        change:=vcs.Change{id=vcs.random_id(vcs.Change_Id),tree=tree,author=author.key}
        rev,written:=vcs.change_put(s,&change,author)
        testing.expect_value(t,written,vcs.Error.None)
        return rev
    }
    old,next:Live_Open
    old.root=live_checkout_new(parent,&old.lock)
    if !testing.expect(t,old.root!="") {return}
    defer live_checkout_release(old.root,&old.lock)
    old.revision=revision(t,&db,&author,"package game","game/old.odin")
    if !testing.expect_value(t,vcs.workspace_detach(&db,old.revision,old.root),vcs.Error.None) {return}
    old.code,_=live_code_hash(old.root)
    for path in ([]string{"assets/scenes/a.scene","settings.mirai","shaders/a.slang",
        "plugins/game/logic.odin","game/.private/helper.odin","game/shaders/shaders_gen.odin",
        "game/OLD.odin","game/data.txt"}) {
        other:=revision(t,&db,&author,"broken",path)
        _,allowed:=live_source_changes(&db,old.revision,other)
        testing.expectf(t,!allowed,"%s requires a new checkout",path)
    }
    script:=revision(t,&db,&author,"broken","game/script.odin",true)
    _,allowed:=live_source_changes(&db,old.revision,script)
    testing.expect(t,!allowed)
    scene:="assets/main.scene"
    first:=revision(t,&db,&author,"package game",scene)
    saved:=revision(t,&db,&author,"broken",scene,content="snapshot")
    for path in ([]string{"","assets/other.scene",scene}) {
        edits,ok:=live_source_changes(&db,first,saved,path)
        testing.expect(t,ok==(path==scene) && (!ok || len(edits)==2))
    }
    _,moved:=live_source_changes(&db,old.revision,saved,scene)
    testing.expect(t,!moved,"A newly created scene needs a fresh export")
    empty,ready:=live_source_files(&db,old.root,{{path="game/empty.odin",after={address=vcs.empty_address()}}})
    testing.expect(t,ready && len(empty)==1 && empty[0].other_present && len(empty[0].other)==0)
    next.revision=revision(t,&db,&author,"broken","editor/new.odin")
    changes,ok:=live_source_changes(&db,old.revision,next.revision)
    if !testing.expect(t,ok && len(changes)==3) {return}
    main:=project.path(old.root,"game/main.odin",allocator=a)
    testing.expect_value(t,os.write_entire_file(main,"package GAME"),nil)
    _,same:=live_source_files(&db,old.root,changes)
    testing.expect(t,!same,"A same-size file from outside the base cannot be replaced")
    testing.expect_value(t,os.write_entire_file(main,"package game"),nil)
    job:=Collab_Link{previous=&old,prepare=&next,s=&db,engine=parent,runs=parent}
    path:=project.path(old.root,workspace.BUILD_FOLDER_LOCK,allocator=a)
    lock,taken,_,_:=workspace.lock_take(path,"other build")
    if !testing.expect(t,taken) {return}
    updated,problem:=live_update_sources(&job,changes)
    workspace.lock_release(&lock)
    testing.expect(t,!updated && problem=="","A busy build requires a fresh checkout")
    delete(problem)
    updated,problem=live_update_sources(&job,changes)
    defer delete(problem)
    testing.expect(t,!updated && problem!="")
    hash,valid:=live_code_hash(old.root)
    testing.expect(t,valid && hash==old.code && !os.exists(project.path(old.root,"editor/new.odin",allocator=a)))
    testing.expect(t,os.is_file(project.path(old.root,"game/old.odin",allocator=a)) && old.lock.held)
    target:=project.path(old.root,"editor",allocator=a)
    if os.remove(target)==nil && os.symlink(parent,target)==nil {
        _,ready:=live_source_files(&db,old.root,changes)
        testing.expect(t,!ready,"Never patch through a link")
    }
}

@(test)
a_fresh_checkout_keeps_the_guest_chat_only_within_the_same_session :: proc(t:^testing.T) {
    parent:=base.test_folder(t,"live-chat")
    old,next:Live_Open
    old.root=live_checkout_new(parent,&old.lock)
    defer live_checkout_release(old.root,&old.lock)
    next.root=live_checkout_new(parent,&next.lock)
    defer live_checkout_release(next.root,&next.lock)
    if !testing.expect(t,old.root!="" && next.root!="") {return}
    a:=context.temp_allocator
    from:=project.path(old.root,".mirai/ai/chat.db",allocator=a)
    to:=project.path(next.root,".mirai/ai/chat.db",allocator=a)
    testing.expect_value(t,base.make_directory_all(os.dir(from)),nil)
    testing.expect_value(t,base.make_directory_all(project.path(next.root,".mirai",allocator=a)),nil)
    testing.expect_value(t,os.write_entire_file(from,"guest"),nil)
    old.client,next.client=1,2
    testing.expect(t,live_checkout_chats(&old,&next) && os.exists(from) && !os.exists(to))
    next.client=old.client
    testing.expect(t,live_checkout_chats(&old,&next) && !os.exists(from))
    data,read:=os.read_entire_file(to,a)
    testing.expect(t,read==nil && string(data)=="guest")
    testing.expect(t,live_checkout_chats(&next,nil) && os.exists(to))
}

@(test)
live_checkout_reclaims_a_crashed_guest_and_keeps_the_one_in_use :: proc(t:^testing.T) {
    parent:=base.test_folder(t,"live-guest")
    if parent=="" {return}
    first,second:workspace.Lock
    active:=live_checkout_new(parent,&first)
    if !testing.expect(t,active!="" && first.held) {return}
    kept:=strings.clone(active,context.temp_allocator)
    defer {
        live_checkout_release(active,&first)
        testing.expect(t,!os.exists(kept))
    }
    other:=live_checkout_new(parent,&second)
    if !testing.expect(t,other!="" && other!=active && second.held) {return}
    defer delete(other)
    testing.expect(t,os.is_dir(active) && os.is_dir(other))
    outside:=project.path(parent,"keep",allocator=context.temp_allocator)
    testing.expect_value(t,os.make_directory(outside),nil)
    _=os.symlink(outside,project.path(other,"link",allocator=context.temp_allocator))
    workspace.lock_release(&second)
    live_checkout_sweep(parent)
    testing.expect(t,os.is_dir(outside) && os.is_dir(active) && !os.exists(other))
}

@(test)
live_checkout_build_refuses_missing_plugins_and_a_different_engine :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"live-build")
    if folder=="" {return}
    root:=project.path(folder,"guest",allocator=context.temp_allocator)
    if !testing.expect_value(t,os.make_directory(root),nil) {return}
    manifest:=project.path(root,project.PROJECT_FILE,allocator=context.temp_allocator)
    for c in ([]struct{text,want:string}{
        {`{"name":"Guest","sources":[{"name":"p","url":"../outside","commit":"1234567890123456789012345678901234567890"}]}`,"Git plugins"},
        {`{"name":"Guest"}`,"Engine_Defines"},
    }) {
        testing.expect_value(t,os.write_entire_file(manifest,transmute([]u8)c.text),nil)
        why:=live_checkout_build(root,folder,root,"",nil)
        defer delete(why)
        testing.expectf(t,strings.contains(why,c.want),"%s: %s",c.want,why)
    }
}

// A checkout with a built editor can exercise the real guest build, including
// the check against the libraries that will load it, without opening a window.
@(test)
live_checkout_builds_the_guest_library_in_its_own_directory :: proc(t:^testing.T) {
    engine,_:=os.lookup_env("MIRAI_ROOT",context.temp_allocator)
    paths:=build.engine_paths(engine,build.ENGINE_MODE_HERE,context.temp_allocator)
    if !os.is_file(paths.stamp) {return}
    parent:=base.test_folder(t,"live-build-guest")
    if parent=="" {return}
    lock:workspace.Lock
    root:=live_checkout_new(parent,&lock)
    if !testing.expect(t,root!="") {return}
    defer live_checkout_release(root,&lock)
    write :: proc(root,value:string) {
        a:=context.temp_allocator
        _=os.write_entire_file(project.path(root,project.PROJECT_FILE,allocator=a),`{"name":"Guest"}`)
        _=os.make_directory(project.path(root,"game",allocator=a))
        code:=strings.concatenate({"package game\nvalue :: proc() -> int {return ",value,"}\n"},a)
        _=os.write_entire_file(project.path(root,"game/game.odin",allocator=a),code)
    }
    write(root,"1")
    why:=live_checkout_build(root,engine,paths.folder,"",nil)
    defer delete(why)
    if !testing.expect_value(t,why,"") {return}
    testing.expect(t,build.target_stamp_of(root,.Editor,context.temp_allocator)!="")
    testing.expect(t,!os.exists(project.path(root,".mirai/kai",allocator=context.temp_allocator)))
    // The personal checkout may be dirty, and have stale links from a move.
    // A change of host logic relinks the same editor objects under the new root.
    next_lock:workspace.Lock
    next:=live_checkout_new(parent,&next_lock)
    if !testing.expect(t,next!="") {return}
    defer live_checkout_release(next,&next_lock)
    private:=[]string{"chat","build/project.lock","build/project.owner","build/moved.link"}
    for name in private {
        testing.expect_value(t,os.write_entire_file(project.path(root,".mirai",name,allocator=context.temp_allocator),"private"),nil)
    }
    moved:=project.path(root,".mirai/build/moved.link",allocator=context.temp_allocator)
    testing.expect_value(t,os.write_entire_file(moved,"1\n/tmp/another/.mirai/build/o/foo\nlink\n"),nil)
    write(root,"uncommitted")
    write(next,"2")
    result:=live_checkout_build(next,engine,paths.folder,"",nil,root)
    defer delete(result)
    if !testing.expect_value(t,result,"") {return}
    personal,_:=os.read_entire_file(project.path(root,"game/game.odin",allocator=context.temp_allocator),context.temp_allocator)
    testing.expect(t,strings.contains(string(personal),"uncommitted"))
    for name in private {
        testing.expect(t,!os.exists(project.path(next,".mirai",name,allocator=context.temp_allocator)))
    }
    objects :: proc(root:string) -> string {
        record,_:=os.read_entire_file(project.path(root,".mirai/build/editor.link",allocator=context.temp_allocator),context.temp_allocator)
        _,_,rest:=strings.partition(string(record),"\n")
        folder,_,_:=strings.partition(rest,"\n")
        return folder
    }
    first:=objects(root)
    if !testing.expect(t,strings.has_prefix(first,root)) {return}
    testing.expect(t,os.is_dir(first))
    testing.expect_value(t,objects(next),strings.concatenate({next,first[len(root):]},context.temp_allocator))
}
