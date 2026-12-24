package authority

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import "mirai:kai"

// A team as its server holds it: one document. A member is a device key with
// a role and the names of its person and its machine; the server is no
// member. A member's role in the team is its role in each repository, unless
// the repository says otherwise (team_repo_role): a member of role None reads
// only the repositories that list it. An invite and a token are kept as the
// hash of their secret, so the document opens no door; both end with the
// member that made them.

Member :: struct {
    key:kai.Key,
    role:kai.Role,
    name:string,   // of the person
    device:string, // of the machine
    user:kai.Principal_Id, // zero on a device-only membership
}

// A device that left the team, and when.
Departed :: struct {
    key:kai.Key,
    left_at:i64, // ns
}

// Who a repository is for, beside the members it lists with a role.
Repo_Access :: enum u8 {
    Team,    // the team's members, each by its role in the team
    Public, // those, and its branches and their history show to anyone
    Listed, // the members it lists alone, and those of its min_role when it has one
}

// The role of one member in one repository, whatever its role in the team.
Repo_Role :: struct {
    key:kai.Key,
    role:kai.Role,
}

Repo :: struct {
    id:kai.Repo_Id,
    access:Repo_Access,
    min_role:kai.Role,        // the least role in the team that gives a member its role here; None: any but None
    name:string,              // a folder's name on every system, one per team whatever its case
    roles:[dynamic]Repo_Role, // sorted by key, each once, members all
}

// Who writes the team's cache of derived data.
Cache_Policy :: enum u8 {
    Writers,     // the team's writers, and the tokens that say so
    Tokens_Only, // those tokens alone
}

// One device, one time, until expires.
Invite :: struct {
    hash:[32]u8,   // secret_hash of its secret
    role:kai.Role,
    by:kai.Key,    // the admin that made it
    expires:i64,   // ns
    name:string,   // the person it admits; "" when whoever joins names itself
}

// What a token lets its bearer do with no device key: a build machine, or a
// tool that speaks to the cache through an adapter.
Scope :: enum u8 {
    Read,        // read every repository of the team
    Cache_Read,
    Cache_Write,
}
Scopes :: bit_set[Scope;u8]
SCOPES_ALL :: Scopes{.Read,.Cache_Read,.Cache_Write}

Token :: struct {
    hash:[32]u8,   // secret_hash of its secret
    scopes:Scopes,
    by:kai.Key,    // the admin that made it
    expires:i64,   // ns
    label:string,  // what it is for, as its maker says; "" when it says nothing
}

// What the allocator of the call that read it holds; freed with it.
Team :: struct {
    accounts:Accounts, // server only, never encoded
    id:kai.Team_Id,
    name:string,
    cache_policy:Cache_Policy,
    maker:kai.Key,           // the device that made it on an open server without the operator's secret; zero: made with it
    members:[dynamic]Member, // sorted by key, each once, at least one admin
    departed:[dynamic]Departed, // sorted by key, each once, no member among them
    repos:[dynamic]Repo,     // sorted by id, each once
    invites:[dynamic]Invite, // sorted by hash
    tokens:[dynamic]Token,   // sorted by hash
}

@(private)
id_of :: proc{member_id,departed_id,repo_id,repo_role_key,invite_id,token_id,head_id,published_id,key_id,obliterated_id,upload_id}
@(private)
member_id :: proc(m:^Member) -> kai.Key {return m.key}
@(private)
departed_id :: proc(d:^Departed) -> kai.Key {return d.key}
@(private)
repo_role_key :: proc(r:^Repo_Role) -> kai.Key {return r.key}
@(private)
key_id :: proc(k:^kai.Key) -> kai.Key {return k^}
@(private)
repo_id :: proc(r:^Repo) -> kai.Repo_Id {return r.id}
@(private)
invite_id :: proc(i:^Invite) -> [32]u8 {return i.hash}
@(private)
token_id :: proc(t:^Token) -> [32]u8 {return t.hash}

@(private)
role_valid :: proc(role:kai.Role) -> bool {
    return role<=max(kai.Role)
}

// Repo grants name the original membership key. Heads and locks always use
// the actual actor, even when a different key owns the membership row.
membership :: proc(o:^Team,key:kai.Key) -> (int,bool) {
    user,revoked:=resolve(o.accounts,key)
    if revoked {return 0,false}
    if user!={} {
        for m,i in o.members {if m.user==user {return i,true}}
    }
    i,found:=place(o.members[:],key)
    return i,found && (o.accounts.lookup==nil || o.members[i].user=={})
}

