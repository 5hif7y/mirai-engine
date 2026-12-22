package anim

import lib "mirai:std/anim"
import "mirai:std/base"
import mm "mirai:std/math"

// A space of a .character: clips placed on one to three axes, each axis a parameter by its name (set).
// A chooser row plays one as the base, its clips in one phase; a layer samples one over the base
// (an aim offset, an additive pose).
// smooth: seconds its place takes to follow the parameter, so that one that jumps does not jump the pose.
Blend_Axis :: struct {name:[32]u8 `mirai:"text,names=parameter"`,min,max:f32,smooth:f32 `mirai:"optional,min=0,unit=s"`}
// levels, when it has a name, is the third axis: the samples of one level make a space of x and y,
// and a place between two levels blends both (the speeds of a set of directions). In the base, an axis called speed is the m/s each clip travels at.
Blend_Info :: struct {name:[32]u8 `mirai:"text"`,dimension:lib.Blend_Dimension,x,y:Blend_Axis,levels:Blend_Axis `mirai:"optional"`}
SPACE_LEVELS :: 8
// A sample of the space of index space, in the order of their levels; animation: of its clip, empty
// for the set's.
Blend_Sample :: struct {space:u16,position:mm.Vec2,clip:[64]u8 `mirai:"text,names=clip"`,speed:f32,animation:base.Asset_Id,level:f32 `mirai:"optional"`}

blend_position :: proc "contextless" (info:Blend_Info,position:mm.Vec2) -> mm.Vec2 {
    x:=(f64(position.x)-f64(info.x.min))/(f64(info.x.max)-f64(info.x.min))
    y:f64
    if info.dimension==.Two {y=(f64(position.y)-f64(info.y.min))/(f64(info.y.max)-f64(info.y.min))}
    magnitude:=max(abs(x),abs(y))
    if magnitude>1e30 {factor:=1e30/magnitude;x*=factor;y*=factor}
    return {f32(x),f32(y)}
}

@(private)
blend_definition_check :: proc "contextless" (info:Blend_Info,samples:[]Blend_Sample) -> bool {
    info:=info
    if !blend_text_valid(info.name[:],false) || info.dimension>max(lib.Blend_Dimension) || len(samples)==0 || len(samples)>lib.BLEND_MAX_SAMPLES {return false}
    axes:=[3]Blend_Axis{info.x,info.y,info.levels}
    for &axis,i in axes {
        if i==1 && info.dimension==.One || i==2 && axis.name[0]==0 {continue}
        if !blend_text_valid(axis.name[:],false) || !finite(axis.min) || !finite(axis.max) || axis.min>=axis.max || !finite(axis.smooth) || axis.smooth<0 {return false}
        for other in axes[:i] {if other.name==axis.name {return false}}
    }
    leveled:=info.levels.name[0]!=0
    levels:=1
    for &sample,i in samples {
        if !finite(sample.position.x) || !finite(sample.position.y) || !finite(sample.speed) || !finite(sample.level) || !blend_text_valid(sample.clip[:],false) {return false}
        if sample.position.x<info.x.min || sample.position.x>info.x.max {return false}
        if info.dimension==.Two && (sample.position.y<info.y.min || sample.position.y>info.y.max) {return false}
        if !leveled && sample.level!=0 || leveled && (sample.level<info.levels.min || sample.level>info.levels.max) {return false}
        if i==0 {continue}
        if sample.level<samples[i-1].level {return false}
        if sample.level>samples[i-1].level {levels+=1;if levels>SPACE_LEVELS {return false}}
    }
    return true
}
@(private)
blend_text_valid :: proc "contextless" (value:[]u8,empty:bool) -> bool {
    for byte,i in value {if byte==0 {return empty || i>0}}
    return false
}

Space_Weights :: struct {count:u8,samples:[SPACE_LEAVES]u16,weights:[SPACE_LEAVES]f32}
// The axes of a space, those without use without name.
space_axes :: proc "contextless" (info:Blend_Info) -> [3]Blend_Axis {
    return {info.x,info.y if info.dimension==.Two else {},info.levels}
}
@(private)
space_axis :: proc "contextless" (ready:^Space_Ready,measure:Motion_Measure) -> int {
    for name,i in ready.axis_names {if name.measure==measure {return i}}
    return -1
}
// Moves place, in the axes of a space, to where its parameters put it, each axis over its smooth.
// enter: at once.
space_follow :: proc "contextless" (place:^mm.Vec3,params:[]Stack_Parameter,measures:[Motion_Measure]f32,info:Blend_Info,ready:^Space_Ready,dt:f32,enter:bool) {
    axes:=space_axes(info)
    for &axis,i in axes {
        if axis.name[0]==0 {place[i]=0;continue}
        name:=ready.axis_names[i]
        value:=clamp(parameter_value(params,name,measures),axis.min,axis.max)
        if enter || axis.smooth<=0 {place[i]=value;continue}
        // An angle goes the short way, through behind when that is it.
        if name.measure==.Angle {value=place[i]+mm.angle_delta(place[i],value)}
        place[i]=mm.damp(place[i],value,1/axis.smooth,dt)
        if name.measure==.Angle {place[i]=clamp(mm.angle_wrap(place[i]),axis.min,axis.max)}
    }
}
// The weights of the samples of a ready space at place, in the axes of its space.
space_sample :: proc "contextless" (info:Blend_Info,ready:^Space_Ready,place:mm.Vec3) -> (out:Space_Weights,ok:bool) {
    if ready==nil || ready.level_count==0 || !finite(place.x) || !finite(place.y) || !finite(place.z) {return}
    levels:=ready.levels[:ready.level_count]
    at:=0
    for at+2<len(levels) && place.z>=levels[at+1].at {at+=1}
    upper:=mm.saturate((place.z-levels[at].at)/(levels[at+1].at-levels[at].at)) if len(levels)>1 else 0
    for share,k in ([2]f32{1-upper,upper}) {
        if share<=0 {continue}
        level:=&levels[at+k]
        weights:=lib.blend_space_sample(level.space,blend_position(info,place.xy)) or_return
        for weight,w in weights.weights[:weights.count] {
            out.samples[out.count],out.weights[out.count]=u16(level.first)+weights.samples[w],weight*share
            out.count+=1
        }
    }
    return out,true
}
