package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "mirai:cook/workspace"
import "mirai:editor/api"
import "mirai:project"
import "mirai:std/serial"
import "mirai:std/subprocess"

MEASURE_SETTLE_CHUNK :: 10 // frames between looks at pending work

// The jobs for which a view still draws stand-ins, reported by engine.status.
Measure_Pending :: struct {programs,pipelines,assets:int}

// A measurement needs the compiled stages even when the editor can open without them.
measure_build_editor :: proc(root,folder:string,mode:Build_Mode) -> int {
    code,_,shaders_failed:=build_project(root,.Editor,{folder},mode)
    return code!=0?code:shaders_failed?1:0
}

// An editor that mirai bench or mirai render opens headless to measure, and
// closes. tool and label name it in messages.
Headless_Editor :: struct {
    port:int,
    process:subprocess.Process,
    project:string,
    tool,label:string,
    rendered:[2]int, // what its view draws the scene at, as headless_fit read it back
    scale_refused:bool, // it exited at once, too old for --render-scale: it measures nothing at that scale
}

// The exit code of an editor that does not understand its arguments (editor.EDITOR_USAGE).
HEADLESS_EDITOR_USAGE :: 2

// The arguments of a headless editor of project of size with its API on port.
// scale: the percent of the lines its views span they draw the scene at,
// whatever the settings of the machine say, in memory alone; 100 is Native
// (--native-resolution), 0 what the settings say. An editor older than
// --native-resolution draws at its default, Native, and refuses it
// (headless_open).
headless_command :: proc(editor,project,checkout:string,port:int,size:[2]int,scale:int) -> [dynamic]string {
    command:=make([dynamic]string,context.temp_allocator)
    // Otherwise the caller's MIRAI_ROOT overrides the checkout of the editor.
    append(&command,editor,"--project",project,"--engine",checkout,"--headless")
    append(&command,"--api-port",fmt.tprintf("%d",port),"--width",fmt.tprintf("%d",size.x),
           "--height",fmt.tprintf("%d",size.y))
    switch {
    case scale>=100: append(&command,"--native-resolution")
    case scale>0:    append(&command,"--render-scale",fmt.tprintf("%d",scale))
    }
    return command
}

// Opens the editor of a project in a window of size with its API on the first free port
// from port, which moves past it, and waits for the API. It holds the GPU turn
// given (charged charge), or takes one. On failure the editor may still run:
// headless_close ends it.
headless_open :: proc(e:^Headless_Editor,tool,label,editor,project,checkout,log:string,size:[2]int,port:^int,given:^workspace.Lock=nil,charge:=i64(0),scale:=100) -> bool {
    for session_answers(port^) {port^+=1}
    turn:workspace.Lock
    charge:=charge
    if given!=nil {
        turn,given^=given^,{}
    } else {
        turned:bool
        turn,charge,turned=gpu_turn(checkout,project,fmt.tprintf("%s, %s in %s",tool,label,project))
        if !turned {return false}
    }
    defer workspace.lock_release(&turn)
    command:=headless_command(editor,project,checkout,port^,size,scale)
    append(&command,..gpu_turn_args(&turn))
    process,error:=detached_logged(command[:],log,checkout,gpu_turn_inherit(&turn))
    if error!=nil {fmt.eprintfln("mirai %s: could not open %s: %v",tool,editor,error);return false}
    gpu_turn_hand_over(&turn,process,fmt.tprintf("the editor of mirai %s, %s in %s",tool,label,project),charge)
    e^={port=port^,process=process,project=project,tool=tool,label=label}
    port^+=1
    fmt.eprintfln("mirai %s: %s in a window of %dx%d (pid %d)",tool,label,size.x,size.y,process.pid)
    start:=time.tick_now()
    for !session_answers(e.port) {
        if state,_:=subprocess.wait(&process,0);state.exited {
            // Its turn ended with it: the next open takes one.
            if scale>=100 && state.exit_code==HEADLESS_EDITOR_USAGE {
                fmt.eprintfln("mirai %s: the editor of %s is older than --native-resolution: it opens again at its default resolution",tool,label)
                return headless_open(e,tool,label,editor,project,checkout,log,size,port,nil,charge,0)
            }
            if scale>0 && state.exit_code==HEADLESS_EDITOR_USAGE {
                fmt.eprintfln("mirai %s: the editor of %s is older than --render-scale: it does not measure at %d %%",tool,label,scale)
                e.scale_refused=true
                return false
            }
            fmt.eprintfln("mirai %s: the editor of %s exited before opening the API (exit code %d); see %s",tool,label,state.exit_code,log)
            return false
        }
        if time.duration_seconds(time.tick_since(start))>300 {fmt.eprintfln("mirai %s: the API of %s did not answer in 300 s; see %s",tool,label,log);return false}
        time.sleep(250*time.Millisecond)
    }
    return true
}

