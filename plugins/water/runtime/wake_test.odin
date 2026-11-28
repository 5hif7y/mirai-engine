package water

import "core:mem"
import "core:testing"
import "mirai:core"
import phys "plugins:physics/runtime"

@(test)
a_body_moving_across_the_surface_leaves_a_wake_and_a_still_or_sunk_one_does_not :: proc(t:^testing.T) {
    // A boat of a cubic metre half in the water, going 2 m/s along x.
    boat:=phys.Fluid_Body{entity=core.Entity(3),center={5,0.1,-2},velocity={2,0.4,0},volume=0.5,whole=1,surface=0,reach=0.9}
    birth,ok:=wake_of(boat)
    if !testing.expect(t,ok) {return}
    testing.expect(t,birth.channel==core.birth_channel(CHANNEL_WAKES) && birth.by==boat.entity,"to the channel of the wakes, by its body")
    testing.expect(t,birth.position=={5,0,-2},"on the surface under the body")
    testing.expect(t,birth.velocity=={2,0,0},"what it moves across the surface")
    testing.expect(t,birth.values.x>0 && birth.values.x<=WAKE_DEPTH_MOST && birth.values.y>0 && birth.values.y<=1,"it sinks the surface and leaves foam")

    Case :: struct {name:string,body:phys.Fluid_Body}
    still,rising,sunk,dry:=boat,boat,boat,boat
    still.velocity={0.1,0,0.1}
    rising.velocity={0,3,0}
    sunk.center.y=-3
    dry.volume=0
    for c in ([]Case{{"a still body",still},{"one that only rises",rising},{"one deep under the surface",sunk},{"one out of the water",dry}}) {
        _,woke:=wake_of(c.body)
        testing.expectf(t,!woke,"%s leaves no wake",c.name)
    }

    // Faster, deeper and foamier up to WAKE_FULL; a bigger body sweeps wider; nearer the surface, stronger.
    fast:=boat
    fast.velocity={6,0,0}
    full,_:=wake_of(fast)
    testing.expect(t,full.values.x>birth.values.x && full.values.y>birth.values.y,"faster, deeper and foamier")
    faster:=fast
    faster.velocity={60,0,0}
    capped,_:=wake_of(faster)
    testing.expect(t,capped.values==full.values,"past WAKE_FULL no more")
    ship:=boat
    ship.whole,ship.volume=40,20
    wide,_:=wake_of(ship)
    testing.expect(t,wide.size>birth.size && wide.size<=WAKE_RADIUS.y,"a bigger body sweeps wider")
    low:=boat
    low.center.y=-0.6
    weak,_:=wake_of(low)
    testing.expect(t,weak.values.y<birth.values.y,"a body further from the surface leaves less")
}

@(test)
the_step_pushes_a_wake_a_tick_for_each_body_moving_across_the_water_without_allocating :: proc(t:^testing.T) {
    boat:=phys.Fluid_Body{entity=core.Entity(3),center={0,0,0},velocity={2,0,0},volume=0.5,whole=1,surface=0,reach=0.9}
    buoy:=boat
    buoy.entity,buoy.velocity=core.Entity(4),{}
    wet:Water_Wet
    births:core.Births
    defer core.value_free(&births,type_info_of(core.Births))
    // The first birth reserves the log once.
    bodies_step(&wet,{boat,buoy},{},&births,1.0/60)
    context.allocator=mem.panic_allocator()
    for _ in 0..<9 {bodies_step(&wet,{boat,buoy},{},&births,1.0/60)}
    wakes:=0
    for birth in births.log.items {
        if birth.channel!=core.birth_channel(CHANNEL_WAKES) {continue}
        wakes+=1
        testing.expect(t,birth.by==boat.entity,"only the body that moves")
    }
    testing.expect_value(t,wakes,10)
}
