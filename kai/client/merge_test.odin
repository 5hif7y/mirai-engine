package client

import "core:fmt"
import "core:strings"
import "core:testing"
import "mirai:kai/remote"
import vcs "mirai:kai"
import "mirai:std/base"
import "mirai:store"

// A machine in no team with a project on main, of one commit.
@(private)
Solo :: struct {
    root:string,
    s:store.Store,
    m:remote.Machine,
    p:Project,
}

@(private)
solo_open :: proc(t:^testing.T,x:^Solo,name:string) -> bool {
    folder:=base.test_folder(t,name)
    if folder=="" {return false}
    e:store.Error
    x.s,e=store.open(strings.concatenate({folder,"/store"},context.temp_allocator))
    if !testing.expect_value(t,e,store.Error.None) {return false}
    if !testing.expect_value(t,remote.machine_open(&x.m,&x.s),vcs.Error.None) {return false}
    x.root=strings.concatenate({folder,"/game"},context.temp_allocator)
    write(t,x.root,"a.txt","one\ntwo\nthree\nfour\nfive\n")
    if !testing.expect_value(t,project_create(&x.p,x.root,&x.s),vcs.Error.None) {return false}
    solo_commit(t,x,"first")
    return true
}

@(private)
solo_close :: proc(x:^Solo) {
    project_close(&x.p)
    remote.machine_close(&x.m)
    store.close(&x.s)
}

@(private)
solo_commit :: proc(t:^testing.T,x:^Solo,description:string,loc:=#caller_location) -> vcs.Revision {
    revision,e:=commit(&x.p,&x.m,description,nil,nil)
    testing.expectf(t,e==.None,"commit %s: %v %s",description,e,x.m.why,loc=loc)
    return revision
}

@(private)
solo_switch :: proc(t:^testing.T,x:^Solo,name:string,loc:=#caller_location) {
    plan,e:=switch_plan(&x.p,&x.m,name)
    if e==.None {_,e=switch_to(&x.p,&x.m,plan,nil)}
    testing.expectf(t,e==.None,"switch %s: %v %s",name,e,x.m.why,loc=loc)
}

// Where the branch name stands, zero when there is none.
@(private)
solo_stands :: proc(x:^Solo,name:string) -> vcs.Revision {
    r:=&x.p.workspace.repo
    b:=vcs.view_branch(&r.view,name)
    if b==nil {return {}}
    at,_:=vcs.branch_stands(r,b)
    return at
}

@(private)
solo_text :: proc(x:^Solo,revision:vcs.Revision) -> string {
    c,_:=vcs.commit_get(&x.s,revision,context.temp_allocator)
    return commit_text(c.id)
}

