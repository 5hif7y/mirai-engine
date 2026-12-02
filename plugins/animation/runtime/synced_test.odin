package anim

import "core:testing"
import "mirai:core"
import "mirai:std/base"

// A synced rig is asked, before each tick samples, to play what its master plays at the time of the
// master one tick on, and to end what its master does not play.
@(test)
a_synced_rig_plays_the_actions_of_its_master_at_its_time_and_ends_the_others :: proc(t:^testing.T) {
    master,slave:=core.entity_make(1,1),core.entity_make(2,1)
    profile:=action_test_profile();defer action_profile_free(&profile)
    actions:Action_Runtime;defer actions_runtime_free(&actions)
    action_test_plan(&actions,{profile=profile})
    defer actions.plans[0].profile={}
    playing:=Action_State{entity=master}
    playing.slots[0]={action=0,active=true,elapsed=.3}
    action_test_add_state(&actions,playing)
    own:=Action_State{entity=slave}
    own.slots[0]={action=1,active=true,elapsed=.1}
    action_test_add_state(&actions,own)
    synced:core.Table(Synced_Rig);defer core.table_destroy(&synced)
    sync:=SYNCED_RIG_DEFAULT;sync.master=master
    testing.expect(t,core.table_append(&synced,slave,sync))
    requests:Animation_Requests;defer delete(requests.plays.items)
    animation_synced_rigs(core.read(&synced),core.ref(&actions),&requests,{dt=.1,playing=true})
    asked:=requests.plays.items[:]
    if !testing.expect_value(t,len(asked),2) {return}
    testing.expectf(t,asked[0].entity==slave && base.text_get(asked[0].action[:])=="attack" && asked[0].driven && abs(asked[0].at-.4)<1e-6,"it plays attack where the master will be: %v",asked[0])
    testing.expectf(t,asked[1].entity==slave && base.text_get(asked[1].action[:])=="interrupt" && asked[1].stop,"it ends what the master does not play: %v",asked[1])
    actions.states[0].slots[0].finishing=true
    clear(&requests.plays.items)
    sync.enabled=false;core.edit(&synced,slave)^=sync
    animation_synced_rigs(core.read(&synced),core.ref(&actions),&requests,{dt=.1,playing=true})
    testing.expect_value(t,len(requests.plays.items),0)
}