// The role of key in o; ok false when it is no member.
team_role :: proc(o:^Team,key:kai.Key) -> (role:kai.Role,ok:bool) {
    at,found:=membership(o,key)
    if !found {return}
    return o.members[at].role,true
}

// The role key has in the repository repo of o, which is what it may do
// there: Reader reads it, Writer moves its refs and holds its files, Admin
// takes them over. An admin of the team is one of each repository; a member the
// repository lists has the role it lists; another member has its role in the
// team when that is not None, reaches the repository's min_role and the
// repository is not for those it lists alone; and anyone reads a public one.
// None when nothing gives key a role: a device that is no member, a member of
// role None, a repository the team does not list.
team_repo_role :: proc(o:^Team,repo:kai.Repo_Id,key:kai.Key) -> kai.Role {
    listed,ok:=team_repo(o,repo)
    if !ok {return .None}
    return max(repo_own_role(o,&listed,key),listed.access==.Public?kai.Role.Reader:kai.Role.None)
}

// The role the team and the repository give key there, leaving out what a
// public one gives anyone.
@(private)
repo_own_role :: proc(o:^Team,listed:^Repo,key:kai.Key) -> kai.Role {
    i,member:=membership(o,key)
    if !member {return .None}
    role:=o.members[i].role
    if role==.Admin {return .Admin}
    if at,found:=place(listed.roles[:],o.members[i].key);found {return listed.roles[at].role}
    if role<listed.min_role || listed.access==.Listed && listed.min_role==.None {return .None}
    return role
}

// Whether key works in the repository repo of o: it has a role there of its
// own. Those meet one another and know one another's names; who reads a
// public repository as anyone does meets nobody.
team_repo_peer :: proc(o:^Team,repo:kai.Repo_Id,key:kai.Key) -> bool {
    listed,ok:=team_repo(o,repo)
    return ok && repo_own_role(o,&listed,key)>=.Reader
}

@(private)
admins :: proc(o:^Team) -> (count:int) {
    for m in o.members {
        if m.role==.Admin {count+=1}
    }
    return
}

@(private)
is_admin :: proc(o:^Team,key:kai.Key) -> bool {
    role,ok:=team_role(o,key)
    return ok && role==.Admin
}

// A new team whose one member is admin, as an admin.
team_make :: proc(id:kai.Team_Id,name:string,admin:Member,allocator:runtime.Allocator) -> (o:Team,error:Error) {
    if id=={} || admin.key=={} || !kai.name_valid(name) || !kai.name_valid(admin.name) || !kai.name_valid(admin.device) {return {},.Invalid_Argument}
    o={id=id,name=name}
    o.members=make([dynamic]Member,allocator)
    o.departed=make([dynamic]Departed,allocator)
    o.repos=make([dynamic]Repo,allocator)
    o.invites=make([dynamic]Invite,allocator)
    o.tokens=make([dynamic]Token,allocator)
    first:=admin
    first.role=.Admin
    insert(&o.members,0,first,MEMBERS_MAX) or_return
    return o,.None
}

// Lists member at its place among the members: a key that left and comes
// back is no longer among who left.
@(private)
member_admit :: proc(o:^Team,at:int,member:Member) -> Error {
    if member.user!={} {
        for m in o.members {if m.user==member.user {return .Exists}}
    }
    insert(&o.members,at,member,MEMBERS_MAX) or_return
    if left,departed:=place(o.departed[:],member.key);departed {ordered_remove(&o.departed,left)}
    return .None
}

// Adds member, or changes its role and names: an admin's.
team_member_set :: proc(o:^Team,actor:kai.Key,member:Member) -> Error {
    if !is_admin(o,actor) {return .Unauthorized}
    if member.key=={} || !role_valid(member.role) || !kai.name_valid(member.name) || !kai.name_valid(member.device) {return .Invalid_Argument}
    member:=member
    at,found:=place(o.members[:],member.key)
    if !found {
        if i,linked:=membership(o,member.key);linked {at=i}
        else {return member_admit(o,at,member)}
    }
    member.key,member.user=o.members[at].key,o.members[at].user
    if o.members[at].role==.Admin && member.role!=.Admin && admins(o)==1 {return .Last_Admin}
    o.members[at]=member
    return .None
}

