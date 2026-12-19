package metalfx

import "core:log"
import "core:os"
import render "mirai:engine/render"
import "mirai:host"
import "mirai:std/base"

// Apple's MetalFX temporal scaler as a technique of antialiasing
// (Graphics_Settings.antialiasing), a service of macOS: while the setting
// names it, the views of the window are drawn with a pipeline whose one pass,
// in place of the Resolve stage, hands the image, depth, motion and blended
// coverage of the view to the scaler of the system, which reconstructs it at
// the size it is shown at from the frames before, as the TAA does. Elsewhere,
// and where the device has no temporal scaler, it offers nothing and the views
// keep the TAA. MIRAI_METALFX=0 stops the offer, to compare on one machine.

METALFX_NAME :: "metalfx"
METALFX_LABEL :: "MetalFX"

// The scalers of a view the frames in flight may still read: one made for
// another size is released this many frames after the last that used it.
METALFX_RETIRED :: 3

@(storage,life="host")
Metalfx_Runtime :: struct {
    checked,supported:bool, // the device was asked whether it has a temporal scaler
    device:rawptr,          // the native device of the renderer (MTLDevice)
    scaler:Metalfx_Scaler,
    retired:[METALFX_RETIRED]Metalfx_Scaler, // made for an earlier size, released in turn
    problem:[128]u8,        // why the scaler could not be made
}

// A scaler of the system and the sizes it was made for.
Metalfx_Scaler :: struct {
    handle:rawptr,          // the MTLFXTemporalScaler; nil: none
    input,output:[2]u32,    // of its input textures, as allocated, and of its output
    content_min:f32,        // of the input, the least share it takes drawn (dynamic resolution)
    reactive:bool,          // it takes the blended coverage as its reactive mask
}

// Offers MetalFX in each frame the device has its temporal scaler, and while
// the graphics settings name it draws the views of the window with its pipeline.
@(step="render",loops="game editor",after="render_sync")
metalfx_render :: proc(state:^Metalfx_Runtime,graphics:render.Graphics_Settings,app:^host.App) {
    if app.renderer==nil {return}
    if !state.checked {
        state.checked=true
        state.device=render.renderer_native_device(app.renderer)
        state.supported=!metalfx_switched_off() && metalfx_supported(state.device)
    }
    if !state.supported {return}
    render.antialiasing_offer(app.renderer,METALFX_NAME,METALFX_LABEL)
    technique:=graphics.antialiasing
    if base.text_get(technique[:])!=METALFX_NAME {return}
    handle,_:=render.pipeline(app.renderer,metalfx_pipeline(state))
    if handle!=0 {render.pipeline_main(app.renderer,handle)}
}

@(step="release")
metalfx_release :: proc(state:^Metalfx_Runtime) {
    if state==nil {return}
    metalfx_scaler_release(&state.scaler)
    for &old in state.retired {metalfx_scaler_release(&old)}
}

Use :: render.Render_Use

// The standard Full pipeline with the scaler in place of the Resolve stage.
metalfx_pipeline :: proc(state:^Metalfx_Runtime) -> render.Render_Pipeline_Desc {
    @(static,rodata) uses:=[?]Use{{.Display,.Read,false},{.Depth,.Read,false},{.Motion,.Read,false},{.Reactive,.Read,false},{.Taa,.Write,false}}
    passes:=make([dynamic]render.Render_Pass_Desc,context.temp_allocator)
    for pass in render.standard_pipeline_passes(.Full) {
        if pass.stage!=.Resolve {append(&passes,pass);continue}
        append(&passes,render.Render_Pass_Desc{stage=.Custom,name="metalfx temporal",uses=uses[:],record=metalfx_record,user=state})
    }
    return {passes=passes[:],jitter=.Upscale}
}

// What the scaler of a frame takes: its sizes and where its inputs and output
// are, as the pass knows them.
Metalfx_Frame :: struct {
    input,content,output:[2]u32, // the input textures as allocated, what of them the frame drew, the output
    content_min:f32,             // the least share of the input a frame of this view draws
    motion_scale:[2]f32,         // takes the motion of the G-buffer, an offset in UV of what is drawn, to pixels of it
    jitter:[2]f32,               // the offset of the projection in pixels, x right and y down, as the scaler takes it
    reset:bool,                  // the history holds nothing of this view
}

