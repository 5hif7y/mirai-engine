package mirai_anim

import "core:math/linalg"
import math "mirai:std/math"

// Deltas share the base's clock (in seconds, clamped at either end). Tracks
// correspond by place, so a pose needs no name lookups or temporary maps.
@(private)
base_matches :: proc "contextless" (lib:^Library,base_clip:Clip,tracks:[]$T) -> bool {
    if !clip_valid(lib,base_clip) {return false}
    other:=clip_tracks(lib,base_clip)
    if len(other)!=len(tracks) {return false}
    for track,i in tracks {
        b:=other[i]
        if b.base_clip!=0 || track.target!=b.target || track.property!=b.property || track.slot!=b.slot {return false}
    }
    return true
}

@(private)
delta_apply :: proc "contextless" (property:Property,base_value,delta:math.Vec4) -> math.Vec4 {
    #partial switch property {
    case .Position:return base_value+delta
    case .Rotation:return linalg.normalize0(quat_vec4(vec4_quat(base_value)*vec4_quat(delta)))
    case .Scale:return base_value*delta
    }
    return delta
}

// A variant may need pages for its base even if its own deltas hold still.
clip_base :: proc "contextless" (lib:^Library,clip:Clip) -> Clip {
    for track in clip_tracks(lib,clip) {if track.base_clip!=0 {return track.base_clip}}
    return 0
}

@(private)
track_absolute :: proc "contextless" (lib:^Library,track:Track,time:f32,value:math.Vec4) -> math.Vec4 {
    if !clip_valid(lib,track.base_clip) || int(track.first)>len(lib.streams)-STREAM_HEADER {return {}}
    duration:=stream_load(Stream_Header,lib.streams,int(track.first)).duration
    time:=min(time,duration) if time>0 else 0
    clip:=lib.clips[track.base_clip-1]
    at:=int(clip.first_track)+int(track.count)
    if track.count>=clip.track_count || at>=lib.track_count || at>=len(lib.tracks) {return {}}
    b:=lib.tracks[at]
    if b.base_clip!=0 || b.property!=track.property {return {}}
    ref:=stream_evaluate(lib,b,time) if b.encoding==.Sampled else track_evaluate(track_keys(lib,b),b.property,time)
    return delta_apply(track.property,ref,value)
}

@(private)
Compress_Base :: struct {
    tracks:[]Track,
    stream:[]u8,
}

// Form the delta against the original motion, but test it against the base
// playback actually receives, including its quantization and interpolation.
@(private)
compress_deltas :: proc(w:^Compress_Work,lib:^Library,b:Compress_Base) -> bool {
    source,e:=make([]math.Vec4,len(w.exact),w.allocator)
    if e!=nil {return false}
    w.source=source
    if w.reference,e=make([]math.Vec4,len(w.exact),w.allocator);e!=nil {return false}
    copy(w.source,w.exact)
    decoded:=Library{streams=b.stream,stream_bytes=len(b.stream)-STREAM_PADDING}
    for track,t in b.tracks {
        if track.property>.Scale || w.kind[t]==.Keys {continue}
        if track.count==0 {w.kind[t]=.Keys;continue}
        sampled:=track
        sampled.first,sampled.count,sampled.encoding=0,u32(t),.Sampled
        if b.stream!=nil {
            kind,width:=stream_code(b.stream,t)
            if kind==.Keys && width==0 {sampled=track}
        } else {sampled=track}
        for j in 0..<w.fine {
            at:=t*w.fine+j
            time:=compress_time(w,j)
            ref:=compress_exact(lib,track,time)
            w.reference[at]=stream_evaluate(&decoded,sampled,time) if sampled.encoding==.Sampled else ref
            v:=w.exact[at]
            #partial switch track.property {
            case .Position:v-=ref
            case .Rotation:
                q:=math.quat_inverse(vec4_quat(ref))*vec4_quat(v)
                v=compress_stored(linalg.normalize0(quat_vec4(q)),.Rotation)
            case .Scale:
                if ref.x==0 || ref.y==0 || ref.z==0 {w.kind[t]=.Keys;break}
                v.xyz/=ref.xyz
            }
            for x in v {if !anim_finite(x) {w.kind[t]=.Keys}}
            if w.kind[t]==.Keys {break}
            w.source[at]=v
        }
    }
    return true
}

@(private)
compress_absolute :: #force_inline proc "contextless" (w:^Compress_Work,property:Property,t,j:int,value:math.Vec4) -> math.Vec4 {
    if w.reference==nil || w.kind[t]==.Keys || property>.Scale {return value}
    return delta_apply(property,w.reference[t*w.fine+j],value)
}
