package lens

import "core:math"
import "core:testing"
import "mirai:core"
import camera "mirai:engine/camera"
import input "mirai:engine/input"
import render "mirai:engine/render"
import volume "mirai:engine/volume"

@(private)
@(test_world)
Fixture :: struct {
    using world:Test_World,
    cameras:core.Table(render.Camera),
    zones:core.Table(Lens_Volume),
    places:core.Table(volume.Volume),
    worlds:core.Table(core.World_Transform),
    view_volumes:core.Table(render.View_Volume),
}

@(private="file")
look :: proc(f:^Fixture,view:core.View) -> View_Lens {
    return view_lens(core.read(&f.zones),core.read(&f.view_volumes),core.read(&f.cameras),{volumes=core.read(&f.places),worlds=core.read(&f.worlds)},view)
}

// Half way into the border of a volume that replaces, its numbers are half
// blended and its switches not yet taken; one that adds adds its effects.
@(test)
a_volume_blends_its_numbers_and_takes_its_switches_past_half :: proc(t:^testing.T) {
    value:=LENS_VOLUME_DEFAULT
    by:=Lens_Volume{lens={depth_of_field=true,focus=2,sensor=0.024,bloom=0.1,vignette=1}}
    lens_mix(&value,by,0.4,false)
    testing.expect_value(t,value.lens.focus,f32(10+(2-10)*0.4))
    testing.expect_value(t,value.lens.vignette,f32(0.4))
    testing.expect(t,!value.lens.depth_of_field)
    lens_mix(&value,by,1,false)
    testing.expect_value(t,value.lens,by.lens)
    lens_mix(&value,Lens_Volume{lens={bloom=0.02,motion_blur=true}},1,true)
    testing.expect(t,math.abs(value.lens.bloom-0.12)<1e-6 && value.lens.motion_blur && value.lens.depth_of_field)
    testing.expect_value(t,value.lens.focus,f32(2))
}

// A 70 mm lens (20 degrees on full frame) at f/2 focused at 5 m blurs what is
// infinitely far by a circle of about 9.8 pixels in an image 1000 tall; at f/4
// by half, and a wider lens by less.
@(test)
the_circle_of_confusion_follows_the_aperture_and_the_focal_length :: proc(t:^testing.T) {
    radius:=coc_infinity(20,0.024,2,5,1000)
    testing.expectf(t,math.abs(radius-9.78)<0.01,"radius %v",radius)
    testing.expect(t,math.abs(coc_infinity(20,0.024,4,5,1000)-radius/2)<1e-4)
    testing.expect(t,coc_infinity(60,0.024,2,5,1000)<radius/5)
    testing.expect_value(t,coc_infinity(0,0.024,2,5,1000),f32(0))
}

// A view takes the Lens_Volume where it is and the aperture and shutter of the
// View_Volume there; through a camera with its own, those.
@(test)
a_camera_with_its_own_lens_and_look_takes_them :: proc(t:^testing.T) {
    f:Fixture
    if !test_world_init(t,&f) {return}
    defer test_world_destroy(&f)
    zone:=core.create(&f.entities)
    core.add(&f.zones,zone,Lens_Volume{lens={bloom=0.04,focus=10,sensor=0.024}})
    view_volume:=render.VIEW_VOLUME_DEFAULT
    view_volume.exposure.aperture,view_volume.exposure.shutter=2.8,1.0/60
    core.add(&f.view_volumes,zone,view_volume)
    core.add(&f.worlds,zone,core.World_Transform{transform={rotation=1,scale=1}})
    cam:=core.create(&f.entities)
    core.add(&f.worlds,cam,core.World_Transform{transform={rotation=1,scale=1}})
    test_world_settle(&f)
    free:=look(&f,core.View{position={0,1,0},camera=core.NONE})
    testing.expect(t,free.used)
    testing.expect_value(t,free.lens.bloom,f32(0.04))
    // Blended over the default by a weight of 1.
    testing.expect(t,math.abs(free.aperture-2.8)<1e-5 && math.abs(free.shutter-1.0/60)<1e-6)
    core.add(&f.cameras,cam,render.CAMERA_DEFAULT)
    core.add(&f.zones,cam,Lens_Volume{lens={depth_of_field=true,focus=3,sensor=0.024}})
    view_volume.exposure.aperture=1.4
    core.add(&f.view_volumes,cam,view_volume)
    test_world_settle(&f)
    through:=look(&f,core.View{camera=cam,look=cam})
    testing.expect(t,through.used && through.lens.depth_of_field && through.lens.bloom==0)
    testing.expect(t,math.abs(through.aperture-1.4)<1e-5)
    testing.expect_value(t,look(&f,core.View{position={0,1,0}}).lens.bloom,f32(0.04))
    // A lens with every effect off draws nothing.
    plain:=core.create(&f.entities)
    core.add(&f.cameras,plain,render.CAMERA_DEFAULT)
    core.add(&f.zones,plain,LENS_VOLUME_DEFAULT)
    test_world_settle(&f)
    testing.expect(t,!look(&f,core.View{camera=plain,look=plain}).used)
}

