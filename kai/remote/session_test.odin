package remote

import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import wire "mirai:net"
import "mirai:std/base"
import "mirai:store"

@(test)
a_full_or_closed_relay_leaves_room_for_direct_peers :: proc(t:^testing.T) {
    sim:wire.Sim_Network
    if !testing.expect(t,wire.sim_network_init(&sim,{})) {return}
    defer wire.sim_network_destroy(&sim)
    other:=wire.sim_endpoint_transport(&sim,1)
    lu:Live_Udp
    tr:=live_transport(&lu,wire.sim_endpoint_transport(&sim,0))
    r:=new(Relay)
    defer free(r)
    lu.relay,r.node=r,wire.address_loopback(7350)
    through,_:=wire.address_relay(r.node,{0=8})
    direct:=wire.address_memory(1)
    for _ in r.incoming.packets {
        testing.expect(t,packet_put(&r.incoming,through.peer,{1}))
        testing.expect(t,packet_put(&r.out,through.peer,{2}))
    }
    testing.expect(t,!packet_put(&r.incoming,through.peer,{1}))
    testing.expect_value(t,other.send(other.data,{{wire.address_memory(0),{3}}}),1)
    bytes:[2][wire.PACKET_BYTES]u8
    batch:=[2]wire.Datagram{{bytes=bytes[0][:]},{bytes=bytes[1][:]}}
    testing.expect_value(t,tr.receive(tr.data,batch[:]),2)
    testing.expect(t,batch[0].address==through && batch[0].bytes[0]==1)
    testing.expect(t,batch[1].address==direct && batch[1].bytes[0]==3)
    for _ in 0..<2 {
        testing.expect_value(t,tr.send(tr.data,{{through,{4}},{direct,{5}}}),1)
        batch[0].bytes=bytes[0][:]
        testing.expect_value(t,other.receive(other.data,batch[:1]),1)
        testing.expect(t,batch[0].bytes[0]==5)
        lu.relay=nil
    }
    testing.expect_value(t,live_relay_stats(&lu).dropped,u64(2))
}

@(private="file")
Frame :: struct {kind:kai.Msg,bytes:[]u8} // bytes: all after the kind, the id first

@(private="file")
Script :: struct {frames:[]Frame}

// Answers the first request with the script's frames, then holds the
// connection open: whatever ends it is the machine's doing.
@(private="file")
script_run :: proc(f:^Fake,c:^kai.Conn) {
    s:=(^Script)(f.data)
    buffer:=make([]u8,kai.FRAME_MAX+kai.NOISE_TAG,context.temp_allocator)
    if _,_,_,ok:=fake_receive(f,c,buffer);!ok {return}
    for x in s.frames {kai.conn_send(c,x.kind,x.bytes)}
    for !sync.atomic_load(&f.stop) {fake_receive(f,c,buffer,10*time.Millisecond)}
}

// The bytes of parts, one after another.
@(private="file")
cat :: proc(parts:..[]u8) -> []u8 {
    w:=kai.writer_make(context.temp_allocator)
    for p in parts {kai.write_bytes(&w,p)}
    return w.data[:]
}

@(private="file")
sized :: proc(text:string) -> []u8 {
    w:=kai.writer_make(context.temp_allocator)
    kai.write_sized(&w,text)
    return w.data[:]
}

@(private="file") ONE :: []u8{1,0,0,0} // the id of a session's first request
@(private="file") TWO :: []u8{2,0,0,0}
@(private="file") ORG :: kai.Org_Id{0=7}
@(private="file") REPO :: kai.Repo_Id{0=9}

@(private="file")
Hostile_Store :: struct {s:store.Store}

