package instruments

import "core:math"
import "mirai:ui"

Marker_Style :: enum u8 {Dot,Triangle,Bar}
Bearing :: struct {
    angle_deg:f32,
    style:Marker_Style,
}
Compass :: struct {
    heading_deg:f32,
    span_deg:f32, // visible degrees, 0: 120
    markers:[32]Bearing,
    count:i32,
}

Scale :: struct {
    value:f32, // center
    step:f32,  // units per minor division
    divisions:i32,
    major_every:i32,
    vertical:bool,
}

@(private)
label :: proc(ctx:^ui.Context,text:string,at:[2]f32,style:ui.Text_Style) {
    if !(style.size>0 && style.size<=4096) || !ctx.font.ready ||
       int(style.font)>=ctx.font.font_count {return}
    s:=style
    s.letter_spacing=number(s.letter_spacing)
    s.outline=clamp(number(s.outline),0,4096)
    for &v in s.shadow {v=clamp(number(v),-4096,4096)}
    width:=ui.text_width(&ctx.font,text,s.size,int(s.font),s.letter_spacing)
    ui.draw_text_decorated(ctx,text,at.x-width*0.5,at.y-s.size*0.5,s,{.Italic} if s.italic else {})
}

// A horizontal ruler reads to the right, a vertical one upwards.
@(private)
tick :: proc(ctx:^ui.Context,n:ui.Draw_Node,t:f32,text:string,vertical:=false) {
    r:=n.rect
    length:f32=0.32 if text!="" else 0.16
    a:=[2]f32{r.x+t*r.w,r.y}
    across:=[2]f32{0,r.h}
    if vertical {a,across={r.x,r.y+(1-t)*r.h},{r.w,0}}
    ui.draw_line(ctx,a,a+across*length,n.stroke_width,n.stroke)
    if text!="" {label(ctx,text,a+across*0.55,n.text)}
}

@(private)
pointer :: proc(ctx:^ui.Context,n:ui.Draw_Node,vertical:=false) {
    r:=n.rect
    c:=ui.rect_center(r)
    size:=min(min(r.w,r.h)*0.2,max(abs(n.radius.x),2*n.stroke_width))
    p:=[2]f32{c.x,r.y+r.h}
    if vertical {p={r.x+r.w,c.y}}
    axis:=[2]f32{size,0} if vertical else [2]f32{0,size}
    side:=[2]f32{axis.y,axis.x}
    ui.draw_triangle(ctx,p-side,p+side,p-axis,n.mark)
}

@(private)
bearing_position :: proc(angle,heading,span:f32) -> f32 {
    delta:=angle-heading
    return 0.5+(delta-360*math.floor((delta+180)/360))/span
}

@(draw="instruments.compass")
draw_compass :: proc(ctx:^ui.Context,node:ui.Draw_Node) {
    tape,n,ok:=begin(ctx,node,Compass)
    if !ok {return}
    defer ui.clip_pop(ctx)
    r:=n.rect
    ui.draw_rounded_corners(ctx,r,n.radius,n.fill)
    heading:=degrees(tape.heading_deg)
    span:=clamp(number(tape.span_deg,120),1,360) if tape.span_deg>0 else f32(120)
    cardinals:=[4]string{"N","E","S","W"}
    for i in 0..<72 {
        t:=bearing_position(f32(i*5),heading,span)
        if t<0 || t>1 {continue}
        tick(ctx,n,t,cardinals[i/18] if i%18==0 else "")
    }
    size:=min(min(r.w,r.h)*0.1,max(abs(n.radius.x),n.stroke_width))
    for m in tape.markers[:clamp(int(tape.count),0,len(tape.markers))] {
        if !finite(m.angle_deg) {continue}
        t:=bearing_position(degrees(m.angle_deg),heading,span)
        if t<0 || t>1 {continue}
        p:=[2]f32{r.x+t*r.w,r.y+r.h*0.8}
        if m.style==.Triangle {
            ui.draw_triangle(ctx,p+{-size,-size},p+{size,-size},p+{0,size},n.knob)
        } else if m.style==.Bar {
            ui.draw_line(ctx,p-{0,size},p+{0,size},n.stroke_width,n.track)
        } else {ui.draw_circle(ctx,p,size,n.mark)}
    }
    pointer(ctx,n)
}

@(draw="instruments.scale")
draw_scale :: proc(ctx:^ui.Context,node:ui.Draw_Node) {
    scale,n,ok:=begin(ctx,node,Scale)
    if !ok {return}
    defer ui.clip_pop(ctx)
    ui.draw_rounded_corners(ctx,n.rect,n.radius,n.fill)
    step:=f64(scale.step) if scale.step>0 && finite(scale.step) else f64(1)
    divisions:=clamp(int(scale.divisions),1,120) if scale.divisions>0 else 10
    major:=clamp(int(scale.major_every),1,120) if scale.major_every>0 else 5
    // Keep the loop independent of the reading, including at extreme magnitudes.
    value:=f64(number(scale.value))/step
    base:=math.floor(value)
    phase:=value-base
    offset:=int(math.mod(base,f64(major)))
    for i in -divisions/2..=divisions/2+1 {
        t:=0.5+(f64(i)-phase)/f64(divisions)
        if t<0 || t>1 {continue}
        buf:[64]u8
        text:=""
        if (offset+i)%major==0 {text=ui.number_format(buf[:],(base+f64(i))*step)}
        tick(ctx,n,f32(t),text,scale.vertical)
    }
    pointer(ctx,n,scale.vertical)
}
