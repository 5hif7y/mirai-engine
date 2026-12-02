#+build darwin
package rhi_tests

import "core:sync"
import "core:testing"
import "core:thread"
import "mirai:rhi"
import "mirai:rhi/shared_device"

@(test)
rhi_metal_shader_functions_share_ownership_and_release_after_failed_pipeline :: proc(t:^testing.T) {
    shared_device.hold(t)
    device,error:=rhi.device_create({on_message = rhi.message_print, app_name="shader cache test",validation=true})
    testing.expect(t,device!=nil,error);if device==nil {return}
    defer rhi.device_destroy(device)
    before:=rhi.device_stats(device)
    desc:=rhi.Graphics_Pipeline_Desc{vertex=rhi.test_shader("triangle.vert"),fragment=rhi.test_shader("triangle.frag"),color_formats={0=.RGBA8_Unorm},color_count=1}
    first:=rhi.pipeline_create_graphics(device,desc)
    testing.expect(t,first!=0,rhi.device_error(device));if first==0 {return}
    desc.color_formats[0]=.RGBA16_Float
    second:=rhi.pipeline_create_graphics(device,desc)
    testing.expect(t,second!=0,rhi.device_error(device));if second==0 {return}
    testing.expect_value(t,device.shaders.count,2)
    for c in 0..<device.shaders.chunk_count {chunk:=device.shaders.chunks[c]; for shader,i in chunk.items {if chunk.alive[i] {testing.expect_value(t,shader.users,u32(2))}}}
    bad:=rhi.test_shader("triangle.frag")^;bad.msl_entry="missing_entry"
    desc.fragment=&bad
    testing.expect_value(t,rhi.pipeline_create_graphics(device,desc),rhi.Pipeline(0))
    testing.expect_value(t,device.shaders.count,2)
    for c in 0..<device.shaders.chunk_count {chunk:=device.shaders.chunks[c]; for shader,i in chunk.items {if chunk.alive[i] {testing.expect_value(t,shader.users,u32(2))}}}
    // Identical source in another generation shares both functions. The cache
    // owns its identity: caller buffers can change and be freed immediately.
    vertex,fragment:=rhi.test_shader("triangle.vert")^,rhi.test_shader("triangle.frag")^
    vertex_bytes:=make([]u8,len(vertex.msl)+32);fragment_bytes:=make([]u8,len(fragment.msl)+32)
    vertex_length:=copy(vertex_bytes,vertex.msl);fragment_length:=copy(fragment_bytes,fragment.msl)
    vertex.msl=string(vertex_bytes[:vertex_length]);fragment.msl=string(fragment_bytes[:fragment_length])
    desc.vertex=&vertex;desc.fragment=&fragment
    candidate:=rhi.pipeline_create_graphics(device,desc)
    testing.expect(t,candidate!=0,rhi.device_error(device));if candidate==0 {return}
    testing.expect_value(t,device.shaders.count,2)
    vertex_length+=copy(vertex_bytes[vertex_length:],"\n// changed source\n")
    fragment_length+=copy(fragment_bytes[fragment_length:],"\n// changed source\n")
    vertex.msl=string(vertex_bytes[:vertex_length]);fragment.msl=string(fragment_bytes[:fragment_length])
    changed:=rhi.pipeline_create_graphics(device,desc)
    delete(vertex_bytes);delete(fragment_bytes)
    testing.expect(t,changed!=0,rhi.device_error(device));if changed==0 {return}
    testing.expect_value(t,device.shaders.count,4)
    rhi.pipeline_destroy(device,first);rhi.pipeline_destroy(device,second)
    testing.expect_value(t,device.shaders.count,4)
    rhi.pipeline_destroy(device,candidate)
    testing.expect_value(t,device.shaders.count,2)
    rhi.pipeline_destroy(device,changed)
    testing.expect_value(t,device.shaders.count,0)
    after:=rhi.device_stats(device)
    testing.expect_value(t,after.pipelines_made-before.pipelines_made,4)
    testing.expect(t,after.pipeline_ns>before.pipeline_ns && after.pipeline_longest_ns>0)
    testing.expect_value(t,after.pipeline_store,rhi.Pipeline_Store_State.None)
    testing.expect_value(t,rhi.device_validation_errors(device),0)
}

// Pipelines made on several threads at the same time from the same code
// compile it once: each shader has one entry, used by every pipeline.
@(test)
rhi_metal_shader_compiles_once_for_pipelines_made_at_the_same_time :: proc(t:^testing.T) {
    shared_device.hold(t)
    device,error:=rhi.device_create({on_message = rhi.message_print, app_name="shader dedup test",validation=true})
    testing.expect(t,device!=nil,error);if device==nil {return}
    defer rhi.device_destroy(device)
    THREADS :: 8
    Maker :: struct {device:^rhi.Device,start:^sync.Barrier,format:rhi.Format,pipeline:rhi.Pipeline}
    start:sync.Barrier
    sync.barrier_init(&start,THREADS)
    formats:=[THREADS]rhi.Format{.RGBA8_Unorm,.RGBA16_Float,.BGRA8_Unorm,.RGBA32_Float,.RG16_Float,.R32_Float,.RGBA8_Srgb,.R16_Float}
    makers:[THREADS]Maker
    threads:[THREADS]^thread.Thread
    for &maker,i in makers {
        maker={device=device,start=&start,format=formats[i]}
        threads[i]=thread.create_and_start_with_poly_data(&maker,proc(m:^Maker) {
            sync.barrier_wait(m.start)
            m.pipeline=rhi.pipeline_create_graphics(m.device,{vertex=rhi.test_shader("triangle.vert"),fragment=rhi.test_shader("triangle.frag"),color_formats={0=m.format},color_count=1})
        })
    }
    for worker in threads {thread.join(worker);thread.destroy(worker)}
    for maker in makers {testing.expect(t,maker.pipeline!=0,rhi.device_error(device))}
    testing.expect_value(t,device.shaders.count,2)
    for c in 0..<device.shaders.chunk_count {chunk:=device.shaders.chunks[c]; for shader,i in chunk.items {if chunk.alive[i] {testing.expect_value(t,shader.users,u32(THREADS))}}}
    for maker in makers {if maker.pipeline!=0 {rhi.pipeline_destroy(device,maker.pipeline)}}
    testing.expect_value(t,device.shaders.count,0)
    testing.expect_value(t,rhi.device_validation_errors(device),0)
}
