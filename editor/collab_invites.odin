package editor

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:time"
import vcs "mirai:kai"
import wire "mirai:net"
import "mirai:ui"

// Invitations to a session between the members of the project's Kai org. A
// host offers its code to a member its agent is connected to who reads the
// project's repository (vcs.agent_share_peers), with one click; the member's
// agent keeps the offer, which this editor takes each frame into its own list
// and shows in the Share popup, with a dot on the button while one waits.
// Accept joins with the code; Decline tells the host and drops it; Ignore drops
// it and tells nobody. Who may offer and be offered is the org record's, and
// the agent checks it at both ends: this file only shows and asks.

COLLAB_INVITES :: 8  // invitations kept; a newer one past it replaces the oldest
COLLAB_MEMBERS :: 32 // members online the Share popup lists
COLLAB_MEMBERS_EVERY :: 2*time.Second // between two reads of who is online while the agent moves

#assert(wire.INVITE_TEXT_BYTES<=vcs.SHARE_CODE_MAX)

Collab_Answer :: enum u8 {Accept,Decline,Ignore}

// An offer the host made in its session, and whether it was declined.
Collab_Invited :: struct {
    key:vcs.Key,
    id:u64,
    declined:bool,
}

Collab_Invites :: struct {
    incoming:[COLLAB_INVITES]vcs.Share_Note, // offers to this editor, oldest first, one per sender
    incoming_count:int,
    members:[COLLAB_MEMBERS]vcs.Share_Peer,  // connected members of the project's repository
    member_count:int,
    invited:[COLLAB_MEMBERS]Collab_Invited,     // made in the host's session open now
    invited_count:int,
    generation:u64,    // of the agent when members were read
    read_at:time.Tick, // when they were
    link:vcs.Link,     // of the project when they were
}

// What the agent passed of the members: an offer replaces the one its sender
// made before, the oldest going when the list is full; a decline marks the
// offer it names.
collab_invites_receive :: proc(inv:^Collab_Invites,notes:[]vcs.Share_Note) {
    for &n in notes {
        switch n.kind {
        case .Offer:
            if i:=collab_invite_find(inv,n.from);i>=0 {collab_invite_remove(inv,i)}
            if inv.incoming_count==COLLAB_INVITES {collab_invite_remove(inv,0)}
            inv.incoming[inv.incoming_count]=n
            inv.incoming_count+=1
        case .Decline:
            for &o in inv.invited[:inv.invited_count] {
                if o.key==n.from && o.id==n.id {o.declined=true}
            }
        }
    }
}

// Invitations waiting for an answer: the button of the bar shows a dot while
// there is one.
collab_invites_pending :: proc(inv:^Collab_Invites) -> int {return inv.incoming_count}

// The invitation from key, -1 when none.
collab_invite_find :: proc(inv:^Collab_Invites,from:vcs.Key) -> int {
    for &n,i in inv.incoming[:inv.incoming_count] {
        if n.from==from {return i}
    }
    return -1
}

@(private)
collab_invite_remove :: proc(inv:^Collab_Invites,i:int) {
    copy(inv.incoming[i:],inv.incoming[i+1:inv.incoming_count])
    inv.incoming_count-=1
}

// The offer made to key in the session open now, nil when none.
collab_invited_of :: proc(inv:^Collab_Invites,key:vcs.Key) -> ^Collab_Invited {
    for &o in inv.invited[:inv.invited_count] {
        if o.key==key {return &o}
    }
    return nil
}

// The agent of the machine when it runs, else nil.
@(private)
collab_agent :: proc(s:^Session) -> ^vcs.Agent {
    if s.kai==nil || s.kai.team==nil || s.kai.team.status!=.Running {return nil}
    return &s.kai.team.agent
}

// The org and repository of the open project, when its workspace is one of an org.
@(private)
collab_link :: proc(s:^Session) -> (link:vcs.Link,ok:bool) {
    if s.kai==nil || s.kai.team==nil || s.kai.team.view.org<0 || s.kai.state==nil {return}
    return s.kai.team.view.link,true
}