// Removes the member key, with the invites and the tokens it made and the
// roles repositories list for it: an admin's, or key's own leaving. The team
// records that it left at now (ns), so what its heads reach is kept for a
// time (heads_retire); with as many recorded as it keeps, the one that left
// longest ago goes.
team_member_remove :: proc(o:^Team,actor:kai.Key,key:kai.Key,now:i64) -> Error {
    at,found:=place(o.members[:],key)
    if !found {at,found=membership(o,key)}
    own,member:=membership(o,actor)
    if !member || !(found && at==own) && !is_admin(o,actor) {return .Unauthorized}
    if !found {return actor==key?.Unauthorized:.Missing}
    if o.members[at].role==.Admin && admins(o)==1 {return .Last_Admin}
    key:=o.members[at].key
    user:=o.members[at].user
    ordered_remove(&o.members,at)
    if len(o.departed)>=DEPARTED_MAX {
        oldest:=0
        for d,i in o.departed {
            if d.left_at<o.departed[oldest].left_at {oldest=i}
        }
        ordered_remove(&o.departed,oldest)
    }
    to,_:=place(o.departed[:],key)
    insert(&o.departed,to,Departed{key,now},DEPARTED_MAX) or_return
    #reverse for invite,i in o.invites {
        by,_:=resolve(o.accounts,invite.by)
        if invite.by==key || user!={} && by==user {ordered_remove(&o.invites,i)}
    }
    #reverse for token,i in o.tokens {
        by,_:=resolve(o.accounts,token.by)
        if token.by==key || user!={} && by==user {ordered_remove(&o.tokens,i)}
    }
    for &repo in o.repos {
        if listed,held:=place(repo.roles[:],key);held {ordered_remove(&repo.roles,listed)}
    }
    return .None
}

// Whether a repository is one a team may list: its id, name, access and
// min_role in their ranges, not its own owner, and the roles it lists sorted
// by key, each of a member of o, once.
@(private)
repo_valid :: proc(o:^Team,repo:^Repo) -> bool {
    if repo.id=={} || !kai.repo_name_valid(repo.name) || repo.access>max(Repo_Access) || !role_valid(repo.min_role) || len(repo.roles)>REPO_ROLES_MAX {return false}
    for x,i in repo.roles {
        if x.key=={} || !role_valid(x.role) || i>0 && mem.compare(mem.ptr_to_bytes(&repo.roles[i-1].key),mem.ptr_to_bytes(&repo.roles[i].key))>=0 {return false}
        if _,member:=place(o.members[:],x.key);!member {return false}
    }
    return true
}

@(private)
repo_same :: proc(a,b:^Repo) -> bool {
    return a.id==b.id && a.access==b.access && a.min_role==b.min_role && a.name==b.name && slice.equal(a.roles[:],b.roles[:])
}

// Adds a repository, a writer's; or renames one or changes who it is for, an
// admin's; changed false when it is listed so already. No two of a team share
// a name, whatever its case: a pull puts each in a folder of its name.
team_repo_set :: proc(o:^Team,actor:kai.Key,repo:Repo) -> (changed:bool,error:Error) {
    repo:=repo
    role,member:=team_role(o,actor)
    if !member || role<.Writer {return false,.Unauthorized}
    if o.accounts.lookup!=nil {
        for &grant in repo.roles {
            if i,ok:=membership(o,grant.key);ok {grant.key=o.members[i].key}
        }
        roles_sort(&repo)
    }
    if !repo_valid(o,&repo) {return false,.Invalid_Argument}
    at,found:=place(o.repos[:],repo.id)
    if found && repo_same(&o.repos[at],&repo) {return false,.None}
    if found && role!=.Admin {return false,.Unauthorized}
    for other,i in o.repos {
        if !(found && i==at) && strings.equal_fold(other.name,repo.name) {return false,.Exists}
    }
    if !found {return true,insert(&o.repos,at,repo,REPOS_MAX)}
    o.repos[at]=repo
    return true,.None
}

// Takes a repository out of the team: an admin's.
team_repo_remove :: proc(o:^Team,actor:kai.Key,repo:kai.Repo_Id) -> Error {
    if !is_admin(o,actor) {return .Unauthorized}
    at,found:=place(o.repos[:],repo)
    if !found {return .Missing}
    ordered_remove(&o.repos,at)
    return .None
}

// Whether the team lists repo.
team_repo :: proc(o:^Team,repo:kai.Repo_Id) -> (listed:Repo,ok:bool) {
    at,found:=place(o.repos[:],repo)
    if !found {return}
    return o.repos[at],true
}

@(private)
time_valid :: proc(expires,now:i64,seconds_max:i64) -> bool {
    return expires>now && expires-now<=seconds_max*1e9
}

