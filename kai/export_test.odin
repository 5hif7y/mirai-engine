package kai

import "core:os"
import "core:testing"
import "core:time"
import "mirai:std/base"
import "mirai:store"

@(test)
detached_workspaces_freeze_one_revision_even_when_its_change_is_rewritten :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-detach")
    if folder=="" {return}
    s,e:=store.open(path_join(folder,"store"))
    if !testing.expect_value(t,e,store.Error.None) {return}
    defer store.close(&s)
    author:=identity_make()
    change:=Change{id=random_id(Change_Id),author=author.key}
    revisions:[2]Revision
    for text,i in ([]string{"original","rewritten"}) {
        address,put:=store.put(&s,transmute([]u8)text)
        if !testing.expect_value(t,put,store.Error.None) {return}
        tree,built:=tree_build(&s,[]File{{path="game/a.odin",kind=.File,address=address,size=u64(len(text))}})
        if !testing.expect_value(t,built,Error.None) {return}
        change.tree=tree
        revision,written:=change_put(&s,&change,&author)
        if !testing.expect_value(t,written,Error.None) {return}
        revisions[i]=revision
    }
    a,b,c:=path_join(folder,"a"),path_join(folder,"b"),path_join(folder,"c")
    for dir in ([]string{a,b,c}) {testing.expect_value(t,os.make_directory(dir),nil)}
    for bad in ([]string{"../outside",".kai/config",".mirai/kai/state","game//a"}) {
        testing.expect_value(t,workspace_detach(&s,revisions[0],a,{{path=bad}}),Error.Invalid_Argument)
    }
    testing.expect_value(t,workspace_detach(&s,revisions[0],a,{{path="assets/main",data=transmute([]u8)string("RAM")}}),Error.None)
    testing.expect_value(t,workspace_detach(&s,revisions[0],b),Error.None)
    testing.expect_value(t,workspace_detach(&s,revisions[1],c),Error.None)
    testing.expect_value(t,os.write_entire_file(path_join(a,"game/a.odin"),transmute([]u8)string("local")),nil)
    for x in ([]struct{root,path,want:string}{{a,"assets/main","RAM"},{a,"game/a.odin","local"},{b,"game/a.odin","original"},{c,"game/a.odin","rewritten"}}) {
        data,err:=os.read_entire_file(path_join(x.root,x.path),context.temp_allocator)
        testing.expect_value(t,err,nil)
        testing.expect_value(t,string(data),x.want)
        _,linked:=workspace_repo_of(x.root)
        testing.expect(t,!linked)
    }
    testing.expect(t,!os.exists(path_join(b,"assets/main")))
}

@(test)
a_tree_exports_once_without_workspace_state_or_links :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-export")
    if folder=="" {return}
    s,e:=store.open(path_join(folder,"store"))
    if !testing.expect_value(t,e,store.Error.None) {return}
    defer store.close(&s)
    root:=path_join(folder,"guest")
    if !testing.expect_value(t,os.make_directory(root),nil) {return}
    address,put:=store.put(&s,transmute([]u8)string("hello"))
    if !testing.expect_value(t,put,store.Error.None) {return}
    file:=File{path="game/text",kind=.File,address=address,size=5}
    for path in ([]string{".MiRAi/kai/workspace",".KAi/config","game/.git/config","unresolved"}) {
        bad:=file
        bad.path=path
        if path=="unresolved" {bad.kind=.Conflict}
        tree,build:=tree_build(&s,[]File{bad})
        if !testing.expect_value(t,build,Error.None) {return}
        testing.expect_value(t,tree_export(&s,tree,root),Error.Invalid_Argument)
    }
    empty:=File{path="empty",kind=.File,address=empty_address()}
    tree,build:=tree_build(&s,[]File{empty,file})
    if !testing.expect_value(t,build,Error.None) {return}
    testing.expect_value(t,tree_export(&s,tree,root,[]store.Hash{address}),Error.Missing)
    stopped:=true
    testing.expect_value(t,tree_export(&s,tree,root,stop=&stopped),Error.Unreachable)
    link:=path_join(folder,"link")
    if os.symlink(root,link)==nil {
        testing.expect_value(t,tree_export(&s,tree,link),Error.Invalid_Argument)
    }
    if !testing.expect_value(t,tree_export(&s,tree,root),Error.None) {return}
    testing.expect(t,!os.exists(path_join(root,".mirai")) && os.is_file(path_join(root,"empty")))
    bytes,read:=os.read_entire_file(path_join(root,file.path),context.temp_allocator)
    testing.expect(t,read==nil && string(bytes)=="hello")
    testing.expect_value(t,tree_export(&s,tree,root),Error.Invalid_Argument)
}

