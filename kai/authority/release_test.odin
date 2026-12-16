package authority

import "base:runtime"
import "core:testing"
import "mirai:kai"

@(test)
release_conditional_history :: proc(t:^testing.T) {
    State :: struct {
        doc:[]u8,
        version:Version,
        conflict:bool,
        owner:kai.Key,
        game:kai.Game_Id,
        first:kai.Release_Id,
    }
    get :: proc(data:rawptr,name:string,allocator:runtime.Allocator) -> ([]u8,Version,Error) {
        state:=(^State)(data)
        if name!=release_name(state.game) || len(state.doc)==0 {return nil,{},.Missing}
        return state.doc,state.version,.None
    }
    put :: proc(data:rawptr,name:string,bytes:[]u8,expect:Version) -> (Version,Error) {
        state:=(^State)(data)
        if state.conflict {
            state.conflict=false
            other:=Backing{data=data,get=get,put=put}
            if release_pin(other,state.game,state.owner,state.first,100)!=.None {return {},.Io}
        }
        if expect!=state.version {return {},.Conflict}
        state.doc=bytes
        state.version[0]+=1
        return state.version,.None
    }
    owner,stranger:=kai.identity_make(),kai.identity_make()
    s:=State{owner=owner.key,game={0=1},first={0=2}}
    b:=Backing{data=&s,get=get,put=put}
    m:=kai.Release_Manifest{game_id=s.game,release_id=s.first,created_at=1,
                            engine_version={0='1'},net_version=1,artifact_count=1}
    m.artifacts[0]={entry={0='a'},digest={0=1},archive_hash={0=2},size=10}
    testing.expect_value(t,kai.release_manifest_sign(&m,&owner),kai.Error.None)
    proof:=[]kai.Release_Digest{m.artifacts[0].digest}
    testing.expect_value(t,release_publish(b,owner.key,&m,nil),Error.Missing)
    testing.expect_value(t,release_publish(b,stranger.key,&m,proof),Error.Unauthorized)
    testing.expect_value(t,release_publish(b,owner.key,&m,proof),Error.None)
    m.release_id={0=3}
    testing.expect_value(t,kai.release_manifest_sign(&m,&stranger),kai.Error.None)
    testing.expect_value(t,release_publish(b,stranger.key,&m,proof),Error.Unauthorized)
    testing.expect_value(t,kai.release_manifest_sign(&m,&owner),kai.Error.None)
    s.conflict=true
    testing.expect_value(t,release_publish(b,owner.key,&m,proof),Error.None)
    testing.expect_value(t,release_pin(b,s.game,s.owner,s.first,50),Error.None)
    held,e:=release_get(b,s.game,s.owner,s.first)
    testing.expect(t,e==.None && held.pinned_until==100)
    testing.expect_value(t,release_rollback(b,s.game,stranger.key,s.first),Error.Unauthorized)
    testing.expect_value(t,release_rollback(b,s.game,s.owner,s.first),Error.None)
    testing.expect_value(t,release_publish(b,owner.key,&m,proof),Error.None)
    d,de:=release_read(b,s.game)
    testing.expect(t,de==.None && d.head==s.first && d.previous_head==m.release_id &&
                     len(d.releases)==2 && d.publisher==kai.release_principal(owner.key))
    m.created_at=2
    testing.expect_value(t,kai.release_manifest_sign(&m,&owner),kai.Error.None)
    testing.expect_value(t,release_publish(b,owner.key,&m,proof),Error.Exists)
    testing.expect_value(t,release_set_tester(b,s.game,s.owner,stranger.key,true),Error.None)
    _,te:=release_get(b,s.game,stranger.key)
    testing.expect_value(t,te,Error.None)
    testing.expect_value(t,release_set_visibility(b,s.game,stranger.key,.Public),Error.Unauthorized)
    testing.expect_value(t,release_set_tester(b,s.game,s.owner,stranger.key,false),Error.None)
    _,revoked:=release_get(b,s.game,stranger.key)
    testing.expect_value(t,revoked,Error.Unauthorized)
    for at in ([6]int{0,6,16,100,len(s.doc)/2,len(s.doc)-1}) {
        s.doc[at]~=1
        _,bad:=release_of_bytes(s.doc)
        testing.expect_value(t,bad,Error.Corrupt)
        s.doc[at]~=1
        _,short:=release_of_bytes(s.doc[:at])
        testing.expect_value(t,short,Error.Corrupt)
    }
}