// Keeps an invite, an admin's (invite.by is set to it); those past their time
// go on the way.
team_invite_add :: proc(o:^Team,actor:kai.Key,invite:Invite,now:i64) -> Error {
    if !is_admin(o,actor) {return .Unauthorized}
    if !role_valid(invite.role) || invite.name!="" && !kai.name_valid(invite.name) || !time_valid(invite.expires,now,INVITE_SECONDS_MAX) {return .Invalid_Argument}
    #reverse for held,i in o.invites {
        if held.expires<=now {ordered_remove(&o.invites,i)}
    }
    at,found:=place(o.invites[:],invite.hash)
    if found {return .Exists}
    made:=invite
    made.by=actor
    return insert(&o.invites,at,made,INVITES_MAX)
}

// Takes an invite back before it is used: an admin's.
team_invite_drop :: proc(o:^Team,actor:kai.Key,hash:[32]u8) -> Error {
    if !is_admin(o,actor) {return .Unauthorized}
    at,found:=place(o.invites[:],hash)
    if !found {return .Missing}
    ordered_remove(&o.invites,at)
    return .None
}

// Admits the device member.key by the invite of secret, which goes with it:
// one invite, one device. The invite gives the role, and the person's name
// when it names one.
team_invite_redeem :: proc(o:^Team,secret:[32]u8,member:Member,now:i64) -> (role:kai.Role,error:Error) {
    if member.key=={} || !kai.name_valid(member.name) || !kai.name_valid(member.device) {return {},.Invalid_Argument}
    at,found:=place(o.invites[:],secret_hash(secret))
    if !found {return {},.Missing}
    invite:=o.invites[at]
    if invite.expires<=now {return {},.Expired}
    to,listed:=place(o.members[:],member.key)
    if listed {return {},.Exists}
    admitted:=member
    admitted.role=invite.role
    if invite.name!="" {admitted.name=invite.name}
    member_admit(o,to,admitted) or_return
    ordered_remove(&o.invites,at)
    return invite.role,.None
}

// Keeps a token, an admin's (token.by is set to it); those past their time go
// on the way.
team_token_add :: proc(o:^Team,actor:kai.Key,token:Token,now:i64) -> Error {
    if !is_admin(o,actor) {return .Unauthorized}
    if token.scopes=={} || token.scopes-SCOPES_ALL!={} || token.label!="" && !kai.name_valid(token.label) || !time_valid(token.expires,now,TOKEN_SECONDS_MAX) {return .Invalid_Argument}
    #reverse for held,i in o.tokens {
        if held.expires<=now {ordered_remove(&o.tokens,i)}
    }
    at,found:=place(o.tokens[:],token.hash)
    if found {return .Exists}
    made:=token
    made.by=actor
    return insert(&o.tokens,at,made,TOKENS_MAX)
}

// Ends a token: an admin's.
team_token_drop :: proc(o:^Team,actor:kai.Key,hash:[32]u8) -> Error {
    if !is_admin(o,actor) {return .Unauthorized}
    at,found:=place(o.tokens[:],hash)
    if !found {return .Missing}
    ordered_remove(&o.tokens,at)
    return .None
}

// Whether the token of secret gives scope now.
team_token_allows :: proc(o:^Team,secret:[32]u8,scope:Scope,now:i64) -> bool {
    at,found:=place(o.tokens[:],secret_hash(secret))
    return found && o.tokens[at].expires>now && scope in o.tokens[at].scopes
}

@(private)
team_encode :: proc(o:^Team,allocator:runtime.Allocator) -> (w:kai.Writer) {
    w=doc_writer(.Team,allocator)
    kai.write_value(&w,o.id)
    kai.write_value(&w,o.cache_policy)
    kai.write_value(&w,o.maker)
    kai.write_value(&w,u16le(len(o.members)))
    kai.write_value(&w,u16le(len(o.departed)))
    kai.write_value(&w,u16le(len(o.repos)))
    kai.write_value(&w,u16le(len(o.invites)))
    kai.write_value(&w,u16le(len(o.tokens)))
    kai.write_sized(&w,o.name)
    for m in o.members {
        kai.write_value(&w,m.key)
        kai.write_value(&w,m.user)
        kai.write_value(&w,m.role)
        kai.write_sized(&w,m.name)
        kai.write_sized(&w,m.device)
    }
    for d in o.departed {
        kai.write_value(&w,d.key)
        kai.write_value(&w,i64le(d.left_at))
    }
    for r in o.repos {
        kai.write_value(&w,r.id)
        kai.write_value(&w,r.access)
        kai.write_value(&w,r.min_role)
        kai.write_value(&w,u16le(len(r.roles)))
        kai.write_sized(&w,r.name)
        for x in r.roles {
            kai.write_value(&w,x.key)
            kai.write_value(&w,x.role)
        }
    }
    for i in o.invites {
        kai.write_value(&w,i.hash)
        kai.write_value(&w,i.role)
        kai.write_value(&w,i.by)
        kai.write_value(&w,i64le(i.expires))
        kai.write_sized(&w,i.name)
    }
    for t in o.tokens {
        kai.write_value(&w,t.hash)
        kai.write_value(&w,transmute(u8)t.scopes)
        kai.write_value(&w,t.by)
        kai.write_value(&w,i64le(t.expires))
        kai.write_sized(&w,t.label)
    }
    return
}

