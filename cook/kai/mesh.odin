package kai_assets

import "base:runtime"
import "core:sync"
import "core:time"
import "mirai:asset"
import "mirai:cook/cache"
import "mirai:std/blake3"
import "mirai:store"
import vcs "mirai:kai"

// What a project's imports and cooks share with its org's machines. A miss of
// cook/cache asks the connected members of the project's org, through an
// agent of this process, for a signed DDC_Record a writer published
// (ddc_accept keeps only writers' records), and takes its output whole; what
// an import or a cook keeps is published as this device's record, naming the
// object of the ref, and told to the org's nodes, which keep it. The key of a
// result is the hash of its cache ref.

LABEL_DDC_CACHE :: "kai-1/ddc-cache"
PEERS_WAIT :: 5*time.Second // at most, a cook waits this long for the org's nodes to connect (vcs.agent_org_wait)
// What published, the agent of peers_open waits for the org's nodes to take
// it: until they ask nothing for DRAIN_IDLE, at most DRAIN_MAX.
DRAIN_IDLE :: 2*time.Second
DRAIN_MAX :: 2*time.Minute

Mesh_Cache :: struct {
    team:^vcs.Team,   // signs what is published
    agent:^vcs.Agent, // asks the org's connected machines
    org:vcs.Org_Id,
    lock:sync.Mutex,
    taken,published:int, // results taken from peers and published since it opened
}

// The key a cache ref is published under.
ddc_key :: proc(namespace,name:string) -> store.Hash {
    h:blake3.Hasher
    blake3.init(&h)
    blake3.update(&h,transmute([]u8)string(LABEL_DDC_CACHE))
    blake3.update(&h,transmute([]u8)namespace)
    zero:=[1]u8{0}
    blake3.update(&h,zero[:])
    blake3.update(&h,transmute([]u8)name)
    return store.Hash(blake3.final(&h))
}

// The source a cache.Cache of the org's store takes.
mesh_source :: proc(c:^Mesh_Cache) -> cache.Source {
    return {fetch=mesh_fetch,kept=mesh_kept,user=c}
}

// What the imports and cooks of the project at root take from and give to
// its org's machines (cache.Peers_Open): when root is a workspace of an org's
// repository on the machine of the store s, an agent of this process that
// dials the org's members, keeping what it takes in s, which it borrows
// until close: the caller's reads see it at once. It waits for the org's
// nodes (vcs.agent_org_wait) at most PEERS_WAIT. Otherwise no source, and
// close is nil: the imports and cooks work alone, as without Kai. With the
// machine's agent running and connected to none of the org, it does not wait.
peers_open :: proc(s:^store.Store,root:string) -> (source:cache.Source,close:cache.Peers_Close) {
    allocator:=context.allocator
    if s==nil || root=="" {return}
    repo,workspace:=vcs.workspace_repo_of(root)
    if !workspace {return}
    p,pe:=new(Peers,allocator)
    if pe!=nil {return}
    p.allocator=allocator
    if vcs.team_open(&p.team,s,allocator)!=.None {
        free(p,allocator)
        return
    }
    l,linked:=vcs.team_link_of(&p.team,repo)
    if !linked || vcs.agent_start(&p.agent,&p.team,{port=-1},allocator)!=.None {
        vcs.team_close(&p.team)
        free(p,allocator)
        return
    }
    p.cache={team=&p.team,agent=&p.agent,org=l.org}
    // A machine whose running agent reaches none of the org has nothing to wait for.
    if machines,running:=vcs.agent_local_org_peers(s.root,l.org);!running || machines>0 {vcs.agent_org_wait(&p.agent,l.org,PEERS_WAIT)}
    return mesh_source(&p.cache),peers_close
}

// The source of the imports and cooks of the project at root through agent,
// which already runs (the editor's) and outlives what they ask, kept in c:
// none when root is no workspace of an org of team.
agent_source :: proc(c:^Mesh_Cache,team:^vcs.Team,agent:^vcs.Agent,root:string) -> cache.Source {
    repo,workspace:=vcs.workspace_repo_of(root)
    if !workspace {return {}}
    l,linked:=vcs.team_link_of(team,repo)
    if !linked {return {}}
    c^={team=team,agent=agent,org=l.org}
    return mesh_source(c)
}