// Each frame: the notes the agent kept, and who is online once the agent moved,
// at most every COLLAB_MEMBERS_EVERY. Offers last as long as the host's session.
collab_invites_poll :: proc(s:^Session) {
    c:=collab_of(s)
    if c==nil {return}
    inv:=&c.invites
    if st:=c.state;st==nil || st.role!=.Host || st.phase!=.Joined {inv.invited_count=0}
    a:=collab_agent(s)
    if a==nil {
        inv.member_count=0
        return
    }
    notes:[vcs.SHARE_NOTES_MAX]vcs.Share_Note
    if n:=vcs.agent_share_take(a,notes[:]);n>0 {collab_invites_receive(inv,notes[:n])}
    link,linked:=collab_link(s)
    if !linked {
        inv.member_count=0
        return
    }
    generation:=vcs.agent_generation(a)
    if link==inv.link && generation==inv.generation && inv.read_at!={} {return}
    if link==inv.link && inv.read_at!={} && time.tick_since(inv.read_at)<COLLAB_MEMBERS_EVERY {return}
    inv.generation,inv.read_at,inv.link=generation,time.tick_now(),link
    inv.member_count=vcs.agent_share_peers(a,link.org,link.repo,inv.members[:])
}

// Offers the host's code to the member key: "" or why not.
collab_invite_send :: proc(s:^Session,key:vcs.Key) -> string {
    c:=collab_of(s)
    st:=collab_state(s)
    if c==nil || st==nil || st.role!=.Host || st.phase!=.Joined || st.code_length==0 {return "Host a session first: its code is what the invitation carries"}
    a:=collab_agent(s)
    link,linked:=collab_link(s)
    if a==nil || !linked {return "The project is in no Kai org this machine's agent syncs"}
    inv:=&c.invites
    offer:=collab_invited_of(inv,key)
    if offer==nil && inv.invited_count==COLLAB_MEMBERS {return "This session invited as many members as it keeps"}
    id:u64
    when crypto.HAS_RAND_BYTES {
        for id==0 {crypto.rand_bytes(mem.ptr_to_bytes(&id))}
    } else {
        return collab_error_text(.No_Random)
    }
    #partial switch vcs.agent_share_send(a,key,.Offer,link.org,link.repo,id,string(st.code[:st.code_length])) {
    case .None:
    case .Unreachable:  return "That member is no longer connected"
    case .Unauthorized: return "That member does not read this repository"
    case:               return "The invitation could not be sent"
    }
    if offer==nil {
        offer=&inv.invited[inv.invited_count]
        inv.invited_count+=1
    }
    offer^={key=key,id=id}
    return ""
}

// Answers the invitation from key: "" or why not. Accept joins the session
// with its code into the open project and keeps the invitation when the join
// is refused; at and transport go to collab_join. Decline tells the sender
// when its agent is connected, and drops it; Ignore drops it alone.
collab_invite_answer :: proc(s:^Session,from:vcs.Key,answer:Collab_Answer,at:=wire.Address{},transport:=wire.Transport{}) -> string {
    c:=collab_of(s)
    if c==nil {return "The editor has no session state"}
    inv:=&c.invites
    i:=collab_invite_find(inv,from)
    if i<0 {return "No invitation from that member waits"}
    n:=inv.incoming[i]
    switch answer {
    case .Accept:
        if c.name_length==0 {collab_name_set(c,"Editor")}
        if error:=collab_join(s,string(n.code[:n.code_len]),string(c.name[:c.name_length]),at=at,transport=transport);error!=.None {return collab_error_text(error)}
    case .Decline:
        if a:=collab_agent(s);a!=nil {vcs.agent_share_send(a,n.from,.Decline,n.org,n.repo,n.id,"")}
    case .Ignore:
    }
    collab_invite_remove(inv,i)
    return ""
}

