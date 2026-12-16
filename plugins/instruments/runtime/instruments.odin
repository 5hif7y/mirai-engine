package instruments

import "core:math"
import "mirai:ui"

@(private)
finite :: proc(x:f32) -> bool {
    return !math.is_nan(x) && !math.is_inf(x)
}

@(private)
number :: proc(x:f32,fallback:f32=0) -> f32 {
    return x if finite(x) else fallback
}

// Zero bounds mean normalized input. Widen before subtracting opposite extremes.
@(private)
fraction :: proc(value,low,high:f32) -> f32 {
    if !finite(value) {return 0}
    if low==0 && high==0 {return clamp(value,0,1)}
    if !finite(low) || !finite(high) || high<=low {return 0}
    return f32(clamp((f64(value)-f64(low))/(f64(high)-f64(low)),0,1))
}

@(private)
begin :: proc(ctx:^ui.Context,node:ui.Draw_Node,$T:typeid) -> (data:^T,n:ui.Draw_Node,ok:bool) {
    data,ok=ui.draw_value(node,T)
    r:=node.rect
    // Beyond this range f32 layout coordinates lose even whole units.
    LIMIT :: 1<<24
    if !ok || ctx==nil || !(r.w>0 && r.h>0 && r.w<=LIMIT && r.h<=LIMIT &&
        abs(r.x)<=LIMIT && abs(r.y)<=LIMIT) {return nil,{},false}
    n=node
    half:=min(r.w,r.h)*0.5
    width:=number(node.stroke_width)
    n.stroke_width=min(half,width if width>0 else 1)
    for &v in n.radius {v=clamp(number(v),-half,half)}
    ui.clip_push(ctx,r)
    return
}

@(private)
degrees :: proc(angle:f32) -> f32 {
    a:=math.mod(number(angle),360)
    return a+360 if a<0 else a
}

@(private)
direction :: proc(turns:f32) -> [2]f32 {
    return {math.sin(turns*math.TAU),-math.cos(turns*math.TAU)}
}

@(private)
dial :: proc(ctx:^ui.Context,n:ui.Draw_Node) -> (c:[2]f32,r:f32) {
    c=ui.rect_center(n.rect)
    r=min(n.rect.w,n.rect.h)*0.5
    ui.draw_circle(ctx,c,r,n.fill)
    return c,r-n.stroke_width*0.5
}

Gauge_Mode :: enum u8 {Both,Needle,Arc}
Gauge :: struct {
    value,min,max:f32,
    start_deg,end_deg:f32, // clockwise from top, equal: -135 to 135
    ticks:i32,             // divisions
    warning:f32,           // fraction where the warning band starts, 0 disables
    mode:Gauge_Mode,
}

@(draw="instruments.gauge")
draw_gauge :: proc(ctx:^ui.Context,node:ui.Draw_Node) {
    g,n,ok:=begin(ctx,node,Gauge)
    if !ok {return}
    defer ui.clip_pop(ctx)
    c,r:=dial(ctx,n)
    w:=n.stroke_width
    start:=degrees(g.start_deg)/360
    sweep:=f32(clamp(f64(number(g.end_deg))-f64(number(g.start_deg)),-360,360)/360)
    if sweep==0 {start,sweep=-0.375,0.75}
    value:=fraction(g.value,g.min,g.max)
    round:=n.radius.x>0
    ui.draw_arc(ctx,c,r,w,start,sweep,n.track,round)
    if g.mode!=.Needle {ui.draw_arc(ctx,c,r,w,start,sweep*value,n.mark,round)}
    if g.warning>0 && g.warning<1 {
        ui.draw_arc(ctx,c,r-w,w,start+sweep*g.warning,sweep*(1-g.warning),n.knob)
    }
    count:=clamp(int(g.ticks),0,120)
    if count>0 {
        for i in 0..<count+int(abs(sweep)<1) {
            d:=direction(start+sweep*f32(i)/f32(count))
            ui.draw_line(ctx,c+d*r*0.72,c+d*r*0.9,w*0.5,n.stroke)
        }
    }
    if g.mode!=.Arc {
        ui.draw_line(ctx,c,c+direction(start+sweep*value)*r*0.85,w,n.knob)
        ui.draw_circle(ctx,c,min(r,max(w,abs(n.radius.x))),n.knob)
    }
}

ProgressRing :: struct {
    value,min,max:f32,
    start_deg:f32,
    segments:i32, // 0 or 1: continuous
}

@(draw="instruments.progress_ring")
draw_progress_ring :: proc(ctx:^ui.Context,node:ui.Draw_Node) {
    p,n,ok:=begin(ctx,node,ProgressRing)
    if !ok {return}
    defer ui.clip_pop(ctx)
    c,r:=dial(ctx,n)
    if r<=0 {return}
    w:=n.stroke_width
    count:=clamp(int(p.segments),1,120)
    step:=1/f32(count)
    gap:=min(w/(math.TAU*r),step*0.4) if count>1 else 0
    span:=step-gap
    value:=fraction(p.value,p.min,p.max)*f32(count)
    start:=degrees(p.start_deg)/360+gap*0.5
    for i in 0..<count {
        at:=start+f32(i)*step
        ui.draw_arc(ctx,c,r,w,at,span,n.track)
        ui.draw_arc(ctx,c,r,w,at,span*clamp(value-f32(i),0,1),n.mark,count==1 && n.radius.x>0)
    }
}

Light_State :: enum u8 {Off,OK,Warn,Alert}
StatusLight :: struct {state:Light_State}

@(draw="instruments.status_light")
draw_status_light :: proc(ctx:^ui.Context,node:ui.Draw_Node) {
    light,n,ok:=begin(ctx,node,StatusLight)
    if !ok {return}
    defer ui.clip_pop(ctx)
    color:=n.track
    if light.state==.OK {color=n.mark}
    if light.state==.Warn {color=n.knob}
    if light.state==.Alert {color=n.fill}
    ui.draw_shape(ctx,n.rect,{
        fill=color,stroke=n.stroke,stroke_width=n.stroke_width,radii=n.radius,
    })
}