@(test)
lens_nodes_declare_the_effects_of_the_active_views :: proc(t:^testing.T) {
    cases:=[?]struct {
        main,local:View_Lens,
        focus,motion,bloom,post:bool,
    }{
        {},
        {main={used=true,lens={bloom=0.18},shutter=0.01},bloom=true,post=true},
        {main={used=true,lens={motion_blur=true,vignette=1}},post=true},
        {main={used=true,lens={motion_blur=true,bloom=0.1},shutter=-1},bloom=true,post=true},
        {main={used=true,lens={motion_blur=true},shutter=0.01},motion=true,post=true},
        {main={used=true,lens={depth_of_field=true}},focus=true},
        {main={used=true,lens={bloom=0.1}},
         local={used=true,lens={motion_blur=true,depth_of_field=true},shutter=0.01},
         focus=true,motion=true,bloom=true,post=true},
    }
    for c in cases {
        r:=new(render.Renderer)
        defer free(r)
        state:Lens_Gpu
        state.views[0],state.views[1]=c.main,c.local
        if !testing.expect(t,lens_node(r,&state)) {return}
        testing.expect_value(t,.Blended in r.node_stages,c.focus)
        testing.expect_value(t,.Post in r.node_stages,c.post)
        testing.expect_value(t,.Motion in r.node_uses,c.motion)
        testing.expect_value(t,.Opaque_Depth in r.node_uses,c.focus || c.motion)
        testing.expect_value(t,.Image_Next in r.node_uses,c.post)
        testing.expect_value(t,render.resource_declare(r,BLURRED) in r.node_uses,c.bloom)
    }
}

@(test)
leaving_split_screen_releases_the_other_cameras_lens :: proc(t:^testing.T) {
    f:Fixture
    if !test_world_init(t,&f) {return}
    defer test_world_destroy(&f)
    cam:=core.create(&f.entities)
    core.add(&f.cameras,cam,render.CAMERA_DEFAULT)
    core.add(&f.zones,cam,Lens_Volume{lens={motion_blur=true}})
    core.add(&f.view_volumes,cam,render.View_Volume{exposure={shutter=0.01}})
    test_world_settle(&f)
    locals:camera.Local_Views
    locals.items[1]={slot=2,camera=cam,look=cam}
    seats:=input.Seats{local_count=1}
    state:Lens_Gpu
    state.views[2]=look(&f,locals.items[1])
    testing.expect(t,state.views[2].used)
    r:=new(render.Renderer)
    defer free(r)
    lens_render(&state,core.read(&f.cameras),core.read(&f.zones),core.read(&f.places),
                core.read(&f.worlds),nil,nil,nil,core.read(&f.view_volumes),{camera=core.NONE},core.ref(&locals),core.ref(&seats),r)
    testing.expect(t,!state.views[2].used && r.node_count==0)
}
