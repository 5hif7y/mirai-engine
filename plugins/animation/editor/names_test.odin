package animation_editor

import "core:fmt"
import "core:slice"
import "core:testing"
import "mirai:asset"
import "mirai:core"
import "mirai:editor"
import "mirai:host"
import "mirai:std/base"
import anim "plugins:animation/runtime"

// An entity takes the names of what it plays and of its skeleton; a row of game data, those of the
// whole project.
@(test)
fields_take_the_names_of_what_an_entity_plays_or_of_the_project :: proc(t:^testing.T) {
    f:=new(Pose_Bake_Test)
    defer free(f)
    if !pose_bake_test_init(f,t,"names") {return}
    defer pose_bake_test_destroy(f)
    a:=&f.authoring
    library:=setup_test_character(f,t)
    // A character over that library, and a weapon that plays an .anim by itself.
    set:=anim.character_set_make(library)
    actions:=[1]anim.Action_Definition{anim.ACTION_DEFINITION_DEFAULT}
    base.text_set(actions[0].name[:],"greet")
    base.text_set(actions[0].clip[:],"Wave")
    set.actions.actions=actions[:]
    testing.expect_value(t,anim.character_save(fmt.tprintf("%s/figure.character",a.root),&a.assets.types,{900,1},set),asset.Error.None)
    testing.expect_value(t,asset.animation_save(fmt.tprintf("%s/rifle.anim",a.root),&a.assets.types,{id={900,2},clips={{name="Reload",markers={{time=0,name="click"},{time=0,duration=.2,name="open"}}}}}),asset.Error.None)
    testing.expect(t,host.assets_scan(&a.assets))
    core.add(&f.world.animations,f.rig,anim.Animation{asset={900,1}})
    held:=core.create(&f.world.entities)
    core.add(&f.world.parents,held,core.Parent{entity=f.rig})
    core.settle(&f.info,&f.world,nil)

    s:=&a.session
    w:=core.world_ref(&f.world,&f.info,.World)
    has :: proc(t:^testing.T,q:editor.Names_Query,with,without:[]string,loc:=#caller_location) {
        names,ok:=animation_names(q)
        testing.expectf(t,ok,"%s",q.kind,loc=loc)
        for name in with {testing.expectf(t,slice.contains(names,name),"%s without %s: %v",q.kind,name,names,loc=loc)}
        for name in without {testing.expectf(t,!slice.contains(names,name),"%s with %s",q.kind,name,loc=loc)}
    }
    // Under the rig or in it, by the nearest Animation.
    for entity in ([]core.Entity{f.rig,held}) {
        q:=editor.Names_Query{session=s,world=w,entity=entity}
        q.kind="clip";has(t,q,{"Idle","Walk","Wave"},{"Reload"})
        q.kind="action";has(t,q,{"greet"},{"Wave","Reload"})
        q.kind="socket";has(t,q,{"baton"},{"hand_r","@hand_r"})
        q.kind="point";has(t,q,{"baton","hand_r","@hand_r"},nil)
        q.kind="bone";has(t,q,{"root/pelvis","@hand_r"},{"pelvis"})
        // The name of a bone names it too: it is no missing one.
        q.current="pelvis";has(t,q,{"pelvis"},nil)
    }
    // The rig a component names goes before its own.
    attachment:=anim.Bone_Attachment{rig=f.rig}
    has(t,{session=s,world=w,kind="socket",entity=core.create(&f.world.entities),component=anim.Bone_Attachment,value=&attachment},{"baton"},nil)
    // The rows of a table: the actions of the characters and the clips of what plays without one.
    q:=editor.Names_Query{session=s,world=w}
    q.kind="action";has(t,q,{"greet","Reload"},{"Wave","Idle"})
    q.kind="marker";has(t,q,{"click","open"},nil)
    q.kind="span";has(t,q,{"open"},{"click"})
    _,known:=animation_names({session=s,world=w,kind="colour"})
    testing.expect(t,!known)

    // The lists stay until a file changes, and then only that one is read again.
    m:Animation_Names_Made
    defer animation_names_made_free(&m)
    first:=names_made(&m,s.app,.Clip,nil)
    testing.expect(t,slice.equal(first,[]string{"Idle","Reload","Walk","Wave"}) && len(m.files)==2)
    testing.expect(t,raw_data(names_made(&m,s.app,.Clip,nil))==raw_data(first))
    testing.expect_value(t,asset.animation_save(fmt.tprintf("%s/rifle.anim",a.root),&a.assets.types,{id={900,2},clips={{name="Reload_Empty"}}}),asset.Error.None)
    testing.expect(t,host.assets_scan(&a.assets))
    testing.expect(t,slice.equal(names_made(&m,s.app,.Clip,nil),[]string{"Idle","Reload_Empty","Walk","Wave"}) && len(m.files)==3)
}