// The team of a document's body, whose texts stay in body.
@(private)
team_decode :: proc(body:[]u8,allocator:runtime.Allocator) -> (o:Team,error:Error) {
    r:=kai.Reader{data=body}
    o.id=kai.read_value(&r,kai.Team_Id)
    o.cache_policy=kai.read_value(&r,Cache_Policy)
    o.maker=kai.read_value(&r,kai.Key)
    members:=int(kai.read_value(&r,u16le))
    departed:=int(kai.read_value(&r,u16le))
    repos:=int(kai.read_value(&r,u16le))
    invites:=int(kai.read_value(&r,u16le))
    tokens:=int(kai.read_value(&r,u16le))
    o.name=kai.read_sized(&r)
    if r.short || o.id=={} || o.cache_policy>max(Cache_Policy) || members>MEMBERS_MAX || departed>DEPARTED_MAX || repos>REPOS_MAX || invites>INVITES_MAX || tokens>TOKENS_MAX || !kai.name_valid(o.name) {return {},.Corrupt}
    o.members=make([dynamic]Member,allocator)
    o.departed=make([dynamic]Departed,allocator)
    o.repos=make([dynamic]Repo,allocator)
    o.invites=make([dynamic]Invite,allocator)
    o.tokens=make([dynamic]Token,allocator)
    for _ in 0..<members {
        m:=Member{key=kai.read_value(&r,kai.Key),user=kai.read_value(&r,kai.Principal_Id),role=kai.read_value(&r,kai.Role),name=kai.read_sized(&r),device=kai.read_sized(&r)}
        at,found:=place(o.members[:],m.key)
        if r.short || found || at!=len(o.members) || m.key=={} || !role_valid(m.role) || !kai.name_valid(m.name) || !kai.name_valid(m.device) {return {},.Corrupt}
        if m.user!={} {
            for prev in o.members {if prev.user==m.user {return {},.Corrupt}}
        }
        if _,e:=append(&o.members,m);e!=nil {return {},.Out_Of_Memory}
    }
    for _ in 0..<departed {
        d:=Departed{key=kai.read_value(&r,kai.Key),left_at=i64(kai.read_value(&r,i64le))}
        at,found:=place(o.departed[:],d.key)
        _,member:=team_role(&o,d.key)
        if r.short || found || at!=len(o.departed) || d.key=={} || member {return {},.Corrupt}
        if _,e:=append(&o.departed,d);e!=nil {return {},.Out_Of_Memory}
    }
    for _ in 0..<repos {
        repo:=Repo{id=kai.read_value(&r,kai.Repo_Id),access=kai.read_value(&r,Repo_Access),min_role=kai.read_value(&r,kai.Role)}
        roles:=int(kai.read_value(&r,u16le))
        repo.name=kai.read_sized(&r)
        if r.short || roles>REPO_ROLES_MAX {return {},.Corrupt}
        repo.roles=make([dynamic]Repo_Role,allocator)
        for _ in 0..<roles {
            own:=Repo_Role{key=kai.read_value(&r,kai.Key),role=kai.read_value(&r,kai.Role)}
            if r.short {return {},.Corrupt}
            if _,e:=append(&repo.roles,own);e!=nil {return {},.Out_Of_Memory}
        }
        at,found:=place(o.repos[:],repo.id)
        if r.short || found || at!=len(o.repos) || !repo_valid(&o,&repo) {return {},.Corrupt}
        for other in o.repos {
            if strings.equal_fold(other.name,repo.name) {return {},.Corrupt}
        }
        if _,e:=append(&o.repos,repo);e!=nil {return {},.Out_Of_Memory}
    }
    for _ in 0..<invites {
        i:=Invite{hash=kai.read_value(&r,[32]u8),role=kai.read_value(&r,kai.Role),by=kai.read_value(&r,kai.Key),expires=i64(kai.read_value(&r,i64le)),name=kai.read_sized(&r)}
        at,found:=place(o.invites[:],i.hash)
        if r.short || found || at!=len(o.invites) || !role_valid(i.role) || i.name!="" && !kai.name_valid(i.name) {return {},.Corrupt}
        if _,e:=append(&o.invites,i);e!=nil {return {},.Out_Of_Memory}
    }
    for _ in 0..<tokens {
        t:=Token{hash=kai.read_value(&r,[32]u8),scopes=transmute(Scopes)kai.read_value(&r,u8),by=kai.read_value(&r,kai.Key),expires=i64(kai.read_value(&r,i64le)),label=kai.read_sized(&r)}
        at,found:=place(o.tokens[:],t.hash)
        if r.short || found || at!=len(o.tokens) || t.scopes=={} || t.scopes-SCOPES_ALL!={} || t.label!="" && !kai.name_valid(t.label) {return {},.Corrupt}
        if _,e:=append(&o.tokens,t);e!=nil {return {},.Out_Of_Memory}
    }
    if r.short || r.at!=len(r.data) {return {},.Corrupt}
    return o,.None
}