@(private="file")
Peers :: struct {
    cache:Mesh_Cache,
    team:vcs.Team,
    agent:vcs.Agent,
    allocator:runtime.Allocator,
}

@(private="file")
peers_close :: proc(source:cache.Source) -> (taken,published:int) {
    p:=(^Peers)(source.user)
    taken,published=p.cache.taken,p.cache.published
    if published>0 {vcs.agent_drain(&p.agent,DRAIN_IDLE,DRAIN_MAX)}
    vcs.agent_stop(&p.agent)
    vcs.team_close(&p.team)
    free(p,p.allocator)
    return
}

// Gives each ref of names from a record of the org, taking its output whole.
// A record whose output into holds whole under the ref already is passed
// over: the caller asks for what it lacks, so that result is not one it
// takes. With no record
// here that gives it, the connected machines are asked once: Failed when
// they could not answer (vcs.Ddc_Answer), Missing when none has it.
@(private)
mesh_fetch :: proc(user:rawptr,into:^store.Store,namespace:string,names:[]string,status:[]cache.Fetch_Status) {
    c:=(^Mesh_Cache)(user)
    s,se:=vcs.team_store(c.team,c.org)
    if se!=.None {
        for &x in status {x=.Failed}
        return
    }
    records:=make([dynamic]vcs.DDC_Record,context.temp_allocator)
    scratch:[]u8
    for name,k in names {
        key:=ddc_key(namespace,name)
        held,_:=store.ref_get(into,namespace,name)
        for asked:=false;;asked=true {
            if vcs.ddc_lookup(s,c.org,key,&records)!=.None {clear(&records)}
            for record in records {
                if held==record.output && asset.object_whole(into,record.output) {continue}
                if into.root!=s.root {
                    if scratch==nil {scratch=make([]u8,cache.COPY_SCRATCH,context.temp_allocator)}
                    if cache.object_copy(s,into,record.output,scratch)!=.None {continue}
                }
                if store.ref_set(into,namespace,name,record.output)==.None {
                    status[k]=.Taken
                    break
                }
            }
            if status[k]==.Taken || asked {break}
            // Taken: the records of the set that came are read again.
            answer:=vcs.agent_ddc_ask(c.agent,c.org,key)
            if answer==.Failed {status[k]=.Failed}
            if answer!=.Taken {break}
        }
        if status[k]==.Taken {
            sync.mutex_lock(&c.lock)
            c.taken+=1
            sync.mutex_unlock(&c.lock)
        }
    }
}

// Publishes what the cache kept and tells the org's connected nodes.
@(private)
mesh_kept :: proc(user:rawptr,namespace,name:string,object:store.Hash) {
    c:=(^Mesh_Cache)(user)
    s,se:=vcs.team_store(c.team,c.org)
    if se!=.None {return}
    key,address,published:=ddc_share(c.team,c.org,s,namespace,name,object)
    if !published {return}
    vcs.agent_ddc_published(c.agent,c.org,key,address)
    sync.mutex_lock(&c.lock)
    c.published+=1
    sync.mutex_unlock(&c.lock)
}

// Publishes the result of the cache ref (namespace, name), object, as this
// device's record in org's derived data. Nothing when a record of the key
// names that same output. published: the key and the address of its set then.
ddc_share :: proc(t:^vcs.Team,org:vcs.Org_Id,s:^store.Store,namespace,name:string,object:store.Hash) -> (key,address:store.Hash,published:bool) {
    key=ddc_key(namespace,name)
    records:=make([dynamic]vcs.DDC_Record,context.temp_allocator)
    vcs.ddc_lookup(s,org,key,&records)
    for d in records {
        if d.output==object {return}
    }
    if _,e:=vcs.ddc_publish(s,org,&t.identity,key,object,time.now()._nsec);e!=.None {return}
    if store.commit(s)!=.None {return}
    ns:[len(vcs.DDC_PREFIX)+32]u8
    hex:[64]u8
    e:store.Error
    if address,e=store.ref_get(s,vcs.ddc_namespace(org,&ns),store.hex(key,&hex));e!=.None {return}
    return key,address,true
}

// The identity of this machine: the seed kept in the root of the store, made
// the first time (vcs.machine_identity).
identity_load :: proc(s:^store.Store) -> (identity:vcs.Identity,error:vcs.Error) {
    return vcs.machine_identity(s)
}