// Each answer a server gives a session, cut short, with bytes after it, of
// another request, with a code or a count out of its range or past what was
// asked, ends the session with Corrupt; nothing of it is kept, and the
// session's next call is Unreachable. What a refusal says is kept as text
// with nothing that steers a terminal; a Locked refusal names its holder.
@(test)
hostile_answers_end_the_session :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-remote-hostile")
    hs:Hostile_Store
    se:store.Error
    hs.s,se=store.open(strings.concatenate({folder,"/machine"},context.temp_allocator))
    if !testing.expect_value(t,se,store.Error.None) {return}
    defer store.close(&hs.s)
    context.user_ptr=&hs
    key:kai.Key
    key[0]=3
    address:=store.address_of_bytes(transmute([]u8)string("abc"))
    lying:=store.address_of_bytes({1})
    one_address:=cat({1,0},address[:])
    org,repo:=ORG,REPO
    refs:authority.Refs
    refs_doc,_:=authority.refs_bytes(&refs)
    chunk:=cat({1,0},lying[:],{store.CODEC_NONE},{3,0,0,0},{3,0,0,0},transmute([]u8)string("abc"))
    long_note:=make([]u8,1+size_of(kai.Org_Id)+size_of(kai.Key)+kai.NOTE_MAX+1,context.temp_allocator)
    long_note[0]=u8(kai.Event_Kind.Note)
    meet:=make([]u8,size_of(Meeting),context.temp_allocator)
    Call :: proc(l:^Session) -> kai.Error
    org_read_call :: proc(l:^Session) -> kai.Error {_,_,e:=org_read(l,ORG);return e}
    get_call :: proc(l:^Session) -> kai.Error {
        hs:=(^Hostile_Store)(context.user_ptr)
        lacking:=make([dynamic]store.Hash,context.temp_allocator)
        return get(l,&hs.s,ORG,REPO,{store.address_of_bytes(transmute([]u8)string("abc"))},&lacking)
    }
    watch_call :: proc(l:^Session) -> kai.Error {
        watch(l,ORG) or_return
        _,e:=event_wait(l,2*time.Second)
        return e
    }
    // An event that comes while a later request waits for its answer.
    watch_then_ask :: proc(l:^Session) -> kai.Error {
        watch(l,ORG) or_return
        _,e:=note(l,ORG,{},{1})
        return e
    }
    cases:=[]struct {name:string,call:Call,frames:[]Frame,want:kai.Error} {
        // What every answer is.
        {"an answer with no id",org_read_call,{{.Ok,{1,0}}},.Corrupt},
        {"an answer to another request",org_read_call,{{.Ok,TWO}},.Corrupt},
        {"a refusal of no code",org_read_call,{{.Fail,ONE}},.Corrupt},
        {"a refusal of code zero",org_read_call,{{.Fail,cat(ONE,{0})}},.Corrupt},
        {"a refusal of a code it does not know",org_read_call,{{.Fail,cat(ONE,{u8(max(kai.Refusal))+1})}},.Corrupt},
        {"a refusal of another request",org_read_call,{{.Fail,cat(TWO,{u8(kai.Refusal.Invalid)})}},.Corrupt},
        {"a hold in the way cut short",org_read_call,{{.Fail,cat(ONE,{u8(kai.Refusal.Locked)},key[:10])}},.Corrupt},
        {"a hold in the way at no path",org_read_call,{{.Fail,cat(ONE,{u8(kai.Refusal.Locked)},key[:],sized("../a"))}},.Corrupt},
        {"a hold in the way with bytes after it",org_read_call,{{.Fail,cat(ONE,{u8(kai.Refusal.Locked)},key[:],sized("a"),{0})}},.Corrupt},
        {"chunks to a request that asked none",org_read_call,{{.Chunks,cat(ONE,{0,0})}},.Corrupt},
        {"a lack to a request that asked none",org_read_call,{{.Lack,cat(ONE,{0,0})}},.Corrupt},
        {"a message only a machine sends",org_read_call,{{.Get,cat(ONE,org[:],repo[:],{0,0})}},.Corrupt},
        {"an event to a session that watches nothing",org_read_call,{{.Event,cat(ONE,{u8(kai.Event_Kind.Org)},org[:])}},.Corrupt},
        {"more chunks than were asked",get_call,{{.Chunks,cat(ONE,{2,0})}},.Corrupt},
        {"more lacks than were asked",get_call,{{.Lack,cat(ONE,{2,0},address[:],lying[:])}},.Corrupt},
        {"a lack cut short",get_call,{{.Lack,cat(ONE,{2,0},address[:])}},.Corrupt},
        {"a chunk that is not its address",get_call,{{.Chunks,cat(ONE,chunk)}},.Corrupt},
        {"chunks of another request",get_call,{{.Chunks,cat(TWO,{0,0})}},.Corrupt},
        // What each answer holds.
        {"an org that is no document",org_read_call,{{.Ok,cat(ONE,{1,2,3})}},.Corrupt},
        {"an org that is refs",org_read_call,{{.Ok,cat(ONE,refs_doc)}},.Corrupt},
        {"refs that are no document",proc(l:^Session) -> kai.Error {_,_,e:=refs_read(l,ORG,REPO);return e},{{.Ok,cat(ONE,{9})}},.Corrupt},
        {"a role past the last",proc(l:^Session) -> kai.Error {_,e:=invite_redeem(l,ORG,{},"a","b");return e},{{.Ok,cat(ONE,{u8(max(kai.Role))+1})}},.Corrupt},
        {"a role with bytes after it",proc(l:^Session) -> kai.Error {_,e:=invite_redeem(l,ORG,{},"a","b");return e},{{.Ok,cat(ONE,{1,0})}},.Corrupt},
        {"a scope it does not know",proc(l:^Session) -> kai.Error {_,e:=token_use(l,ORG,{});return e},{{.Ok,cat(ONE,{0x80})}},.Corrupt},
        {"no scope byte",proc(l:^Session) -> kai.Error {_,e:=token_use(l,ORG,{});return e},{{.Ok,ONE}},.Corrupt},
        {"a secret cut short",proc(l:^Session) -> kai.Error {_,e:=invite_make(l,ORG,.Reader,"a",60);return e},{{.Ok,cat(ONE,key[:31])}},.Corrupt},
        {"a move cut short",proc(l:^Session) -> kai.Error {_,e:=head_set(l,ORG,REPO,kai.Revision{0=1});return e},{{.Ok,cat(ONE,{0,0,0,0},key[:31])}},.Corrupt},
        {"a count of holds cut short",proc(l:^Session) -> kai.Error {_,e:=hold_drop(l,ORG,REPO,{"a"});return e},{{.Ok,cat(ONE,{1})}},.Corrupt},
        {"an output of the cache cut short",proc(l:^Session) -> kai.Error {out:[1]store.Hash;return cache_get(l,ORG,{{}},out[:])},{{.Ok,cat(ONE,key[:31])}},.Corrupt},
        {"an output that stands with bytes after it",proc(l:^Session) -> kai.Error {_,e:=cache_put(l,ORG,{},{});return e},{{.Ok,cat(ONE,key[:],{0})}},.Corrupt},
        {"a note delivered to no count",proc(l:^Session) -> kai.Error {_,e:=note(l,ORG,{},{1});return e},{{.Ok,ONE}},.Corrupt},
        {"a room with no lack",proc(l:^Session) -> kai.Error {_,e:=missing(l,ORG,REPO,{{}});return e},{{.Ok,cat(ONE,{1,0,0,0,0,0,0,0})}},.Corrupt},
        {"more missing than were asked",proc(l:^Session) -> kai.Error {_,e:=missing(l,ORG,REPO,{{}});return e},{{.Ok,cat(ONE,{1,0,0,0,0,0,0,0},{2,0},address[:],lying[:])}},.Corrupt},
        {"what is missing with bytes after it",proc(l:^Session) -> kai.Error {_,e:=missing(l,ORG,REPO,{{}});return e},{{.Ok,cat(ONE,{1,0,0,0,0,0,0,0},one_address,{0})}},.Corrupt},
        {"no count of sources",proc(l:^Session) -> kai.Error {out:[kai.SOURCES_MAX]Source;_,e:=sources(l,ORG,REPO,{},&out);return e},{{.Ok,ONE}},.Corrupt},
        {"more sources than one download meets",proc(l:^Session) -> kai.Error {out:[kai.SOURCES_MAX]Source;_,e:=sources(l,ORG,REPO,{},&out);return e},{{.Ok,cat(ONE,{kai.SOURCES_MAX+1})}},.Corrupt},
        {"a source cut short",proc(l:^Session) -> kai.Error {out:[kai.SOURCES_MAX]Source;_,e:=sources(l,ORG,REPO,{},&out);return e},{{.Ok,cat(ONE,{1},key[:])}},.Corrupt},
        {"truncated proposal",proc(l:^Session) -> kai.Error {
            _,e:=ephemeral_list(l,ORG,REPO);return e
        },{{.Ok,cat(ONE,{1,0},sized("draft"),address[:])}},.Corrupt},
        {"too many proposals",proc(l:^Session) -> kai.Error {
            _,e:=ephemeral_list(l,ORG,REPO);return e
        },{{.Ok,cat(ONE,{255,255})}},.Corrupt},
        {"extra proposal drop data",proc(l:^Session) -> kai.Error {
            return ephemeral_drop(l,ORG,REPO,"draft")
        },{{.Ok,cat(ONE,{1})}},.Corrupt},
        // What a watching session is told.
        {"an event with no id",watch_call,{{.Ok,ONE},{.Event,{1,0}}},.Corrupt},
        {"an event of another watch",watch_call,{{.Ok,ONE},{.Event,cat(TWO,{u8(kai.Event_Kind.Org)},org[:])}},.Corrupt},
        {"an event of no kind",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{0},org[:])}},.Corrupt},
        {"an event of a kind it does not know",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(max(kai.Event_Kind))+1},org[:])}},.Corrupt},
        {"an event cut short of its org",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Org)},org[:9])}},.Corrupt},
        {"an org event with bytes after it",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Org)},org[:],{0})}},.Corrupt},
        {"a refs event cut short",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Refs)},org[:],repo[:5])}},.Corrupt},
        {"a note with no sender",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Note)},org[:],key[:5])}},.Corrupt},
        {"a note past its bound",watch_call,{{.Ok,ONE},{.Event,cat(ONE,long_note)}},.Corrupt},
        {"a meeting cut short",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Meet)},org[:],meet[1:])}},.Corrupt},
        {"an empty relay packet",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Session_Data)},org[:],key[:])}},.Corrupt},
        {"an oversized relay packet",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Session_Data)},org[:],key[:],make([]u8,kai.SESSION_PACKET+1,context.temp_allocator))}},.Corrupt},
        {"an empty relay address",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Session_Data)},org[:],make([]u8,32,context.temp_allocator),{1})}},.Corrupt},
        {"a relay packet",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Session_Data)},org[:],key[:],{1})}},.None},
        {"an answer where an event was waited for",watch_call,{{.Ok,ONE},{.Ok,ONE}},.Corrupt},
        {"an event of another watch while a request waits",watch_then_ask,{{.Ok,ONE},{.Event,cat({7,0,0,0},{u8(kai.Event_Kind.Org)},org[:])}},.Corrupt},
        {"an event longer than any while a request waits",watch_then_ask,{{.Ok,ONE},{.Event,cat(ONE,long_note)}},.Corrupt},
        // What reads, and stays a session's.
        {"a meeting",watch_call,{{.Ok,ONE},{.Event,cat(ONE,{u8(kai.Event_Kind.Meet)},org[:],meet)}},.None},
        {"a refusal",org_read_call,{{.Fail,cat(ONE,{u8(kai.Refusal.Missing)},transmute([]u8)string("no \x1b[31morg\x00 here"))}},.Missing},
        {"a hold in the way",proc(l:^Session) -> kai.Error {_,e:=bookmark_move(l,ORG,REPO,"main",{},kai.Revision{0=1});return e},{{.Fail,cat(ONE,{u8(kai.Refusal.Locked)},key[:],sized("levels/a.scene"))}},.Locked},
        {"lines of a log that are none",proc(l:^Session) -> kai.Error {x,e:=audit_read(l,ORG,9);return e==.None && len(x)==0?.None:.Corrupt},{{.Ok,cat(ONE,transmute([]u8)string("\x00\xff\nnot a line\n"))}},.None},
    }
    identity:=kai.identity_make()
    for c in cases {
        script:=Script{frames=c.frames}
        f:Fake
        if !testing.expectf(t,fake_start(&f,script_run,&script),"%s: the test's server starts",c.name) {continue}
        l:Session
        if testing.expectf(t,session_open(&l,fake_name(&f),identity)==.None,"%s: a session opens",c.name) {
            e:=c.call(&l)
            testing.expectf(t,e==c.want,"%s: %v, not %v",c.name,e,c.want)
            if c.want==.Corrupt {
                _,_,next:=org_read(&l,ORG)
                testing.expectf(t,next==.Unreachable,"%s: the session ended, its next call is %v",c.name,next)
            }
            if c.want==.Missing {
                testing.expectf(t,l.why=="no ?[31morg? here","%s: the refusal says %q",c.name,l.why)
            }
            if c.want==.Locked {
                testing.expectf(t,l.holder==key && l.holder_path=="levels/a.scene","%s: %v %q",c.name,l.holder,l.holder_path)
            }
            session_close(&l)
        }
        fake_stop(&f)
    }
}

