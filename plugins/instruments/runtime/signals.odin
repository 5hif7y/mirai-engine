package instruments

import "mirai:ui"

Contact :: struct {
    angle_deg:f32,
    range,intensity:f32, // fractions
    age:f32,             // seconds
}
Radar :: struct {
    sweep_deg:f32,
    rings:i32,
    persistence:f32, // seconds to fade, 0: no fading
    contacts:[64]Contact,
    first,count:i32,
}

Waveform :: struct {
    min,max:f32,
    fill:bool,
    samples:[256]f32,
    first,count:i32,
}

// Oldest first, including when a game supplies a partially filled array directly.
@(private)
push :: proc(items:[]$T,first,count:^i32,value:T) {
    capacity:=i32(len(items))
    first^=clamp(first^,0,capacity-1)
    count^=clamp(count^,0,capacity)
    items[(first^+count^)%capacity]=value
    if count^==capacity {first^=(first^+1)%capacity} else {count^+=1}
}

push_contact :: proc(r:^Radar,contact:Contact) -> bool {
    if r==nil || !finite(contact.angle_deg) || !finite(contact.range) ||
        !finite(contact.intensity) || !finite(contact.age) {return false}
    push(r.contacts[:],&r.first,&r.count,contact)
    return true
}

push_sample :: proc(w:^Waveform,sample:f32) -> bool {
    if w==nil || !finite(sample) {return false}
    push(w.samples[:],&w.first,&w.count,sample)
    return true
}

@(draw="instruments.radar")
draw_radar :: proc(ctx:^ui.Context,node:ui.Draw_Node) {
    radar,n,ok:=begin(ctx,node,Radar)
    if !ok {return}
    defer ui.clip_pop(ctx)
    c,r:=dial(ctx,n)
    w:=n.stroke_width
    rings:=clamp(int(radar.rings),1,16)
    for i in 1..=rings {
        ui.draw_ring(ctx,c,r*f32(i)/f32(rings),w,n.stroke if i==rings else n.track)
    }
    ui.draw_line(ctx,c,c+direction(degrees(radar.sweep_deg)/360)*r,w,n.knob)
    dot:=min(r,max(w,abs(n.radius.x)))
    first:=clamp(int(radar.first),0,len(radar.contacts)-1)
    for i in 0..<clamp(int(radar.count),0,len(radar.contacts)) {
        blip:=radar.contacts[(first+i)%len(radar.contacts)]
        if !finite(blip.angle_deg) || !finite(blip.range) || !finite(blip.age) {continue}
        alpha:=clamp(number(blip.intensity),0,1)
        if radar.persistence>0 && finite(radar.persistence) {
            alpha*=1-fraction(blip.age,0,radar.persistence)
        }
        if alpha<=0 {continue}
        color:=ui.color_alpha(n.mark,u8(f32(n.mark.a)*alpha))
        at:=c+direction(degrees(blip.angle_deg)/360)*(r-dot)*clamp(blip.range,0,1)
        ui.draw_circle(ctx,at,dot,color)
    }
}

@(draw="instruments.waveform")
draw_waveform :: proc(ctx:^ui.Context,node:ui.Draw_Node) {
    wave,n,ok:=begin(ctx,node,Waveform)
    if !ok {return}
    defer ui.clip_pop(ctx)
    r:=n.rect
    ui.draw_rounded_corners(ctx,r,n.radius,n.fill)
    count:=clamp(int(wave.count),0,len(wave.samples))
    if count==0 {return}
    first:=clamp(int(wave.first),0,len(wave.samples)-1)
    points:[len(Waveform{}.samples)][2]f32
    for i in 0..<count {
        sample:=wave.samples[(first+i)%len(wave.samples)]
        t:=fraction(sample,wave.min,wave.max)
        points[i]={r.x+r.w*f32(i)/f32(max(1,count-1)),r.y+r.h*(1-t)}
        if wave.fill && i>0 {
            a,b:=points[i-1],points[i]
            ui.draw_quad_colors(ctx,{a,b,{b.x,r.y+r.h},{a.x,r.y+r.h}},
                {n.track,n.track,n.track,n.track})
        }
    }
    if count==1 {
        ui.draw_circle(ctx,points[0],n.stroke_width,n.mark)
    } else {ui.draw_polyline(ctx,points[:count],n.stroke_width,n.mark)}
}