// A merge moves a branch with nothing of its own forward, and else commits
// both, what was not committed first; a conflict waits for the commit that
// ends it. One undo takes each back.
@(test)
a_merge_moves_forward_or_commits_both :: proc(t:^testing.T) {
    x:Solo
    if !solo_open(t,&x,"kai-merge") {return}
    defer solo_close(&x)
    merges :: proc(t:^testing.T,x:^Solo,name:string,says:..string,loc:=#caller_location) -> Taken {
        taken,e:=merge(&x.p,&x.m,name,nil)
        testing.expectf(t,e==.None,"merge %s: %v %s",name,e,x.m.why,loc=loc)
        for word in says {testing.expectf(t,strings.contains(taken_text(&x.p,taken),word),"%q says %q",taken_text(&x.p,taken),word,loc=loc)}
        return taken
    }
    branch_new(&x.p,&x.m,"hero")
    write(t,x.root,"hero.txt","hero\n")
    hero:=solo_commit(t,&x,"hero")
    solo_switch(t,&x,"main")
    merges(t,&x,"hero","main moved forward to hero")
    testing.expect(t,solo_stands(&x,"main")==hero && read_text(x.root,"hero.txt")=="hero\n")
    testing.expect_value(t,branches_taken_text(&x.p.workspace),"Removed branch hero: main holds all of it.")
    merges(t,&x,solo_text(&x,hero),"holds all of","already")

    // Both moved, and main has an edit nobody committed.
    branch_new(&x.p,&x.m,"hero")
    write(t,x.root,"a.txt","ONE, by hero\ntwo\nthree\nfour\nfive\n")
    hero=solo_commit(t,&x,"hero's line")
    solo_switch(t,&x,"main")
    write(t,x.root,"a.txt","one\ntwo\nthree\nfour\nFIVE, by main\n")
    taken:=merges(t,&x,"hero","Merged hero into main, as commit","What you had not committed is kept as commit")
    c,_:=vcs.commit_get(&x.s,taken.commit,context.temp_allocator)
    testing.expectf(t,c.description=="Merge hero into main" && len(c.parents)==2 && c.parents[1]==hero && solo_stands(&x,"main")==taken.commit,"%v",c)
    testing.expect_value(t,read_text(x.root,"a.txt"),"ONE, by hero\ntwo\nthree\nfour\nFIVE, by main\n")
    undo(&x.p.workspace,&x.m,1,"",nil)
    testing.expect(t,read_text(x.root,"a.txt")=="one\ntwo\nthree\nfour\nFIVE, by main\n" && solo_stands(&x,"main")!=taken.commit)
    testing.expect(t,solo_stands(&x,"hero")==hero,"the undo brings the branch back too")

    // One line both changed: the merge waits.
    write(t,x.root,"a.txt","ONE, by main\ntwo\nthree\nfour\nfive\n")
    solo_commit(t,&x,"main's line")
    main:=solo_stands(&x,"main")
    taken=merges(t,&x,"hero","1 file is in conflict")
    testing.expect(t,taken.commit=={} && solo_stands(&x,"main")==main && solo_stands(&x,"hero")==hero,"both stay while it waits")
    write(t,x.root,"a.txt","ONE, by both\ntwo\nthree\nfour\nfive\n")
    c,_=vcs.commit_get(&x.s,solo_commit(t,&x,""),context.temp_allocator)
    testing.expect(t,c.description=="Merge hero into main" && len(c.parents)==2 && solo_stands(&x,"hero")=={},"the commit that ends it takes the branch in")

    // A switch away from a merge in conflict leaves main on it: the branch stays.
    branch_new(&x.p,&x.m,"late")
    branch_new(&x.p,&x.m,"other")
    solo_switch(t,&x,"late")
    write(t,x.root,"a.txt","ONE, by late\ntwo\nthree\nfour\nfive\n")
    late:=solo_commit(t,&x,"late's line")
    solo_switch(t,&x,"main")
    write(t,x.root,"a.txt","ONE, by main again\ntwo\nthree\nfour\nfive\n")
    solo_commit(t,&x,"main's line again")
    merges(t,&x,"late","1 file is in conflict")
    vcs.branches_taken_clear(&x.p.workspace.repo)
    solo_switch(t,&x,"other")
    testing.expectf(t,solo_stands(&x,"late")==late && branches_taken_text(&x.p.workspace)=="","%s",branches_taken_text(&x.p.workspace))
    _,e:=merge(&x.p,&x.m,"nope",nil)
    testing.expectf(t,e==.Invalid_Argument && strings.contains(x.m.why,fmt.tprintf("%q","nope")),"%v %s",e,x.m.why)
}

// An undo takes back what a command did and keeps what the files gained
// since, whatever recorded it; a redo does the same. What settled a conflict
// goes with the merge that made it, and comes back with it.
@(test)
an_undo_keeps_the_edits_made_since :: proc(t:^testing.T) {
    x:Solo
    if !solo_open(t,&x,"kai-undo-edits") {return}
    defer solo_close(&x)
    w:=&x.p.workspace
    steps :: proc(t:^testing.T,x:^Solo,again:bool,last,text:string,loc:=#caller_location) -> Undone {
        w:=&x.p.workspace
        snapshot(w) // as kai status does
        done:Undone
        e:vcs.Error
        if again {done,e=redo(w,1,nil)} else {done,e=undo(w,&x.m,1,"",nil)}
        testing.expectf(t,e==.None && done.last==last && read_text(x.root,"a.txt")==text,"%v %q, %q",e,done.last,read_text(x.root,"a.txt"),loc=loc)
        return done
    }
    EDITED :: "one, edited\ntwo\nthree\nfour\nfive\n"
    BOTH :: "one, edited\ntwo\nthree\nfour\nfive, again\n"
    write(t,x.root,"a.txt",EDITED)
    done:=steps(t,&x,false,"commit: first",EDITED)
    testing.expect(t,!done.changes && solo_stands(&x,"main")=={},"the first commit has none under it to go back to")
    write(t,x.root,"a.txt",BOTH)
    done=steps(t,&x,true,"commit: first",BOTH)
    testing.expect(t,done.changes && solo_stands(&x,"main")!={})

    // An edit on the branch a switch went to comes along when that is undone.
    solo_commit(t,&x,"second")
    branch_new(&x.p,&x.m,"hero")
    solo_switch(t,&x,"main")
    write(t,x.root,"b.txt","b\n")
    steps(t,&x,false,"switch to main",BOTH)
    testing.expect(t,branch_current(w)=="hero" && read_text(x.root,"b.txt")=="b\n")

    // The settling of a conflict goes and comes with the merge.
    write(t,x.root,"a.txt","by hero\n")
    solo_commit(t,&x,"hero")
    solo_switch(t,&x,"main")
    write(t,x.root,"a.txt","by main\n")
    solo_commit(t,&x,"main")
    taken,e:=merge(&x.p,&x.m,"hero",nil)
    testing.expectf(t,e==.None && taken.conflicts==1,"%v %s",e,x.m.why)
    write(t,x.root,"a.txt","by both\n")
    write(t,x.root,"c.txt","c\n")
    steps(t,&x,false,"merge hero","by main\n")
    testing.expect(t,len(w.state.conflicts)==0 && read_text(x.root,"c.txt")=="c\n")
    steps(t,&x,true,"merge hero","by both\n")
    testing.expect(t,len(w.state.conflicts)==0)
    rows:=make([dynamic]vcs.Op_Row,context.temp_allocator)
    vcs.op_log(&w.repo,0,&rows,context.temp_allocator)
    for row in rows {testing.expectf(t,!row.undone || row.op.kind!=.Snapshot,"a snapshot is not undone: %v",row.op.description)}

    // Alone, edits are nothing to undo, and the refusal says what drops them.
    for e=.None;e==.None; {_,e=undo(w,&x.m,1,"",nil)}
    testing.expectf(t,e==.Invalid_Argument && strings.contains(undo_why(w,e,false),vcs.PROGRAM+" restore @-") && read_text(x.root,"c.txt")=="c\n","%v",e)
}

