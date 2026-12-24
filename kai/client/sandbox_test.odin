package client

import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "mirai:std/base"
import "mirai:store"
import vcs "mirai:kai"
import "mirai:kai/remote"

@(private="file")
put :: proc(t:^testing.T,root,path,text:string,loc:=#caller_location) {
    full:=strings.concatenate({root,"/",path},context.temp_allocator)
    if dir,_:=os.split_path(full);dir!="" {os.make_directory_all(dir)}
    testing.expect(t,os.write_entire_file(full,transmute([]u8)text)==nil,loc=loc)
    old:=time.time_add(time.now(),-time.Hour)
    os.change_times(full,old,old)
}

@(private="file")
get :: proc(root,path:string) -> string {
    bytes,e:=os.read_entire_file(strings.concatenate({root,"/",path},context.temp_allocator),context.temp_allocator)
    return e==nil?string(bytes):"<missing>"
}

@(private="file")
machine :: proc(t:^testing.T,name:string) -> (folder:string,s:store.Store,ok:bool) {
    folder=base.test_folder(t,name)
    if folder=="" {return}
    e:store.Error
    s,e=store.open(strings.concatenate({folder,"/store"},context.temp_allocator))
    if !testing.expect_value(t,e,store.Error.None) {return}
    return folder,s,true
}

// A sandbox takes the project back where it began, in place: the files an
// agent edited, added and removed, its commits and branches, as often
// as one is entered. Entering twice, leaving outside one and either
// while an editor holds the workspace are refused with why.
@(test)
a_sandbox_takes_the_project_back_where_it_began :: proc(t:^testing.T) {
    folder,s,ok:=machine(t,"kai-sandbox")
    if !ok {return}
    defer store.close(&s)
    root:=strings.concatenate({folder,"/game"},context.temp_allocator)
    put(t,root,"project.mirai","{\"name\": \"Sandbox\"}\n")
    put(t,root,"assets/kept.txt","as it was\n")
    put(t,root,"assets/gone.txt","removed in the sandbox\n")
    p:Project
    if !testing.expect_value(t,project_create(&p,root,&s),vcs.Error.None) {return}
    // Unsnapshotted when the sandbox starts: the sandbox keeps it too.
    put(t,root,"assets/draft.txt","not committed yet\n")
    why:string
    testing.expect_value(t,sandbox_enter(root,&s,&why),vcs.Error.Locked)
    testing.expect(t,strings.contains(why,"holds this project"),why)
    project_close(&p)
    _,le:=sandbox_leave(root,&s,&why)
    testing.expect_value(t,le,vcs.Error.Missing)
    if !testing.expectf(t,sandbox_enter(root,&s,&why)==.None,"enter: %s",why) {return}
    testing.expect(t,sandbox_active(root),"the project is in a sandbox")
    testing.expect_value(t,sandbox_enter(root,&s,&why),vcs.Error.Invalid_Argument)

    for commits in ([]bool{true,false}) {
        put(t,root,"assets/kept.txt","changed in the sandbox\n")
        put(t,root,"assets/new.txt","added in the sandbox\n")
        os.remove(strings.concatenate({root,"/assets/gone.txt"},context.temp_allocator))
        if commits {
            if !testing.expect_value(t,project_open(&p,root,&s),vcs.Error.None) {return}
            _,ne:=working_new(&p.workspace,nil,"",nil,closing="sandbox commit")
            testing.expect_value(t,ne,vcs.Error.None)
            testing.expect_value(t,vcs.branch_new(&p.workspace.repo,"sandbox"),vcs.Error.None)
            project_close(&p)
        }
        changed,e:=sandbox_leave(root,&s,&why)
        if !testing.expectf(t,e==.None,"leave: %v %s",e,why) {return}
        testing.expectf(t,len(changed)==3,"the three files the sandbox touched are written again: %v",changed)
        testing.expect_value(t,get(root,"assets/kept.txt"),"as it was\n")
        testing.expect_value(t,get(root,"assets/gone.txt"),"removed in the sandbox\n")
        testing.expect_value(t,get(root,"assets/new.txt"),"<missing>")
        testing.expect_value(t,get(root,"assets/draft.txt"),"not committed yet\n")
        testing.expect(t,!sandbox_active(root))
        if !testing.expect_value(t,project_open(&p,root,&s),vcs.Error.None) {return}
        testing.expect(t,vcs.view_branch(&p.workspace.repo.view,"sandbox")==nil,"the sandbox's branch is taken back")
        rows:=make([dynamic]Log_Row,context.temp_allocator)
        log(&p.workspace,nil,0,&rows)
        for row in rows {testing.expect(t,row.commit.description!="sandbox commit","the sandbox's commit is no visible commit")}
        project_close(&p)
        if commits {testing.expect_value(t,sandbox_enter(root,&s,&why),vcs.Error.None)}
    }
}