// Opens the editor as headless_open does so that its view renders size, or
// at a scale under 100 spans it and renders that share of it: at a window
// larger by what the panels and the bars took the last time (view_border_read)
// and, when they take something else now, once more at the one that fits.
headless_fit :: proc(e:^Headless_Editor,tool,label,editor,project,checkout,log:string,size:[2]int,port:^int,given:^workspace.Lock=nil,charge:=i64(0),scale:=100) -> bool {
    border:=view_border_read(project,1)
    window:=size+border
    for attempt in 0..<2 {
        if !headless_open(e,tool,label,editor,project,checkout,log,window,port,given if attempt==0 else nil,charge,scale) {return false}
        rendered,shown,said:=view_sizes(e.port)
        // Scaled, it spans the size asked and renders less: fitted as Native would be.
        fitted,problem:=view_window(size,window,rendered if scale>=100 else shown,shown,said)
        if problem!="" {fmt.eprintfln("mirai %s: %s %s",tool,label,problem);return false}
        if fitted==window {
            e.rendered=rendered
            if window-size!=border {view_border_write(project,1,window-size)}
            return true
        }
        headless_close(e)
        window=fitted
    }
    fmt.eprintfln("mirai %s: %s does not render %dx%d at any window it was opened at",tool,label,size.x,size.y)
    return false
}

// What the view of the editor at port draws the scene at and spans, in pixels,
// after a frame lays it out (graphics.status); said is false when it cannot
// be asked.
view_sizes :: proc(port:int) -> (rendered,shown:[2]int,said:bool) {
    if _,_,stepped:=api.rpc_call(port,"engine.step",`{"frames":1}`,1,RENDER_TIMEOUT_MS,context.temp_allocator);!stepped {return}
    text,_,called:=api.rpc_call(port,"graphics.status","{}",1,RENDER_TIMEOUT_MS,context.temp_allocator)
    if !called {return}
    sizes:struct {rendered,shown:[2]int}
    if serial.text_decode(text,&sizes,context.temp_allocator,skip_unknown=true)!="" {return}
    return sizes.rendered,sizes.shown,true
}

// The window, in points at one pixel per point, at which the view of an editor
// renders asked, from what it rendered and spanned at window: window when it
// rendered asked, else larger by what the panels and the bars took. problem
// says why no window does.
view_window :: proc(asked,window,rendered,shown:[2]int,said:bool) -> (fitted:[2]int,problem:string) {
    switch {
    case rendered==asked:
        return window,""
    case !said || rendered.x<=0 || rendered.y<=0 || shown.x<=0 || shown.y<=0:
        return window,fmt.tprintf("does not say the size its view renders (graphics.status with rendered and shown): its build is too old to measure at %dx%d rendered",asked.x,asked.y)
    case shown==asked:
        return window,fmt.tprintf("renders %dx%d of the %dx%d its view spans: its Render resolution draws fewer lines than %d; set it to Native or to %d or more",rendered.x,rendered.y,shown.x,shown.y,asked.y,asked.y)
    }
    fitted=window+asked-shown
    if fitted.x<asked.x || fitted.y<asked.y || fitted.x>2*asked.x+4096 || fitted.y>2*asked.y+4096 {
        return window,fmt.tprintf("spans %dx%d of a window of %dx%d: no window makes it span %dx%d",shown.x,shown.y,window.x,window.y,asked.x,asked.y)
    }
    return fitted,""
}

// <project>/.mirai/VIEW_BORDERS_FILE: the points the panels and the bars took
// of the window of the last editor of the project opened to render a size, by
// the pixels per point of its window. The next one opens at the window that
// fits at once; what its view says it renders still decides.
VIEW_BORDERS_FILE :: "view-borders.json"
VIEW_BORDER_MAX :: 4096 // points; a file that says more is not one of ours