// A revert takes back one commit and keeps the later ones and the edits; one a
// later commit wrote over is a conflict, and a merge or a commit elsewhere is
// refused.
@(test)
a_revert_takes_back_one_commit :: proc(t:^testing.T) {
    x:Solo
    if !solo_open(t,&x,"kai-revert") {return}
    defer solo_close(&x)
    p,m:=&x.p,&x.m
    write(t,x.root,"a.txt","ONE\ntwo\nthree\nfour\nfive\n")
    one:=solo_text(&x,solo_commit(t,&x,"upper one"))
    write(t,x.root,"b.txt","b\n")
    solo_commit(t,&x,"b")
    write(t,x.root,"a.txt","ONE\ntwo\nthree\nfour\nFIVE\n")
    taken,e:=revert(p,m,one,nil)
    testing.expectf(t,e==.None && taken.conflicts==0 && taken.left!="","%v %v %s",e,taken,m.why)
    c,_:=vcs.commit_get(&x.s,taken.commit,context.temp_allocator)
    testing.expectf(t,c.description=="Revert: upper one" && solo_stands(&x,"main")==taken.commit,"%s",c.description)
    testing.expect_value(t,read_text(x.root,"a.txt"),"one\ntwo\nthree\nfour\nFIVE\n")
    testing.expect_value(t,read_text(x.root,"b.txt"),"b\n")
    taken,e=revert(p,m,one,nil)
    testing.expectf(t,e==.None && taken.already && taken_text(p,taken)==fmt.tprintf("main holds nothing more of commit %s.",one),"%v %v",e,taken)
    _,e=undo(&p.workspace,m,1,"",nil)
    testing.expect_value(t,e,vcs.Error.None)
    testing.expect_value(t,read_text(x.root,"a.txt"),"ONE\ntwo\nthree\nfour\nFIVE\n")

    write(t,x.root,"a.txt","uno\ntwo\nthree\nfour\nFIVE\n")
    solo_commit(t,&x,"spanish")
    taken,e=revert(p,m,one,nil)
    testing.expectf(t,e==.None && taken.conflicts==1 && taken.commit=={},"%v %v",e,taken)
    write(t,x.root,"a.txt","two\n")
    done,ce:=commit(p,m,"",nil,nil)
    c,_=vcs.commit_get(&x.s,done,context.temp_allocator)
    testing.expectf(t,ce==.None && c.description=="Revert: upper one","%v %s",ce,c.description)

    _,e=revert(p,m,"@",nil)
    testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,"restore @-"),"%v %s",e,m.why)
}