// A sibling workspace is made beside a project an editor holds, from its
// working copy's parent, and taken out again; the last workspace of a
// repository is not.
@(test)
a_sibling_workspace_is_added_and_removed :: proc(t:^testing.T) {
    folder,s,ok:=machine(t,"kai-sibling")
    if !ok {return}
    defer store.close(&s)
    root:=strings.concatenate({folder,"/game"},context.temp_allocator)
    sibling:=strings.concatenate({folder,"/game-agent"},context.temp_allocator)
    put(t,root,"project.mirai","{\"name\": \"Sibling\"}\n")
    put(t,root,"assets/a.txt","a\n")
    p,q:Project
    if !testing.expect_value(t,project_create(&p,root,&s),vcs.Error.None) {return}
    defer project_close(&p)
    _,ne:=working_new(&p.workspace,nil,"",nil,closing="first")
    testing.expect_value(t,ne,vcs.Error.None)
    why:string
    if !testing.expectf(t,project_workspace_add(&q,sibling,&s,root,&why)==.None,"add: %s",why) {return}
    testing.expect_value(t,get(sibling,"assets/a.txt"),"a\n")
    project_close(&q)
    testing.expect_value(t,project_workspace_add(&q,sibling,&s,root,&why),vcs.Error.Invalid_Argument)
    testing.expect(t,strings.contains(why,"not empty"),why)
    put(t,sibling,"assets/b.txt","made by the agent\n")
    kept,left,re:=project_workspace_remove(sibling,&s,&why)
    testing.expectf(t,re==.None && kept!={} && len(left)==0 && !os.exists(sibling),"removed, its edit kept, the folder gone: %v %s %v",re,why,left)
    project_close(&p)
    _,_,re=project_workspace_remove(root,&s,&why)
    testing.expect_value(t,re,vcs.Error.Invalid_Argument)
    testing.expect(t,strings.contains(why,"only workspace"),why)
    testing.expect_value(t,project_open(&p,root,&s),vcs.Error.None)
}

// A branch opened in a folder of its own closes from the project's: what was
// not committed there is a commit of it, the files a commit holds leave the
// folder, and what none holds stays, named. The branch this folder is on,
// one no folder has open and one there is not are refused.
@(test)
a_branch_opens_in_a_folder_and_closes :: proc(t:^testing.T) {
    folder,s,ok:=machine(t,"kai-branch-in")
    if !ok {return}
    defer store.close(&s)
    m:remote.Machine
    if !testing.expect_value(t,remote.machine_open(&m,&s),vcs.Error.None) {return}
    defer remote.machine_close(&m)
    root:=strings.concatenate({folder,"/game"},context.temp_allocator)
    beside:=strings.concatenate({folder,"/hero"},context.temp_allocator)
    put(t,root,".kaiignore","*.log\n")
    put(t,root,"a.txt","a\n")
    p,q:Project
    if !testing.expect_value(t,project_create(&p,root,&s),vcs.Error.None) {return}
    defer project_close(&p)
    commit(&p,&m,"first",nil,nil)
    if !testing.expectf(t,project_workspace_add(&q,beside,&s,root,&m.why,branch="hero",t=&m)==.None,"%s",m.why) {return}
    project_close(&q)
    put(t,beside,"sub/b.txt","not committed\n")
    put(t,beside,"run.log","ignored\n")
    for x in ([][2]string{{"main","this folder"},{"nope","no branch"}}) {
        _,e:=branch_close(&p,&m,x[0])
        testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,x[1]),"%s: %v %s",x[0],e,m.why)
    }
    said,e:=branch_close(&p,&m,"hero")
    testing.expectf(t,e==.None && strings.contains(said,"run.log"),"%v %s %s",e,m.why,said)
    testing.expect(t,get(beside,"run.log")=="ignored\n" && !project_exists(beside))
    testing.expect(t,get(beside,"a.txt")=="<missing>" && !os.exists(strings.concatenate({beside,"/sub"},context.temp_allocator)))
    plan,_:=switch_plan(&p,&m,"hero")
    _,e=switch_to(&p,&m,plan,nil)
    testing.expectf(t,e==.None && get(root,"sub/b.txt")=="not committed\n","the branch holds what was not committed: %v %s",e,m.why)
    _,e=branch_close(&p,&m,"main")
    testing.expect(t,e==.Invalid_Argument && strings.contains(m.why,"no other folder"),m.why)
}