@(test)
ephemeral_requests_refuse_invalid_names_revisions_and_lifetimes :: proc(t:^testing.T) {
    l:Session
    for name in ([]string{"","bad name","bad\x00",string(make([]u8,256,context.temp_allocator))}) {
        testing.expect_value(t,ephemeral_set(&l,ORG,REPO,name,{0=1},60),kai.Error.Invalid_Argument)
        testing.expect_value(t,ephemeral_drop(&l,ORG,REPO,name),kai.Error.Invalid_Argument)
        _,e:=ephemeral_get(&l,ORG,REPO,name)
        testing.expect_value(t,e,kai.Error.Invalid_Argument)
    }
    for ttl in ([]u32{0,kai.EPHEMERAL_SECONDS_MAX+1}) {
        testing.expect_value(t,ephemeral_set(&l,ORG,REPO,"a",{0=1},ttl),kai.Error.Invalid_Argument)
    }
    testing.expect_value(t,ephemeral_set(&l,ORG,REPO,"a",{},60),kai.Error.Invalid_Argument)
}

@(test)
a_dropped_watch_reauthenticates_and_restores_its_host_within_grace :: proc(t:^testing.T) {
    Mode :: enum {Recover,Expire,Revoke,Stop}
    State :: struct {mode:Mode,attempt:int,peer:kai.Key,announcement:[]u8,cancel:bool}
    script :: proc(f:^Fake,c:^kai.Conn) {
        x:=(^State)(f.data)
        x.attempt+=1
        buffer:=make([]u8,kai.FRAME_MAX+kai.NOISE_TAG,context.temp_allocator)
        kind,id,body,ok:=fake_receive(f,c,buffer)
        org:=ORG
        if !ok || kind!=.Watch || string(body)!=string(org[:]) || c.peer!=x.peer {return}
        if x.attempt>1 {
            switch x.mode {
            case .Recover: if x.attempt==2 {return}
            case .Revoke: fake_send(c,.Fail,id,{u8(kai.Refusal.Unauthorized)});return
            case .Stop: sync.atomic_store(&x.cancel,true);return
            case .Expire:
                for !sync.atomic_load(&f.stop) {fake_receive(f,c,buffer,10*time.Millisecond)}
                return
            }
        }
        if !fake_send(c,.Ok,id) {return}
        open,req,data,read:=fake_receive(f,c,buffer)
        if !read || open!=.Session_Open {return}
        if x.attempt==1 {
            x.announcement=data
            fake_send(c,.Ok,req)
            return
        }
        if string(data)!=string(x.announcement) {return}
        fake_send(c,.Event,id,{u8(kai.Event_Kind.Org)},org[:])
        fake_send(c,.Ok,req)
    }
    for mode in Mode {
        identity:=kai.identity_make()
        state:=State{mode=mode,peer=identity.key}
        f:Fake
        if !testing.expect(t,fake_start(&f,script,&state,mode==.Recover?3:2)) {return}
        defer fake_stop(&f)
        l:Session
        opened:=session_open(&l,fake_name(&f),identity,&state.cancel)
        if !testing.expect_value(t,opened,kai.Error.None) {return}
        defer session_close(&l)
        if !testing.expect_value(t,watch(&l,ORG),kai.Error.None) {return}
        own:=[1]kai.Session_Candidate{{port=8123}}
        announced:=live_open(&l,ORG,REPO,{0=1},{1=2},own[:])
        if !testing.expect_value(t,announced,kai.Error.None) {return}
        own[0].port=0
        start:=time.tick_now()
        grace:=mode==.Expire?150*time.Millisecond:3*time.Second
        event,e:=event_wait(&l,time.Second,grace)
        elapsed:=time.tick_since(start)
        testing.expect(t,elapsed<time.Second)
        switch mode {
        case .Recover:
            testing.expect(t,e==.None && event.lost && event.org==ORG)
            next,read:=event_wait(&l,time.Second)
            testing.expect(t,read==.None && next.kind==.Org && next.org==ORG)
        case .Expire:
            testing.expect(t,e==.Unreachable && elapsed>=grace-time.Millisecond)
        case .Revoke:
            testing.expect(t,e==.Unauthorized)
        case .Stop:
            testing.expect(t,e==.Unreachable && sync.atomic_load(&state.cancel))
        }
    }
}