@(private)
team_load :: proc(b:Backing,team:kai.Team_Id,allocator:runtime.Allocator) -> (o:Team,version:Version,error:Error) {
    body:[]u8
    name:[DOC_NAME]u8
    body,version=load(b,team_doc(team,name[:]),.Team,allocator) or_return
    o=team_decode(body,allocator) or_return
    o.accounts=b.accounts
    for &m,i in o.members {
        if m.user!={} || o.accounts.lookup==nil {continue}
        // Both registration and approved pairing bind the original membership key.
        user,_:=resolve(o.accounts,m.key)
        if user=={} {continue}
        for other,j in o.members {
            if i!=j && other.user==user {return {},{},.Conflict}
        }
        m.user=user
    }
    // What a server shows of a team may list no member; what it keeps has an admin.
    if o.id!=team || admins(&o)==0 {return {},{},.Corrupt}
    return
}

@(private)
team_save :: proc(b:Backing,o:^Team,expect:Version,allocator:runtime.Allocator) -> Error {
    w:=team_encode(o,allocator)
    name:[DOC_NAME]u8
    return save(b,team_doc(o.id,name[:]),&w,expect)
}

// --- What a server calls: each reads the team, changes it, writes it back
// while nobody else wrote it and adds its line to the team's log (audit.odin),
// in allocator, which the caller frees at once.

// The team as the server holds it now.
team_read :: proc(b:Backing,team:kai.Team_Id,allocator:=context.temp_allocator) -> (o:Team,error:Error) {
    o,_=team_load(b,team,allocator) or_return
    return
}

// Makes the team id with admin its one member; Exists when the server has it.
// free: an open server made it without the operator's secret, so admin is its
// maker.
team_create :: proc(b:Backing,id:kai.Team_Id,name:string,admin:Member,now:i64,free:=false,allocator:=context.temp_allocator) -> Error {
    admin:=admin
    if b.accounts.lookup!=nil {
        user,revoked:=resolve(b.accounts,admin.key)
        if revoked {return .Unauthorized}
        admin.user=user
    }
    o:=team_make(id,name,admin,allocator) or_return
    if free {o.maker=admin.key}
    e:=team_save(b,&o,{},allocator)
    return logged(e==.Conflict?.Exists:e,b,id,{},admin.key,now,allocator,"made the team %s",name)
}

member_set :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,member:Member,now:i64,allocator:=context.temp_allocator) -> Error {
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        member:=member
        if b.accounts.lookup!=nil {
            user,revoked:=resolve(b.accounts,member.key)
            if revoked {
                if _,listed:=place(o.members[:],member.key);!listed {return .Unauthorized}
            }
            member.user=user
        }
        team_member_set(&o,actor,member) or_return
        key,roles:=member.key,ROLE_WORDS
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,{},actor,now,allocator,"member %s@%s (%s) is %s",member.name,member.device,short(key[:]),roles[member.role])}
    }
    return .Busy
}

member_remove :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,key:kai.Key,now:i64,allocator:=context.temp_allocator) -> Error {
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        team_member_remove(&o,actor,key,now) or_return
        gone:=key
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,{},actor,now,allocator,"member %s is out of the team",short(gone[:]))}
    }
    return .Busy
}