// Another workspace or checkout is never inside a folder a branch opens in or
// closes, nor among what a sandbox takes back: each is refused, with nothing
// touched, naming it. What Kai does not know by name stays.
@(test)
a_folder_that_holds_another_is_not_closed :: proc(t:^testing.T) {
    folder,s,ok:=machine(t,"kai-nested")
    if !ok {return}
    defer store.close(&s)
    m:remote.Machine
    if !testing.expect_value(t,remote.machine_open(&m,&s),vcs.Error.None) {return}
    defer remote.machine_close(&m)
    at :: proc(parts:..string) -> string {return strings.concatenate(parts,context.temp_allocator)}
    root,hero:=at(folder,"/game"),at(folder,"/hero")
    put(t,root,"a.txt","a\n")
    p,q,x:Project
    if !testing.expect_value(t,project_create(&p,root,&s),vcs.Error.None) {return}
    defer project_close(&p)
    commit(&p,&m,"first",nil,nil)
    os.make_directory_all(at(folder,"/links"))
    testing.expect(t,os.symlink(root,at(folder,"/links/game"))==nil)
    for inside in ([]string{at(root,"/sub"),at(root,"/.kai/inner"),at(folder,"/links/game/sub"),at(folder,"/links/../game/sub")}) {
        e:=project_workspace_add(&q,inside,&s,root,&m.why,branch="hero",t=&m)
        testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,"inside the workspace") && !os.exists(inside),"%s: %v %s",inside,e,m.why)
    }
    if !testing.expectf(t,project_workspace_add(&q,hero,&s,root,&m.why,branch="hero",t=&m)==.None,"%s",m.why) {return}
    project_close(&q)
    put(t,hero,"b.txt","not committed\n")
    for inner in ([]string{"/.kai/inner","/deep/inner"}) {
        put(t,at(hero,inner),"new.txt","only here\n")
        if !testing.expect_value(t,project_create(&x,at(hero,inner),&s),vcs.Error.None) {return}
        project_close(&x)
        _,e:=branch_close(&p,&m,"hero")
        testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,inner),"%s: %v %s",inner,e,m.why)
        testing.expect(t,get(at(hero,inner),"new.txt")=="only here\n" && get(hero,"b.txt")=="not committed\n")
        os.remove_all(at(hero,inner))
    }
    put(t,hero,"vendor/.git","gitdir: elsewhere\n")
    _,e:=branch_close(&p,&m,"hero")
    testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,"/vendor") && get(hero,"a.txt")=="a\n","%v %s",e,m.why)
    os.remove_all(at(hero,"/vendor"))
    put(t,hero,".kai/notes.txt","not Kai's\n")
    said:string
    said,e=branch_close(&p,&m,"hero")
    testing.expectf(t,e==.None && strings.contains(said,"no commit holds: .kai/") && get(hero,".kai/notes.txt")=="not Kai's\n","%v %s %s",e,m.why,said)

    // What no snapshot takes is none of a sandbox's: only a workspace among the files stops one.
    project_close(&p)
    put(t,root,".mirai/cache/.git","gitdir: elsewhere\n")
    put(t,root,"early/new.txt","only here\n")
    if !testing.expect_value(t,project_create(&x,at(root,"/early"),&s),vcs.Error.None) {return}
    project_close(&x)
    e=sandbox_enter(root,&s,&m.why)
    testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,"early") && !sandbox_active(root),"%v %s",e,m.why)
    os.remove_all(at(root,"/early"))
    if !testing.expectf(t,sandbox_enter(root,&s,&m.why)==.None,"%s",m.why) {return}
    put(t,root,"sub/new.txt","only here\n")
    if !testing.expect_value(t,project_create(&x,at(root,"/sub"),&s),vcs.Error.None) {return}
    project_close(&x)
    _,e=sandbox_leave(root,&s,&m.why)
    testing.expectf(t,e==.Blocked && strings.contains(m.why,"sub is another workspace") && project_exists(at(root,"/sub")),"%v %s",e,m.why)
    os.remove_all(at(root,"/sub"))
    _,e=sandbox_leave(root,&s,&m.why)
    testing.expectf(t,e==.None,"%v %s",e,m.why)
}

