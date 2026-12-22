package game

import "mirai:core"
import abilities "plugins:abilities/runtime"
import audio "mirai:engine/audio"
import inp "mirai:engine/input"
import phys "plugins:physics/runtime"
import save "mirai:engine/save"
import "mirai:engine/scene"

// The rules of the level. What an attack does, how long it takes and what it sounds like are rows of
// assets/hero/abilities.records; what moves and what a trigger opens are Movers and Signals of the
// scene. Here is only what neither says: what a touch means and what a death does.

ATTRIBUTE_HEALTH :: abilities.Ability_Attribute(1)
ATTRIBUTE_SPEED :: abilities.Ability_Attribute(2) // scales the walk: 0 while dead
ATTRIBUTE_JUMP :: abilities.Ability_Attribute(3)

STATUS_HURT :: abilities.Ability_Status(1) // just hit: takes no other hit
STATUS_DEAD :: abilities.Ability_Status(2) // no hit stops its death
TAG_REACTION :: abilities.Ability_Tag(1)   // starts over whatever runs (Ability_Kit.interrupts)
TAG_DEATH :: abilities.Ability_Tag(2)

// Who an attack can hurt: the target_tags of its effect.
TAG_HERO :: scene.Tag(0)
TAG_GUARD :: scene.Tag(1)

FALL_DAMAGE :: f32(-10000)

@(actions)
Action :: enum u8 {Attack}

action_defaults :: proc "contextless" () -> [Action]inp.Action_Bindings {
    return {.Attack=inp.button(.Mouse_Left,.West)}
}

// On the body of the player. The save keeps it, so a respawn brings back the coins of the checkpoint.
@(component)
Hero :: struct {coins:i32}

// What dies when its health runs out: death is the ability it plays, and its end is the end of it.
@(component)
Mortal :: struct {death:core.Record(abilities.Ability)}

// What touching a zone means. Each is a Volume of the scene with one of these.
Touch_Kind :: enum u8 {Coin,Checkpoint,Abyss,Goal}

@(component)
Touch :: struct {
    kind:Touch_Kind,
    used:bool, // a checkpoint already reached
}

@(step="fixed",stage="react",server)
game_touches :: proc(
    touches:^core.Table(Touch),heroes:^core.Table(Hero),
    users:^core.Table(abilities.Ability_User,.Read),locals:^core.Table(abilities.Ability_Local,.Read),
    events:core.Ref(phys.Physics_Events),shell:^Shell,requests:^abilities.Ability_Requests,
    saves:^save.Save_Requests,sounds:^audio.Sound_Requests,commands:core.Commands,
) {
    for event in events.overlap_begin.items {
        zone,body:=event.collider,event.other
        touch,found:=core.get(touches,zone)
        user,_:=core.view(users,body)
        local,_:=core.view(locals,body)
        // A body that dies touches nothing: a blow into a checkpoint would save it dying.
        if health,mortal:=abilities.ability_value(user.ptr,local.ptr,ATTRIBUTE_HEALTH);!found || !mortal || health<=0 {continue}
        if touch.kind==.Abyss {
            abilities.ability_effect(requests,body,{attribute=ATTRIBUTE_HEALTH,amount=FALL_DAMAGE})
            continue
        }
        hero:=core.edit(heroes,body)
        if hero==nil || touch.used {continue}
        core.edit(touches,zone).used=true
        #partial switch touch.kind {
        case .Coin:
            hero.coins+=1
            audio.play(sounds,"sounds/coin.sound",by=zone)
            core.destroy(commands,zone)
        case .Checkpoint:
            audio.play(sounds,"sounds/checkpoint.sound",by=zone)
            abilities.ability_effect(requests,body,{attribute=ATTRIBUTE_HEALTH,amount=100})
            save.request_checkpoint(saves)
        case .Goal:
            audio.play(sounds,"sounds/win.sound",by=zone)
            shell.page=.Won
        }
    }
}

// Health at zero starts the death; its end takes a guard away and the hero back to the checkpoint.
@(step="fixed",stage="react",server)
game_deaths :: proc(
    mortals:^core.Table(Mortal,.Read),heroes:^core.Table(Hero,.Read),events:core.Ref(abilities.Ability_Events),
    requests:^abilities.Ability_Requests,saves:^save.Save_Requests,commands:core.Commands,
) {
    for event in events.items {
        mortal,found:=core.get(mortals,event.entity)
        if !found {continue}
        #partial switch event.kind {
        case .Depleted:
            if event.attribute==ATTRIBUTE_HEALTH {abilities.ability_use(requests,event.entity,mortal.death)}
        case .Completed:
            if event.ability!=mortal.death {continue}
            if core.has(heroes,event.entity) {save.request_load_checkpoint(saves)} else {core.destroy(commands,event.entity)}
        }
    }
}