// ---------------------------------------------------------------- the Share popup

@(private)
share_caption :: proc(ctx:^ui.Context,title:string) {
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(20),align_y=.End}) {
        ui.label(ctx,title,ui.metric(ctx,"font_caption"),ui.tone(ctx,"text_caption"))
    }
}

// The invitations waiting, each with who sent it, the repository and its answers.
@(private)
share_invites_build :: proc(s:^Session,c:^Collab) {
    inv:=&c.invites
    if inv.incoming_count==0 {return}
    g:=s.gui
    ctx:=g.ctx
    share_caption(ctx,"INVITATIONS")
    for i:=0;i<inv.incoming_count;i+=1 {
        n:=&inv.incoming[i]
        ui.id_push(ctx,ui.id(ctx,"share_invite",i))
        text:=fmt.tprintf("%s invites you to %s",string(n.name[:n.name_len]),string(n.repo_name[:n.repo_name_len]))
        ui.text(ctx,text,ui.prose(ctx,11,ui.tone(ctx,"text")))
        answer:Maybe(Collab_Answer)
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(26),gap=6,align_y=.Center}) {
            height:=ui.metric(ctx,"control")
            if ui.button(ctx,ui.id(ctx,"accept"),{label="Accept",variant="accent",width=-1,height=height,size=11,center=true,disabled=s.mode!=.Edit}).clicked {answer=.Accept}
            if ui.button(ctx,ui.id(ctx,"decline"),{label="Decline",variant="field",width=-1,height=height,size=11,center=true}).clicked {answer=.Decline}
            if ui.button(ctx,ui.id(ctx,"ignore"),{label="Ignore",variant="ghost",width=-1,height=height,size=11,center=true}).clicked {answer=.Ignore}
        }
        ui.id_pop(ctx)
        if a,ok:=answer.?;ok {
            if why:=collab_invite_answer(s,n.from,a);why!="" {notify(s,why)}
            break
        }
    }
    ui.spacer(ctx,-1,2)
}

// The members of the project's org online who read its repository, each with
// Invite, once the host's code is there.
@(private)
share_members_build :: proc(s:^Session,c:^Collab,st:^Collab_State) {
    if _,linked:=collab_link(s);!linked || collab_agent(s)==nil {return}
    g:=s.gui
    ctx:=g.ctx
    inv:=&c.invites
    share_caption(ctx,"ONLINE MEMBERS")
    if inv.member_count==0 {
        ui.text(ctx,"No other member of this project's org is online.",ui.prose(ctx,ui.metric(ctx,"font_label"),ui.tone(ctx,"text_muted")))
        return
    }
    for i:=0;i<inv.member_count;i+=1 {
        m:=&inv.members[i]
        offer:=collab_invited_of(inv,m.key)
        ui.id_push(ctx,ui.id(ctx,"share_member",i))
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(28),gap=8,align_y=.Center}) {
            if ui.box(ctx,{width=ui.GROW,height=ui.GROW,direction=.Column,align_y=.Center}) {
                ui.label(ctx,string(m.name[:m.name_len]),12,ui.tone(ctx,"text"),0)
                ui.label(ctx,string(m.device[:m.device_len]),ui.metric(ctx,"font_label"),ui.tone(ctx,"text_muted"),0)
            }
            invited:=offer!=nil && !offer.declined
            if offer!=nil && offer.declined {ui.label(ctx,"Declined",ui.metric(ctx,"font_label"),ui.tone(ctx,"text_muted"))}
            label:=invited?"Invited":"Invite"
            if ui.button(ctx,ui.id(ctx,"invite"),{label=label,variant="field",width=0,height=24,size=10.5,padding=8,center=true,disabled=invited || st.code_length==0}).clicked {
                if why:=collab_invite_send(s,m.key);why!="" {notify(s,why)}
            }
        }
        ui.id_pop(ctx)
    }
}