// A close cut midway ends with the next one: among the files, with the
// folder refusing any other use meanwhile, or once its state is gone.
@(test)
a_close_cut_midway_ends_with_the_next :: proc(t:^testing.T) {
    folder,s,ok:=machine(t,"kai-close-cut")
    if !ok {return}
    defer store.close(&s)
    m:remote.Machine
    if !testing.expect_value(t,remote.machine_open(&m,&s),vcs.Error.None) {return}
    defer remote.machine_close(&m)
    root:=strings.concatenate({folder,"/game"},context.temp_allocator)
    hero:=strings.concatenate({folder,"/hero"},context.temp_allocator)
    put(t,root,"a.txt","a\n")
    p,q:Project
    if !testing.expect_value(t,project_create(&p,root,&s),vcs.Error.None) {return}
    defer project_close(&p)
    commit(&p,&m,"first",nil,nil)
    for state_gone,k in ([]bool{false,true}) {
        if !testing.expectf(t,project_workspace_add(&q,hero,&s,root,&m.why,branch="hero",t=&m)==.None,"%s",m.why) {return}
        put(t,hero,"b.txt",k==0?"one\n":"two\n")
        _,se:=snapshot(&q.workspace)
        testing.expect_value(t,se,vcs.Error.None)
        repo,id:=q.workspace.repo.id,q.workspace.repo.workspace
        project_close(&q)
        mark:=strings.concatenate({string(repo[:]),string(id[:]),"hero"},context.temp_allocator)
        put(t,hero,".kai/closing",mark)
        files:=[]string{"/a.txt","/b.txt","/.kaiignore","/.kai/workspace"}
        for gone in files[:state_gone?4:1] {
            os.remove(strings.concatenate({hero,gone},context.temp_allocator))
        }
        if !state_gone {
            testing.expect_value(t,project_open(&q,hero,&s),vcs.Error.None)
            _,se=snapshot(&q.workspace)
            testing.expect(t,se==.Blocked && strings.contains(vcs.workspace_why(&q.workspace,se),"--close"))
            project_close(&q)
        }
        said,e:=branch_close(&p,&m,"hero")
        testing.expectf(t,e==.None && !os.exists(hero) && len(p.workspace.repo.view.workspaces)==1,"%v %s %s",e,m.why,said)
        plan,_:=switch_plan(&p,&m,"hero")
        _,e=switch_to(&p,&m,plan,nil)
        testing.expect(t,e==.None && get(root,"a.txt")=="a\n" && get(root,"b.txt")==(k==0?"one\n":"two\n"),"the branch holds every file")
        plan,_=switch_plan(&p,&m,"main")
        _,e=switch_to(&p,&m,plan,nil)
        testing.expect_value(t,e,vcs.Error.None)
    }

    // Cut as it took files away: what no commit holds gets its name again, or
    // stays under another when something was saved there since.
    if !testing.expectf(t,project_workspace_add(&q,hero,&s,root,&m.why,branch="hero",t=&m)==.None,"%s",m.why) {return}
    put(t,hero,"sub/c.txt","c\n")
    put(t,hero,"sub/d.txt","d\n")
    _,se:=snapshot(&q.workspace)
    testing.expect_value(t,se,vcs.Error.None)
    repo,id:=q.workspace.repo.id,q.workspace.repo.workspace
    project_close(&q)
    put(t,hero,".kai/closing",strings.concatenate({string(repo[:]),string(id[:]),"hero"},context.temp_allocator))
    os.rename(strings.concatenate({hero,"/a.txt"},context.temp_allocator),strings.concatenate({hero,"/a.txt.0123456789abcdef.old.kai-tmp"},context.temp_allocator))
    os.remove(strings.concatenate({hero,"/sub/c.txt"},context.temp_allocator))
    put(t,hero,"sub/c.txt.0123456789abcdef.old.kai-tmp","saved alone\n")
    put(t,hero,"sub/d.txt.0123456789abcdef.old.kai-tmp","saved first\n")
    put(t,hero,"sub/d.txt","saved second\n")
    said,e:=branch_close(&p,&m,"hero")
    testing.expectf(t,e==.None && strings.contains(said,"sub/, sub/c.txt, sub/d.txt, sub/d.txt."),"%v %s %s",e,m.why,said)
    testing.expect(t,get(hero,"a.txt")=="<missing>" && get(hero,"sub/c.txt")=="saved alone\n" && get(hero,"sub/d.txt")=="saved second\n")
    listed,_:=os.read_all_directory_by_path(strings.concatenate({hero,"/sub"},context.temp_allocator),context.temp_allocator)
    testing.expect_value(t,len(listed),3)
    for x in listed {
        if strings.has_suffix(x.name,".saved") {testing.expect_value(t,get(hero,strings.concatenate({"sub/",x.name},context.temp_allocator)),"saved first\n")}
    }
}
