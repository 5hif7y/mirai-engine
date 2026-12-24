package client

import "core:fmt"
import "core:os"
import "core:slice"
import vcs "mirai:kai"
import "mirai:store"

// Names like those of keys and credentials, as a list of patterns
// (vcs.ignore_parse): what a public repository refuses to take. The list a
// new project starts with (vcs.IGNORE_DEFAULT) leaves every one of them out.
SECRET_PATTERNS :: ".env\n.env.*\n*.pem\n*.key\n*.p12\n*.pfx\n*.jks\n*.keystore\nid_rsa\nid_dsa\nid_ecdsa\nid_ed25519\ncredentials.json\n.npmrc\n.netrc\n"

// A path named like a secret, and the commit that added it.
Secret :: struct {
    path:string,
    commit:vcs.Revision,
}

// The paths named like secrets that the commits of revision's history add
// which none of held reaches, in the temp allocator: each of those commits
// is asked, so a path a later commit removed is found too, as its bytes go
// up with the history. The names alone decide: no rule of a workspace is
// asked. It reads the store alone; g indexes what it walks.
secret_paths :: proc(s:^store.Store,g:^vcs.Graph_Index,held:[]vcs.Revision,revision:vcs.Revision) -> (paths:[dynamic]Secret,error:vcs.Error) {
    secrets:=vcs.Ignore{rules=make([dynamic]vcs.Ignore_Rule,context.temp_allocator)}
    if _,why:=vcs.ignore_parse(&secrets,SECRET_PATTERNS);why!="" {return nil,.Invalid_Argument}
    paths=make([dynamic]Secret,context.temp_allocator)
    vcs.graph_extend(g,s,{revision}) or_return
    // Of held, those whose history this store holds: the rest stop no walk.
    known:=make([dynamic]vcs.Revision,context.temp_allocator)
    for h in held {
        if h!={} && vcs.graph_extend(g,s,{h})==.None {append(&known,h)}
    }
    empty:=vcs.tree_empty(s) or_return
    seen:=make(map[vcs.Revision]struct{},allocator=context.temp_allocator)
    stack:=make([dynamic]vcs.Revision,context.temp_allocator)
    append(&stack,revision)
    walk: for len(stack)>0 {
        at:=pop(&stack)
        if at in seen {continue}
        seen[at]={}
        for k in known {
            if vcs.graph_is_ancestor(g,at,k) {continue walk}
        }
        index:=g.lookup[at]
        parents:=vcs.graph_parents(g,index)
        // What a commit adds is in none of its parents; one with no parent adds all it holds.
        sides:=max(len(parents),1)
        added:=make(map[string]int,allocator=context.temp_allocator)
        for side in 0..<sides {
            diffs:=make([dynamic]vcs.Diff,context.temp_allocator)
            vcs.tree_diff(s,len(parents)==0?empty:g.trees[parents[side]],g.trees[index],&diffs,context.temp_allocator) or_return
            for d in diffs {
                if d.before.address!={} || d.after.address=={} {continue}
                if _,_,secret:=vcs.ignore_path(&secrets,d.path,lines_alone=true);secret {added[d.path]+=1}
            }
        }
        for path,count in added {
            if count==sides {append(&paths,Secret{path,at})}
        }
        for parent in parents {append(&stack,g.revisions[parent])}
    }
    slice.sort_by(paths[:],proc(a,b:Secret) -> bool {return a.path<b.path})
    return
}

// Writes the list a new project starts with (vcs.IGNORE_DEFAULT) at root,
// unless it has one.
ignore_default :: proc(root:string) -> vcs.Error {
    file:=path_join(root,vcs.IGNORE_FILE)
    if os.exists(file) {return .None}
    return os.write_entire_file(file,transmute([]u8)string(vcs.IGNORE_DEFAULT))==nil?.None:.Io
}

// What a new workspace says of a .gitignore at root, in the temp allocator; ""
// when there is none.
gitignore_text :: proc(root:string) -> string {
    if !os.exists(path_join(root,".gitignore")) {return ""}
    return fmt.tprintf("Kai does not read .gitignore: %s lists what it leaves out.",vcs.IGNORE_FILE)
}
