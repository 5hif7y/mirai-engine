package locomotion

import cmath "core:math"
import "core:testing"
import "mirai:core"
import input "mirai:engine/input"

@(private="file") STANDING :: f32(1.8) // the height of phys.collider_character

// Crouch held makes the capsule crouch_height tall and walks at crouch_speed; let go under a roof
// lower than standing it stays crouched (cramped) and stands up past the roof.
@(test)
crouching_walks_short_and_slow_and_stands_up_where_there_is_room :: proc(t:^testing.T) {
    f:=new(Loco_Test)
    defer free(f)
    if !loco_test_init(t,f,{0,0,0}) {return}
    defer loco_test_destroy(f)
    walk:=WALK_DEFAULT
    loco_test_box(f,{2,0.1,1.5},{0,1.5,-3.5}) // a roof from 1.4 to 1.6 m over z -5..-2
    loco_test_tick(f,{},30)
    testing.expect_value(t,loco_state(f).mode,MODE_WALKING)
    loco_test_tick(f,{0,0,-1},90,CROUCH)
    testing.expect_value(t,loco_state(f).mode,MODE_CROUCHING)
    testing.expectf(t,abs(height_of(f)-walk.crouch_height)<1e-4,"height %v",height_of(f))
    testing.expectf(t,abs(flat_speed(f)-walk.crouch_speed)<0.05,"crouched speed %v",flat_speed(f))
    z:=loco_position(f).z
    testing.expectf(t,z<-2.5 && z>-4.5,"under the roof at z %v",z)
    loco_test_tick(f,{0,0,-1},10)
    testing.expect_value(t,loco_state(f).mode,MODE_CROUCHING)
    testing.expect(t,abs(height_of(f)-walk.crouch_height)<1e-4,"the roof keeps it crouched")
    testing.expect(t,loco_found(f).standing && loco_found(f).cramped)
    loco_test_tick(f,{0,0,-1},60)
    testing.expect_value(t,loco_state(f).mode,MODE_WALKING)
    testing.expectf(t,abs(height_of(f)-STANDING)<1e-4,"past the roof it stands: %v",height_of(f))
}

// A jump held to its apex reaches jump_height, and one let go at once too, less with jump_cut.
@(test)
a_jump_held_reaches_jump_height_and_one_let_go_early_less :: proc(t:^testing.T) {
    peak :: proc(t:^testing.T,held_ticks:int,height,cut:f32) -> f32 {
        f:=new(Loco_Test)
        defer free(f)
        if !loco_test_init(t,f,{0,0,0}) {return 0}
        defer loco_test_destroy(f)
        loco_test_tick(f,{},20)
        walk:=core.edit(&f.walks,f.e)
        walk.jump_height,walk.jump_cut=height,cut
        start:=loco_position(f).y
        top:=start
        for i in 0..<180 {
            loco_test_tick(f,{},1,JUMP if i<held_ticks else input.Action_Mask(0))
            top=max(top,loco_position(f).y)
        }
        return top-start
    }
    for height in ([?]f32{0.6,1.2,2.9}) {
        held:=peak(t,170,height,0.5)
        testing.expectf(t,abs(held-height)<0.015*height,"held it rises %v, not %v",held,height)
        tapped:=peak(t,1,height,1)
        testing.expectf(t,abs(tapped-height)<0.015*height,"without a cut a tap rises %v, not %v",tapped,height)
        cut:=peak(t,1,height,0.5)
        testing.expectf(t,cut<0.45*height,"cut to half its speed a tap rises %v of %v",cut,height)
    }
}