View_Border :: struct {density:f32,border:[2]int}

// A copy of a project under its .mirai/tmp/, which goes with its session, shares the project's.
@(private="file")
view_borders_path :: proc(folder:string) -> string {
    slashed,_:=strings.replace_all(folder,"\\","/",context.temp_allocator)
    if at:=strings.index(slashed,"/.mirai/tmp/");at>=0 {slashed=slashed[:at]}
    return project.path(slashed,".mirai",VIEW_BORDERS_FILE,allocator=context.temp_allocator)
}

@(private="file")
view_borders_load :: proc(folder:string) -> (list:[]View_Border) {
    data,error:=os.read_entire_file(view_borders_path(folder),context.temp_allocator)
    if error!=nil || serial.text_decode(string(data),&list,context.temp_allocator)!="" {return nil}
    return
}

// What was kept for that density; zero without it.
view_border_read :: proc(folder:string,density:f32) -> [2]int {
    for kept in view_borders_load(folder) {
        b:=kept.border
        if kept.density==density && min(b.x,b.y)>=0 && max(b.x,b.y)<=VIEW_BORDER_MAX {return b}
    }
    return {}
}

// Without the file the next editor opens twice, as the first did: a failure is not said.
view_border_write :: proc(folder:string,density:f32,border:[2]int) {
    list:=make([dynamic]View_Border,context.temp_allocator)
    for kept in view_borders_load(folder) {if kept.density!=density {append(&list,kept)}}
    append(&list,View_Border{density,border})
    text,_:=serial.text_encode(list[:],.Line,context.temp_allocator)
    _=serial.file_write_atomic(view_borders_path(folder),text)
}

// The pixels per point of the window of an editor opened with args: its --density, 1 without it.
view_density :: proc(args:[]string) -> f32 {
    at,given:=slice.linear_search(args,"--density")
    if !given || at+1>=len(args) {return 1}
    density,ok:=strconv.parse_f32(args[at+1])
    return density if ok else 1
}

headless_close :: proc(e:^Headless_Editor) {
    if e.port==0 {return}
    session_close(e.project,{port=e.port,pid=e.process.pid},true)
    e.port=0
}

// The params of camera.set and profile.capture that bench and render give.
Camera_Set :: struct {
    position,target:[]f64,
    fov:f64 `mirai:"optional"`, // degrees, vertical; 0 keeps the camera of the editor
    exposure:string,
    ev100:f64 `mirai:"optional"`,
}
Profile_Capture :: struct {
    frames:int,
    advance:bool,
    label:string,
    top:int,
    details:bool,
    seconds:f64 `mirai:"optional"`, // the clock of the window the frames start at; 0: it goes on
}

// One call. A build older than the caller does not take every field of params:
// the call goes again without each one its error names, which dropped lists.
headless_call :: proc(e:^Headless_Editor,method:string,params:any) -> (result:string,err:api.Error,called:bool,dropped:[]string) {
    encoded,_:=serial.text_encode(params,.Line,context.temp_allocator,sparse=true)
    text:=string(encoded)
    left:=make([dynamic]string,context.temp_allocator)
    for {
        result,err,called=api.rpc_call(e.port,method,text,1,RENDER_TIMEOUT_MS,context.allocator)
        if called || err.code!=api.INVALID_PARAMS {break}
        field,_:=api.json_string(api.json_member(err.data,"unknown_field"))
        members,_:=api.json_members(text)
        kept:=make([dynamic]string,context.temp_allocator)
        for member in members {if member.name!=field {append(&kept,fmt.tprintf("%s:%s",serial.text_quote(member.name,context.temp_allocator),member.value))}}
        if field=="" || len(kept)==len(members) {break}
        text=fmt.tprintf("{{%s}}",strings.join(kept[:],",",context.temp_allocator))
        append(&left,field)
    }
    return result,err,called,left[:]
}

// Advances frames, each with the fixed dt of engine.step.
headless_step :: proc(e:^Headless_Editor,frames:int) -> bool {
    for left:=frames;left>0;left-=3600 {
        if _,err,called,_:=headless_call(e,"engine.step",struct{frames:int}{min(left,3600)});!called {
            fmt.eprintfln("mirai %s: %s: engine.step: %s",e.tool,e.label,api.error_text(err,context.temp_allocator))
            return false
        }
    }
    return true
}
