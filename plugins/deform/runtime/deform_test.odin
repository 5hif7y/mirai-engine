package deform

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:path/filepath"
import "core:testing"
import "mirai:core"
import erender "mirai:engine/render"
import "mirai:host"
import gpu "mirai:render"
import "mirai:rhi"
import "mirai:rhi/shared_device"
import "mirai:std/base"
import mm "mirai:std/math"

@(private="file")
ROOT :: #directory+"/../../.."

@(private)
@(test_world)
Deform_Test_World :: struct {
    using world:Test_World,
    deforms:core.Table(Deform),
    meshes:core.Table(erender.Mesh_Renderer),
    worlds:core.Table(core.World_Transform),
    parents:core.Table(core.Parent),
    hidden:core.Table(erender.Hidden),
}

// Proving test for composable Deform_Stack: a skinned mesh ALSO deformed by
// the deform plugin on the same entity in the same frame shares ONE Pose_Slot,
// runs skin.comp then deform.comp in-place, and writes the combined vertices,
// cluster bounds, and previous-frame motion without double-deforming.
@(test)
skinned_mesh_composes_with_deform_on_one_pose_slot_in_same_frame :: proc(t:^testing.T) {
    defer free_all(context.temp_allocator)
    root,_:=filepath.clean(ROOT,context.temp_allocator)
    loaded,problem:=gpu.shader_assets_load(fmt.tprintf("%s/.mirai/test-shaders/deform",root))
    if !testing.expect(t,problem=="",problem) {return}
    device:=shared_device.take_or_skip(t)
    if device==nil {
        gpu.shader_assets_destroy(&loaded)
        return
    }
    renderer:=new(gpu.Renderer);defer free(renderer)
    settings:=gpu.DEFAULT_SETTINGS
    settings.taa,settings.gi_enabled=false,false
    if !testing.expect(t,gpu.renderer_init(renderer,{device=device,width=64,height=48,settings=settings,shaders=&loaded}),renderer.error) {return}
    defer gpu.renderer_destroy(renderer)
    assets:host.Assets
    folder:=base.test_folder(t,"deform-skin-compose")
    if folder=="" || !testing.expect(t,host.assets_init(&assets,{root=folder,renderer=renderer})) {return}
    defer host.assets_destroy(&assets)
    app:=host.App{allocator=context.allocator,renderer=renderer,assets=&assets,device=device}
    gpu.scene_world(renderer,1)

    w:Deform_Test_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    state:Deform_Gpu
    poses:erender.Posed_Meshes
    defer erender.posed_meshes_free(&poses)
    defer deform_release(&state,renderer,&poses)

    e:=core.create(&w.entities)
    core.add(&w.meshes,e,erender.Mesh_Renderer{shape=.Cube,shadows=true})
    core.add(&w.worlds,e,core.World_Transform{transform=mm.TRANSFORM_IDENTITY,previous=mm.TRANSFORM_IDENTITY})
    // Wave deformer along +Y with amplitude 0.25m, pin=0, phase=0.25 (sin(pi/2) = 1 at x=0, z=0).
    wave:=Deform{
        kind=.Wave,
        axis={1,0,0},
        direction={0,1,0},
        amplitude=0.25,
        wavelength=100, // very long wavelength so sin(2*pi*(waves - 0.25)) ~= -1 uniformly
        speed=0,
        offset=0.75,    // -0.75 turns => sin(-1.5*pi) = +1.0!
        pin=0,
    }
    core.add(&w.deforms,e,wave)
    test_world_settle(&w)

    cube:=host.assets_shape(&assets,.Cube)
    source:=cube.handle
    mesh_count_before:=len(renderer.scene.meshes)
    infs:=make([]erender.Skin_Influence,cube.vertex_count,context.temp_allocator)
    for &inf in infs {inf.joints[0]=0;inf.weights[0]=255}

    // Acquire skin first, then deform_render acquires deform on the SAME entity & Pose_Slot!
    skin_pose,skin_ok:=erender.posed_acquire_skin(&poses,renderer,e,source,infs,1)
    if !testing.expect(t,skin_ok && skin_pose!=0) {return}
    defer erender.posed_release_skin(&poses,renderer,e,skin_pose)

    // Bone 0 lifts the cube +2.0m along Y.
    lift:=gpu.Mat4(1)
    lift[1,3]=2.0
    testing.expect(t,erender.skin_update(renderer,skin_pose,{lift},true))

    id:=core.World_Id{index=1}
    deform_render(&state,core.read(&w.deforms),core.read(&w.meshes),core.read(&w.worlds),core.read(&w.parents),core.read(&w.hidden),&app,{},core.FRAME_TIME_DEFAULT,id,&poses)
    if !testing.expect(t,state.shaped[0].valid && state.shaped[0].pose==skin_pose,"deform and skin share one Pose_Slot") {return}
    testing.expect_value(t,len(renderer.scene.meshes),mesh_count_before)

    camera:=gpu.Camera{position={0,3,5},forward=linalg.normalize([3]f32{0,-0.4,-1}),up={0,1,0},fov_y=60,near=0.05,far=100,exposure=gpu.UNIT_EXPOSURE}
    testing.expect(t,gpu.scene_update(renderer,0,{{object_id=u64(e),mesh=source,pose=skin_pose,transform=gpu.Mat4(1),tint={1,1,1}}},true),renderer.error)
    if !testing.expect(t,gpu.renderer_frame(renderer,{camera=camera}),renderer.error) {return}
    rhi.device_wait_idle(device)

    // Read back final posed vertices: each vertex should be lifted by skin (+2.0 Y)
    // AND displaced by wave (+amplitude * (sin(-1.5*pi) + 0.3*sin(-2.4*pi)) along Y)!
    slot:=renderer.scene.poses[base.handle_index(base.Handle(skin_pose))]
    actual:=make([]gpu.Gpu_Posed_Vertex,slot.vertices_posed,context.temp_allocator)
    if !testing.expect(t,rhi.buffer_read_slice(device,renderer.scene.vertex_buffer,u64(slot.posed_word)*4,actual)) {return}
    // Rest cube vertices live in y in [-0.5, 0.5]. After skin (+2.0) -> [1.5, 2.5].
    // Wave offset at wavelength=100, phase=0.75: sin(-1.5*pi) = +1.0, 0.3*sin(-1.6*0.75*2*pi) = 0.3*sin(-2.4*pi) = -0.3*sin(0.4*pi) ~= -0.2853.
    // Combined wave ~= +0.7147 * 0.25 ~= +0.1787m along +Y!
    expected_wave:=wave.amplitude*(math.sin(f32(-1.5*math.PI))+0.3*math.sin(f32(-2.4*math.PI)))
    min_y,max_y:=f32(1e9),f32(-1e9)
    for v in actual {
        min_y=min(min_y,v.position.y)
        max_y=max(max_y,v.position.y)
    }
    testing.expectf(t,abs(min_y-(-0.5+2.0+expected_wave))<0.05,"min_y=%.4f expected %.4f (skin +2.0 + wave %+.4f)",min_y,-0.5+2.0+expected_wave,expected_wave)
    testing.expectf(t,abs(max_y-(0.5+2.0+expected_wave))<0.05,"max_y=%.4f expected %.4f (skin +2.0 + wave %+.4f)",max_y,0.5+2.0+expected_wave,expected_wave)

    // Frame 2: bone moves to +3.0m while deform params stay unchanged -> deform STILL re-runs
    // because skin dirtied the Pose_Slot, and does NOT double-deform!
    lift[1,3]=3.0
    testing.expect(t,erender.skin_update(renderer,skin_pose,{lift},false))
    deform_render(&state,core.read(&w.deforms),core.read(&w.meshes),core.read(&w.worlds),core.read(&w.parents),core.read(&w.hidden),&app,{},core.FRAME_TIME_DEFAULT,id,&poses)
    if !testing.expect(t,gpu.renderer_frame(renderer,{camera=camera}),renderer.error) {return}
    rhi.device_wait_idle(device)
    if !testing.expect(t,rhi.buffer_read_slice(device,renderer.scene.vertex_buffer,u64(slot.posed_word)*4,actual)) {return}
    min_y,max_y=1e9,-1e9
    for v in actual {min_y=min(min_y,v.position.y);max_y=max(max_y,v.position.y)}
    testing.expectf(t,abs(min_y-(-0.5+3.0+expected_wave))<0.05,"frame 2 min_y=%.4f expected %.4f",min_y,-0.5+3.0+expected_wave)
    testing.expectf(t,abs(max_y-(0.5+3.0+expected_wave))<0.05,"frame 2 max_y=%.4f expected %.4f",max_y,0.5+3.0+expected_wave)

    // Verify pose_bounds.comp cluster box encloses the combined skinned+deformed vertices.
    bounds:[gpu.POSED_BOUNDS_WORDS]u32
    testing.expect(t,rhi.buffer_read_slice(device,renderer.scene.vertex_buffer,u64(slot.bounds_word)*4,bounds[:]))
    testing.expect(t,bounds[3]&1!=0,"pose_bounds.comp populated cluster AABB after skin + deform")
    box_lo:=transmute([3]f32)[3]u32{bounds[0],bounds[1],bounds[2]}
    box_hi:=transmute([3]f32)[3]u32{bounds[4],bounds[5],bounds[6]}
    testing.expectf(t,box_lo.y<=min_y+1e-4 && box_hi.y>=max_y-1e-4,"cluster bounds y=[%.3f, %.3f] enclose [%.3f, %.3f]",box_lo.y,box_hi.y,min_y,max_y)
    testing.expectf(t,rhi.device_validation_errors(device)==0,"validation: %s",rhi.device_validation_message(device))
}