// A drop puts the later commits and the edits on the parent of the commit it
// takes out, and an undo brings it back; one a later commit changes again, the
// first and the working copy are refused.
@(test)
a_drop_takes_a_commit_out :: proc(t:^testing.T) {
    x:Solo
    if !solo_open(t,&x,"kai-drop") {return}
    defer solo_close(&x)
    p,m:=&x.p,&x.m
    first:=solo_text(&x,solo_stands(&x,"main"))
    write(t,x.root,"a.txt","ONE\ntwo\nthree\nfour\nfive\n")
    one:=solo_text(&x,solo_commit(t,&x,"upper one"))
    write(t,x.root,"b.txt","b\n")
    b:=solo_text(&x,solo_commit(t,&x,"b"))
    write(t,x.root,"a.txt","ONE\ntwo\nthree\nfour\nFIVE\n")
    said,e:=drop(p,m,one,nil)
    testing.expectf(t,e==.None && strings.contains(said,"(upper one): "+vcs.PROGRAM+" undo"),"%v %s %s",e,said,m.why)
    c,_:=vcs.commit_get(&x.s,solo_stands(&x,"main"),context.temp_allocator)
    testing.expect(t,commit_text(c.id)==b && len(c.parents)==1 && solo_text(&x,c.parents[0])==first,"b stands on the first, and keeps its id")
    testing.expect(t,read_text(x.root,"a.txt")=="one\ntwo\nthree\nfour\nFIVE\n" && read_text(x.root,"b.txt")=="b\n")
    undo(&p.workspace,m,1,"",nil)
    c,_=vcs.commit_get(&x.s,solo_stands(&x,"main"),context.temp_allocator)
    testing.expect(t,solo_text(&x,c.parents[0])==one && read_text(x.root,"a.txt")=="ONE\ntwo\nthree\nfour\nFIVE\n")

    write(t,x.root,"a.txt","uno\ntwo\nthree\nfour\nFIVE\n")
    solo_commit(t,&x,"spanish")
    for ask in ([][2]string{{one,"(spanish) changes what"},{first,"is the first"},{"@","restore @-"}}) {
        _,e=drop(p,m,ask[0],nil)
        testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,ask[1]),"%s: %v %s",ask[0],e,m.why)
    }
    beside:Project
    e=project_workspace_add(&beside,strings.concatenate({x.root,"-beside"},context.temp_allocator),&x.s,x.root,&m.why,branch="side",t=m)
    testing.expectf(t,e==.None,"%v %s",e,m.why)
    _,e=drop(p,m,solo_text(&x,vcs.repo_working(&beside.workspace.repo)),nil)
    testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,"another folder"),"%v %s",e,m.why)
    project_close(&beside)
    said,e=drop(p,m,"@-",nil)
    testing.expectf(t,e==.None && read_text(x.root,"a.txt")=="ONE\ntwo\nthree\nfour\nfive\n","%v %s",e,m.why)
}

// An amend adds the edits to the last commit, whose description and id stay
// unless one is given; edits that wait with a description of their own, or
// nothing to add, are refused. An undo makes them edits again.
@(test)
an_amend_adds_the_edits_to_the_last_commit :: proc(t:^testing.T) {
    x:Solo
    if !solo_open(t,&x,"kai-amend") {return}
    defer solo_close(&x)
    p,m:=&x.p,&x.m
    write(t,x.root,"b.txt","b\n")
    b:=solo_text(&x,solo_commit(t,&x,"b"))
    write(t,x.root,"b.txt","b, and more\n")
    amended,e:=amend(p,m,"")
    c,_:=vcs.commit_get(&x.s,amended,context.temp_allocator)
    testing.expectf(t,e==.None && c.description=="b" && commit_text(c.id)==b && solo_stands(&x,"main")==amended,"%v %s",e,m.why)
    st,_:=vcs.workspace_status(&p.workspace,context.temp_allocator)
    testing.expect(t,len(st.changes)==0 && read_text(x.root,"b.txt")=="b, and more\n")
    _,e=amend(p,m,"")
    testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,"no changes"),"%v %s",e,m.why)
    undo(&p.workspace,m,1,"",nil)
    st,_=vcs.workspace_status(&p.workspace,context.temp_allocator)
    testing.expect(t,len(st.changes)==1 && read_text(x.root,"b.txt")=="b, and more\n","the edit is one again")
    amended,e=amend(p,m,"b, said better")
    c,_=vcs.commit_get(&x.s,amended,context.temp_allocator)
    testing.expectf(t,e==.None && c.description=="b, said better" && commit_text(c.id)==b,"%v %s",e,m.why)

    write(t,x.root,"b.txt","another\n")
    _,e=describe(p,m,"@","of its own")
    testing.expectf(t,e==.None,"an edit not recorded yet is no obstacle: %v %s",e,m.why)
    _,e=amend(p,m,"")
    testing.expectf(t,e==.Invalid_Argument && strings.contains(m.why,"of their own"),"%v %s",e,m.why)
}