repo_set :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,repo:Repo,now:i64,allocator:=context.temp_allocator) -> Error {
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        was,_:=team_repo(&o,repo.id)
        changed:=team_repo_set(&o,actor,repo) or_return
        if !changed {return .None}
        access,roles:=ACCESS_WORDS,ROLE_WORDS
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,repo.id,actor,now,allocator,"repository %s is for %s, least role %s%s",repo.name,access[repo.access],roles[repo.min_role],roles_changed(&o,was.roles[:],repo.roles[:],allocator))}
    }
    return .Busy
}

// Takes a repository out of the team. Its documents stay until repo_forget.
repo_remove :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,repo:kai.Repo_Id,now:i64,allocator:=context.temp_allocator) -> Error {
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        team_repo_remove(&o,actor,repo) or_return
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,repo,actor,now,allocator,"repository removed from the team")}
    }
    return .Busy
}

// Removes the documents of a repository the team no longer lists, so one of
// its id listed again begins with no branch, head or lock. Exists while the
// team lists it. The caller lets nothing else write them meanwhile.
repo_forget :: proc(b:Backing,team:kai.Team_Id,repo:kai.Repo_Id,allocator:=context.temp_allocator) -> Error {
    o,_:=team_load(b,team,allocator) or_return
    if _,listed:=team_repo(&o,repo);listed {return .Exists}
    for kind in REPO_DOCS {
        name:[DOC_NAME]u8
        doc:=repo_doc(kind,team,repo,name[:])
        removed:=false
        for _ in 0..<UPDATE_TRIES {
            _,version,e:=b.get(b.data,doc,allocator)
            if e==.None {_,e=b.put(b.data,doc,nil,version)}
            if e==.Conflict {continue}
            if e!=.Missing && e!=.None {return e}
            removed=true
            break
        }
        if !removed {return .Busy}
    }
    return .None
}

// Keeps an invite of secret, which the caller drew and hands to the admin:
// for role, for seconds from now, naming the person when name is not "".
invite_make :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,secret:[32]u8,role:kai.Role,name:string,now:i64,seconds:i64,allocator:=context.temp_allocator) -> Error {
    if seconds<=0 || seconds>INVITE_SECONDS_MAX {return .Invalid_Argument}
    invite:=Invite{hash=secret_hash(secret),role=role,expires=now+seconds*1e9,name=name}
    roles:=ROLE_WORDS
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        team_invite_add(&o,actor,invite,now) or_return
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,{},actor,now,allocator,"invite %s made: %s for %s",short(invite.hash[:]),roles[role],name!=""?name:"whoever joins")}
    }
    return .Busy
}

invite_drop :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,hash:[32]u8,now:i64,allocator:=context.temp_allocator) -> Error {
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        team_invite_drop(&o,actor,hash) or_return
        dropped:=hash
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,{},actor,now,allocator,"invite %s dropped",short(dropped[:]))}
    }
    return .Busy
}

// Admits member.key by the invite of secret. Of two devices that redeem one
// invite at once, the write of one holds and the other finds it gone.
invite_redeem :: proc(b:Backing,team:kai.Team_Id,secret:[32]u8,member:Member,now:i64,allocator:=context.temp_allocator) -> (role:kai.Role,error:Error) {
    used,roles:=secret_hash(secret),ROLE_WORDS
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        member:=member
        if b.accounts.lookup!=nil {
            user,revoked:=resolve(b.accounts,member.key)
            if revoked {return {},.Unauthorized}
            member.user=user
        }
        role=team_invite_redeem(&o,secret,member,now) or_return
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return role,logged(e,b,team,{},member.key,now,allocator,"invite %s admitted %s@%s as %s",short(used[:]),member.name,member.device,roles[role])}
    }
    return {},.Busy
}

// Keeps a token of secret, which the caller drew and hands to the admin.
token_make :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,secret:[32]u8,scopes:Scopes,label:string,now:i64,seconds:i64,allocator:=context.temp_allocator) -> Error {
    if seconds<=0 || seconds>TOKEN_SECONDS_MAX {return .Invalid_Argument}
    token:=Token{hash=secret_hash(secret),scopes=scopes,expires=now+seconds*1e9,label=label}
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        team_token_add(&o,actor,token,now) or_return
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,{},actor,now,allocator,"token %s made: %s, for %d days",short(token.hash[:]),label!=""?label:"no label",seconds/(24*3600))}
    }
    return .Busy
}