@(test)
exports_clone_only_unchanged_files_and_preserve_the_previous_project :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-reexport")
    if folder=="" {return}
    s,e:=store.open(path_join(folder,"store"))
    if !testing.expect_value(t,e,store.Error.None) {return}
    defer store.close(&s)
    data:=make([]u8,128<<10,context.temp_allocator)
    data[0]=7
    address,put:=store.put(&s,data)
    if !testing.expect_value(t,put,store.Error.None) {return}
    old:=path_join(folder,"old")
    fresh:=path_join(folder,"new")
    for root in ([]string{old,fresh}) {if !testing.expect_value(t,os.make_directory(root),nil) {return}}
    files:=[4]File{}
    for path,i in ([]string{"a-b","a/file","changed"}) {files[i]={path,.File,address,u64(len(data))}}
    small,small_put:=store.put(&s,data[:32])
    if !testing.expect_value(t,small_put,store.Error.None) {return}
    files[3]={"game/main.odin",.File,small,32}
    tree,built:=tree_build(&s,files[:])
    if !testing.expect_value(t,built,Error.None) {return}
    source:Tree_Export
    defer export_free(&source)
    if !testing.expect_value(t,tree_export(&s,tree,old,record=&source),Error.None) {return}
    {
        for f in files {
            row,known:=stat_find(&source.index,f.path)
            if !testing.expect(t,known) {return}
            // Simulate files older than the time resolution of the volume.
            old_time:=time.time_add(time.now(),-time.Hour)
            path:=path_join(old,f.path)
            if !testing.expect_value(t,os.change_times(path,old_time,old_time),nil) {return}
            info,err:=os.lstat(path,context.temp_allocator)
            if !testing.expect_value(t,err,nil) {return}
            row.mtime_ns=time.to_unix_nanoseconds(info.modification_time)
        }
    }
    export_seal(&source)
    // With just the tree and no payload, only a clone can supply the unchanged file.
    if probe:=path_join(folder,"probe");base.file_clone(path_join(old,"a-b"),probe,file_permissions(false)) {
        empty,opened:=store.open(path_join(folder,"metadata"))
        if !testing.expect_value(t,opened,store.Error.None) {return}
        defer store.close(&empty)
        one,put_tree:=tree_build(&empty,files[:1])
        if !testing.expect_value(t,put_tree,Error.None) {return}
        copy_root:=path_join(folder,"copy")
        if !testing.expect_value(t,os.make_directory(copy_root),nil) {return}
        both,two:=tree_build(&empty,{files[0],files[3]})
        if !testing.expect_value(t,two,Error.None) {return}
        detached:=export_source(old,&source.index)
        defer export_free(&detached)
        original,_:=stat_find(&source.index,files[3].path)
        original.flags|=STAT_ABSENT
        // A later workspace scan cannot change the clone job's metadata.
        testing.expect_value(t,tree_export(&empty,both,copy_root,previous=&detached),Error.None)
        original.flags&=~STAT_ABSENT
        testing.expect_value(t,os.write_entire_file(path_join(copy_root,files[3].path),data),nil)
        prior,read:=os.read_entire_file(path_join(old,files[3].path),context.temp_allocator)
        testing.expect(t,read==nil && len(prior)==32 && prior[0]==7)
        // Even an exact stat match cannot vouch for a file exposed too soon.
        row,_:=stat_find(&source.index,"a-b")
        row.flags|=STAT_RACY
        racy:=path_join(folder,"racy")
        if !testing.expect_value(t,os.make_directory(racy),nil) {return}
        testing.expect_value(t,tree_export(&empty,one,racy,previous=&source),Error.Missing)
        row.flags&=~STAT_RACY
        // The original inode behind a new directory link is no longer a source.
        nested:=path_join(old,"a")
        moved:=path_join(folder,"outside")
        if !testing.expect_value(t,os.rename(nested,moved),nil) {return}
        if os.symlink(moved,nested)==nil {
            linked,built:=tree_build(&empty,files[1:2])
            if !testing.expect_value(t,built,Error.None) {return}
            testing.expect_value(t,tree_export(&empty,linked,racy,previous=&source),Error.Missing)
            if !testing.expect_value(t,os.remove(nested),nil) {return}
        }
        if !testing.expect_value(t,os.rename(moved,nested),nil) {return}
    }
    local:=path_join(old,"a/file")
    if !testing.expect_value(t,os.write_entire_file(local,transmute([]u8)string("local")),nil) {return}
    data[0]=8
    changed,stored:=store.put(&s,data)
    if !testing.expect_value(t,stored,store.Error.None) {return}
    files[2].address=changed
    next,rebuilt:=tree_build(&s,files[:])
    if !testing.expect_value(t,rebuilt,Error.None) {return}
    testing.expect_value(t,tree_export(&s,next,fresh,[]store.Hash{address},previous=&source),Error.Missing)
    if !testing.expect_value(t,tree_export(&s,next,fresh,previous=&source),Error.None) {return}
    for f,i in files {
        path:=path_join(fresh,f.path)
        when ODIN_OS!=.Windows {
            info,e:=os.lstat(path,context.temp_allocator)
            testing.expect(t,e==nil && info.mode&os.Permissions_Execute_All=={})
        }
        bytes,read:=os.read_entire_file(path,context.temp_allocator)
        testing.expect(t,read==nil && u64(len(bytes))==f.size && bytes[0]==(i==2?8:7))
    }
    testing.expect_value(t,os.write_entire_file(path_join(fresh,"a-b"),data),nil)
    prior,read:=os.read_entire_file(path_join(old,"a-b"),context.temp_allocator)
    testing.expect(t,read==nil && len(prior)==len(data) && prior[0]==7)
    untouched,err:=os.read_entire_file(local,context.temp_allocator)
    testing.expect(t,err==nil && string(untouched)=="local")
}
