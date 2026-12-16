package ui

import "core:math"
import "core:math/linalg"
import "core:strconv"
import uf "mirai:std/ui_format"

Marker_View :: struct {
    origin,size:[2]f32, // layout units
    eye:[3]f32,
    view,projection:matrix[4,4]f32, // camera-relative view
}

Marker_Point :: struct {
    point:[2]f32, // from the center of the viewport
    viewport:Rect,
    distance,opacity,angle:f32, // meters, fraction, radians clockwise from right
    offscreen:bool,
}

marker_project :: proc(v:^Marker_View,position:[3]f32,m:Marker) -> (p:Marker_Point,ok:bool) {
    if v==nil || v.size.x<=0 || v.size.y<=0 ||
       !tree_finite(v.origin.x,v.origin.y,v.size.x,v.size.y) ||
       !uf.marker_valid(m) {return}
    delta:=position+m.world_offset-v.eye
    distance:=linalg.length(delta)
    if !tree_finite(distance) || distance<=0 || m.max_distance>0 && distance>m.max_distance {return}
    local:=v.view*[4]f32{delta.x,delta.y,delta.z,1}
    clip:=v.projection*local
    if !tree_finite(clip.x,clip.y,clip.w,local.z) {return}
    half:=v.size*0.5
    if m.clamp_to_screen && m.margin>=min(half.x,half.y) {return}
    p.viewport={v.origin.x,v.origin.y,v.size.x,v.size.y}
    p.distance,p.opacity=distance,1
    if m.fade_distance>0 {p.opacity=clamp((m.max_distance-distance)/m.fade_distance,0,1)}
    p.offscreen=local.z>=0 || clip.w<=0 || abs(clip.x)>clip.w || abs(clip.y)>clip.w
    if !p.offscreen {
        p.point=[2]f32{clip.x/clip.w,-clip.y/clip.w}*half
        return p,true
    }
    if !m.clamp_to_screen {return}
    // Intersect the center ray with the inset rectangle before perspective division.
    // A negative w would reverse both axes. Directly aft has no preferred side.
    d:=[2]f32{clip.x,-clip.y}*half
    if !tree_finite(d.x,d.y) {return}
    if d=={} {d.y=1}
    p.angle=math.atan2(d.y,d.x)
    extent:=half-m.margin
    ratio:=max(abs(d.x)/extent.x,abs(d.y)/extent.y)
    if ratio<=0 || !tree_finite(ratio) {return}
    p.point=d/ratio
    return p,tree_finite(p.point.x,p.point.y,p.angle)
}

@(private)
marker_distance :: proc(buf:[]u8,meters:f32) -> string {
    digits:=strconv.write_float(buf,f64(meters),'f',0,32)
    if len(digits)<2 || len(digits)+2>len(buf) {return ""}
    copy(buf[len(digits):]," m")
    return string(buf[1:len(digits)+2])
}

@(private)
marker_build :: proc(ctx:^Context,node:^Node,node_id:Id,style:^Node_Style,
                    img:Node_Image,content:string,p:Marker_Point) {
    fade:=ANIM_IDENTITY
    fade.opacity=p.opacity
    fading:=p.opacity<1 && animated_begin(ctx,node_id,fade)
    defer if fading {animated_end(ctx)}
    box:=tree_box(node,style,node_id)
    box.float={to=.Root,anchor=.Center,pivot=.Center,offset=p.point}
    box.from=p.viewport
    box.align_y=.Center
    if box.gap==0 {box.gap=5}
    if node.marker.clamp_to_screen {
        r:=p.viewport
        box.contain=true
        box.inset=[4]f32{r.x,r.y,ctx.size.x-r.x-r.w,ctx.size.y-r.y-r.h}+node.marker.margin
    }
    widget_add(ctx,node_id,{.Passive})
    box_begin(ctx,box)
    defer box_end(ctx,box)
    side:=max(style.text.size,16)
    color:=style.mark if style.mark.a!=0 else style.text.color
    if p.offscreen {
        paint:=paint_add(ctx,{kind=.Bearing,fill=color,value=p.angle})
        element_leaf(ctx,{layout={width=fixed(side),height=fixed(side)},custom=paint})
    } else if img.quad.data!=0 || img.vector!=nil {
        image(ctx,{quad=img.quad,vector=img.vector,tint=color if img.vector!=nil else WHITE,
                   width=fixed(side),height=fixed(side),
                   fit=img.fit,mode=img.mode,size=img.size})
    } else {icon(ctx,.Target,color,side)}
    if content!="" {text(ctx,content,style.text)}
    if node.marker.show_distance {
        buf:[64]u8
        // text_span copies the formatted bytes into the frame text pool.
        text(ctx,marker_distance(transmute([]u8)buf[:],p.distance),style.text)
    }
}