// The frame of a pass: the scaler reads the motion of the G-buffer, an offset
// in UV of what is drawn toward where the pixel was, as pixels of it, and the
// jitter as the pass has it.
metalfx_frame :: proc(s:^render.Pass) -> Metalfx_Frame {
    input:=[2]u32{max(s.target_width,s.width),max(s.target_height,s.height)}
    content:=[2]u32{s.width,s.height}
    return {
        input=input,content=content,output={s.output_width,s.output_height},
        content_min=s.target_scale_min if s.target_scale_min>0 else 1,
        motion_scale={f32(content.x),f32(content.y)},
        jitter={s.jitter.x,s.jitter.y},
        reset=!s.history,
    }
}

// Whether a scaler made for one frame serves another: the same input and
// output, and a least share of the input it takes no greater.
metalfx_fits :: proc "contextless" (scaler:Metalfx_Scaler,frame:Metalfx_Frame) -> bool {
    return scaler.handle!=nil && scaler.input==frame.input && scaler.output==frame.output && scaler.content_min<=frame.content_min
}

// The input content scales a scaler is made for, as MetalFX counts them, output
// over input drawn: the least when the frame draws all its input, the most
// when it draws the least share of it; false when the system takes no such
// scale (between supported_min and supported_max, 0 where the system does not say).
metalfx_content_scales :: proc "contextless" (frame:Metalfx_Frame,supported_min,supported_max:f32) -> (least,most:f32,ok:bool) {
    if frame.input.x==0 || frame.input.y==0 || frame.output.x==0 || frame.output.y==0 {return}
    least=min(f32(frame.output.x)/f32(frame.input.x),f32(frame.output.y)/f32(frame.input.y))
    most=max(f32(frame.output.x)/f32(frame.input.x),f32(frame.output.y)/f32(frame.input.y))/clamp(frame.content_min,0.01,1)
    if least<1-1e-3 {return}
    least=max(least,1)
    if supported_min>0 {least=max(least,supported_min)}
    if supported_max>0 {
        if least>supported_max+1e-3 {return}
        most=min(most,supported_max)
    }
    return least,max(most,least),true
}

@(private)
metalfx_record :: proc(s:^render.Pass,user:rawptr) {
    state:=cast(^Metalfx_Runtime)user
    frame:=metalfx_frame(s)
    // Each frame the retired scalers age by one, and the oldest goes.
    metalfx_scaler_release(&state.retired[METALFX_RETIRED-1])
    copy(state.retired[1:],state.retired[:METALFX_RETIRED-1])
    state.retired[0]={}
    if !metalfx_fits(state.scaler,frame) {
        state.retired[0],state.scaler=state.scaler,{}
        made,problem:=metalfx_scaler_make(state.device,frame)
        if made.handle==nil {
            // The views keep the TAA from the next frame on, and the log says why.
            base.text_set(state.problem[:],problem)
            log.errorf("metalfx: %s",problem)
            state.supported=false
            return
        }
        state.scaler=made
    }
    color,depth,motion:=render.pass_native_texture(s,.Display),render.pass_native_texture(s,.Depth),render.pass_native_texture(s,.Motion)
    reactive:=render.pass_native_texture(s,.Reactive) if state.scaler.reactive else nil
    output:=render.pass_native_texture(s,.Taa)
    if color==nil || depth==nil || motion==nil || output==nil {return}
    command:=render.pass_native(s)
    if command==nil {return}
    metalfx_encode(state.scaler,frame,command,{color,depth,motion,reactive,output})
}

// The native textures a frame of the scaler reads and writes.
Metalfx_Textures :: struct {color,depth,motion,reactive,output:rawptr}

// MIRAI_METALFX=0: the plugin offers nothing.
@(private)
metalfx_switched_off :: proc() -> bool {return os.get_env("MIRAI_METALFX",context.temp_allocator)=="0"}

@(private)
metalfx_scaler_release :: proc(scaler:^Metalfx_Scaler) {
    if scaler.handle!=nil {metalfx_native_release(scaler.handle)}
    scaler^={}
}