token_drop :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,hash:[32]u8,now:i64,allocator:=context.temp_allocator) -> Error {
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        team_token_drop(&o,actor,hash) or_return
        dropped:=hash
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,{},actor,now,allocator,"token %s dropped",short(dropped[:]))}
    }
    return .Busy
}

// Whether the token of secret gives scope in team now.
token_allows :: proc(b:Backing,team:kai.Team_Id,secret:[32]u8,scope:Scope,now:i64,allocator:=context.temp_allocator) -> bool {
    o,_,e:=team_load(b,team,allocator)
    return e==.None && team_token_allows(&o,secret,scope,now)
}

// Sets who writes the team's cache: an admin's.
policy_set :: proc(b:Backing,team:kai.Team_Id,actor:kai.Key,policy:Cache_Policy,now:i64,allocator:=context.temp_allocator) -> Error {
    if policy>max(Cache_Policy) {return .Invalid_Argument}
    words:=POLICY_WORDS
    for _ in 0..<UPDATE_TRIES {
        o,version:=team_load(b,team,allocator) or_return
        if !is_admin(&o,actor) {return .Unauthorized}
        if o.cache_policy==policy {return .None}
        o.cache_policy=policy
        if e:=team_save(b,&o,version,allocator);e!=.Conflict {return logged(e,b,team,{},actor,now,allocator,"the cache is written by %s",words[policy])}
    }
    return .Busy
}

// Rehearse on a detached document. The original bytes remain the rollback copy.
// The directory contains bindings established by proof of each existing key.
team_reenroll :: proc(snapshot:[]u8,accounts:Accounts,allocator:=context.temp_allocator) -> (
    enrolled:[]u8,error:Error,
) {
    original:=team_of_bytes(snapshot,allocator) or_return
    if admins(&original)==0 {return nil,.Corrupt}
    copy_team:=team_of_bytes(snapshot,allocator) or_return
    copy_team.accounts=accounts
    for &m,i in copy_team.members {
        user,revoked:=resolve(accounts,m.key)
        if revoked || user=={} || m.user!={} && m.user!=user {return nil,.Unauthorized}
        for other in copy_team.members[:i] {if other.user==user {return nil,.Conflict}}
        m.user=user
    }
    for m in original.members {
        role,found:=team_role(&copy_team,m.key)
        if !found || role!=m.role {return nil,.Conflict}
        for repo in original.repos {
            if team_repo_role(&original,repo.id,m.key)!=team_repo_role(&copy_team,repo.id,m.key) ||
               team_repo_peer(&original,repo.id,m.key)!=team_repo_peer(&copy_team,repo.id,m.key) {
                return nil,.Conflict
            }
        }
    }
    return team_bytes(&copy_team,allocator)
}

// A secondary machine caches its own key in place of the membership key.
// This projection is never saved to the backing. Explicit grants keep their
// effective role even if the original device has since been revoked.
team_device_view :: proc(o:^Team,key:kai.Key) -> bool {
    i,found:=membership(o,key)
    if !found || o.members[i].key==key {return false}
    if _,taken:=place(o.members[:],key);taken {return false}
    m:=o.members[i]
    if m.role!=.Admin {
        o.invites,o.tokens,o.departed=nil,nil,nil
        #reverse for repo,j in o.repos {
            if team_repo_role(o,repo.id,key)<.Reader {ordered_remove(&o.repos,j)}
        }
        if m.role==.None {
            #reverse for other,j in o.members {
                if other.key==m.key {continue}
                shared:=false
                for repo in o.repos {
                    if team_repo_peer(o,repo.id,key) && team_repo_peer(o,repo.id,other.key) {
                        shared=true
                        break
                    }
                }
                if !shared {ordered_remove(&o.members,j)}
            }
        }
    }
    for &repo in o.repos {
        #reverse for &grant,j in repo.roles {
            if grant.key==m.key {grant.key=key}
            else if m.role!=.Admin {ordered_remove(&repo.roles,j)}
        }
        roles_sort(&repo)
    }
    if left,was:=place(o.departed[:],key);was {ordered_remove(&o.departed,left)}
    at,_:=place(o.members[:],m.key)
    o.members[at].key=key
    slice.sort_by(o.members[:],proc(a,b:Member) -> bool {
        x,y:=a.key,b.key
        return mem.compare(x[:],y[:])<0
    })
    return true
}

@(private)
roles_sort :: proc(repo:^Repo) {
    slice.sort_by(repo.roles[:],proc(a,b:Repo_Role) -> bool {
        x,y:=a.key,b.key
        return mem.compare(x[:],y[:])<0
    })
}
