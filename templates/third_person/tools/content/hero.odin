package main

import "core:math"
import "mirai:asset"
import "mirai:cook/content"
import lib "mirai:std/anim"
import "mirai:std/base"
import mm "mirai:std/math"
import anim "plugins:animation/runtime"
import locomotion "plugins:locomotion/runtime"

// The robot ships without clips: each is a few poses written here. The hero and the guards share
// the skeleton, the clips and the set.

Bone :: enum {Hips,Chest,Head,Shoulder_L,Elbow_L,Shoulder_R,Elbow_R,Hip_L,Knee_L,Hip_R,Knee_R}
// The robot names its sides as seen from its front, so import it with --front negative_z.
BONES :: [Bone]string{
    .Hips="hips",.Chest="hips/chest",.Head="hips/chest/head",
    .Shoulder_L="hips/chest/right shoulder",.Elbow_L="hips/chest/right shoulder/right elbow",
    .Shoulder_R="hips/chest/left shoulder",.Elbow_R="hips/chest/left shoulder/left elbow",
    .Hip_L="hips/right hip",.Knee_L="hips/right hip/right knee",
    .Hip_R="hips/left hip",.Knee_R="hips/left hip/left knee",
}
HIPS :: 0.85 // m over the feet

// The turn of each bone from its rest, radians: x forward and up for a limb, back for the body;
// y to the left; z out for the right arm. at is where the hips move, m.
Pose :: struct {time:f32,at:[3]f32,turn:[Bone][3]f32}

// The arms rest out to the sides; hanging they come in by this much.
ARM :: f32(0.55)
STAND :: Pose{turn=#partial{.Shoulder_L={0,0,ARM},.Shoulder_R={0,0,-ARM},.Elbow_L={0.25,0,0},.Elbow_R={0.25,0,0}}}

pose :: proc(time:f32,turns:[Bone][3]f32,at:[3]f32={}) -> Pose {
    p:=STAND
    p.time,p.at=time,at
    for turn,bone in turns {p.turn[bone]+=turn}
    return p
}

clip_make :: proc(name:string,skeleton:base.Asset_Id,poses:[]Pose,ease:=mm.Ease.Sine_In_Out,markers:[]asset.Animation_Marker_Desc=nil,glow:[]lib.Keyframe=nil) -> asset.Animation_Clip_Desc {
    tracks:=make([dynamic]asset.Animation_Track_Desc,context.temp_allocator)
    hips:=make([]lib.Keyframe,len(poses),context.temp_allocator)
    for p,i in poses {hips[i]={time=p.time,value={p.at.x,HIPS+p.at.y,p.at.z,0},ease=ease}}
    append(&tracks,asset.Animation_Track_Desc{target="hips",property=.Position,keys=hips})
    for path,bone in BONES {
        keys:=make([]lib.Keyframe,len(poses),context.temp_allocator)
        for p,i in poses {
            t:=p.turn[bone]
            turn:=mm.quat_axis_angle({0,1,0},t.y)*mm.quat_axis_angle({1,0,0},t.x)*mm.quat_axis_angle({0,0,1},t.z)
            keys[i]={time=p.time,value=lib.quat_vec4(turn),ease=ease}
        }
        append(&tracks,asset.Animation_Track_Desc{target=path,property=.Rotation,keys=keys})
    }
    if len(glow)>0 {append(&tracks,asset.Animation_Track_Desc{target="@field/Material_Values.emission",property=.Vector,keys=glow})}
    return {name=name,skeleton=skeleton,tracks=tracks[:],markers=markers}
}

// A run of two steps in RUN seconds: the legs swing by a sine and the knees fold as they come forward.
RUN :: f32(0.56)
run_poses :: proc() -> []Pose {
    COUNT :: 16
    poses:=make([]Pose,COUNT+1,context.temp_allocator)
    for &p,i in poses {
        phase:=f32(i)/COUNT*math.TAU
        swing,fold:=math.sin(phase),math.cos(phase)
        p=pose(f32(i)/COUNT*RUN,#partial{
            .Hips={-0.12,0.12*swing,0},.Chest={-0.10,-0.25*swing,0},.Head={0.14,0.12*swing,0},
            .Hip_L={0.15+0.95*swing,0,0},.Knee_L={-0.25-1.15*max(fold,0),0,0},
            .Hip_R={0.15-0.95*swing,0,0},.Knee_R={-0.25-1.15*max(-fold,0),0,0},
            .Shoulder_L={-0.9*swing,0,0},.Elbow_L={1.1,0,0},
            .Shoulder_R={0.9*swing,0,0},.Elbow_R={1.1,0,0},
        },{0,-0.03+0.05*math.cos(2*phase+0.6),0})
    }
    return poses
}

write_hero :: proc(w:^content.Writer) {
    skeleton:=asset_at(w,"hero/robot/13 joint robot rig.skeleton")
    idle:=[]Pose{
        pose(0,{}),pose(1.2,#partial{.Chest={0.05,0,0},.Head={-0.03,0.1,0},.Shoulder_L={0.06,0,-0.05},.Shoulder_R={0.06,0,0.05}},{0,-0.015,0}),pose(2.4,{}),
    }
    // Legs tucked, arms up and paddling.
    fall:=[]Pose{
        pose(0,#partial{.Chest={-0.1,0,0},.Hip_L={0.9,0,0},.Knee_L={-1.2,0,0},.Hip_R={0.1,0,0},.Knee_R={-0.7,0,0},.Shoulder_L={0.5,0,-1.7},.Shoulder_R={-0.3,0,1.7}}),
        pose(0.35,#partial{.Chest={-0.1,0,0},.Hip_L={0.6,0,0},.Knee_L={-1,0,0},.Hip_R={0.3,0,0},.Knee_R={-0.9,0,0},.Shoulder_L={-0.3,0,-1.9},.Shoulder_R={0.5,0,1.9}}),
        pose(0.7,#partial{.Chest={-0.1,0,0},.Hip_L={0.9,0,0},.Knee_L={-1.2,0,0},.Hip_R={0.1,0,0},.Knee_R={-0.7,0,0},.Shoulder_L={0.5,0,-1.7},.Shoulder_R={-0.3,0,1.7}}),
    }
    // A spin with both arms out: a wind up, a whole turn while the hitbox is open, a stop.
    OUT :: 1.05
    spin:=make([]Pose,8,context.temp_allocator)
    spin[0]=pose(0,{})
    for i in 0..=5 {
        spin[i+1]=pose(0.08+f32(i)*0.045,#partial{.Hips={-0.12,-0.5+f32(i)/5*(math.TAU+0.5),0},.Shoulder_L={0,0,-OUT},.Shoulder_R={0,0,OUT},.Hip_L={0.2,0,-0.25},.Hip_R={-0.2,0,0.25},.Knee_L={-0.5,0,0},.Knee_R={-0.5,0,0}},{0,-0.1,0})
    }
    spin[7]=pose(0.5,#partial{.Hips={0,math.TAU,0}})
    // Both fists over the head for half a second, glowing, and down: what the player reads and dodges.
    raised:=#partial [Bone][3]f32{.Hips={},.Chest={0.35,0,0},.Head={-0.2,0,0},.Shoulder_L={2.9,0,0},.Elbow_L={0.3,0,0},.Shoulder_R={2.9,0,0},.Elbow_R={0.3,0,0},.Hip_L={0.15,0,-0.15},.Knee_L={-0.3,0,0},.Hip_R={-0.15,0,0.15},.Knee_R={-0.3,0,0}}
    strike:=[]Pose{
        pose(0,{}),pose(0.22,raised,{0,-0.05,0.08}),pose(0.6,raised,{0,-0.05,0.1}),
        pose(0.7,#partial{.Hips={-0.35,0,0},.Chest={-0.5,0,0},.Head={0.4,0,0},.Shoulder_L={0.7,0,0},.Shoulder_R={0.7,0,0},.Hip_L={0.9,0,0},.Knee_L={-0.8,0,0},.Hip_R={-0.1,0,0},.Knee_R={-0.6,0,0}},{0,-0.18,-0.15}),
        pose(0.9,#partial{.Hips={-0.35,0,0},.Chest={-0.5,0,0},.Head={0.4,0,0},.Shoulder_L={0.6,0,0},.Shoulder_R={0.6,0,0},.Hip_L={0.9,0,0},.Knee_L={-0.8,0,0},.Hip_R={-0.1,0,0},.Knee_R={-0.6,0,0}},{0,-0.18,-0.15}),
        pose(1.2,{}),
    }
    glow:=[]lib.Keyframe{{time=0},{time=0.22,value={9000,1800,200,0}},{time=0.6,value={16000,3500,400,0}},{time=0.72},{time=1.2}}
    // A clip that is interrupted leaves its fields as they were: what interrupts the strike puts it out.
    dark:=[]lib.Keyframe{{time=0},{time=0.4}}
    hit:=[]Pose{
        pose(0,{}),pose(0.08,#partial{.Hips={0.25,0,0},.Chest={0.4,0,0},.Head={-0.35,0,0},.Shoulder_L={0.5,0,-0.7},.Shoulder_R={0.5,0,0.7},.Hip_L={0.4,0,0},.Knee_L={-0.5,0,0}},{0,-0.06,0.05}),pose(0.4,{}),
    }
    down:=#partial [Bone][3]f32{.Hips={1.5,0,0},.Chest={0.1,0,0},.Head={0.1,0,0},.Shoulder_L={0,0,-0.9},.Elbow_L={},.Shoulder_R={0,0,0.9},.Elbow_R={},.Hip_L={0.2,0,0},.Knee_L={-0.3,0,0},.Hip_R={0.05,0,0},.Knee_R={-0.1,0,0}}
    death:=[]Pose{
        pose(0,{}),pose(0.25,#partial{.Hips={0.5,0,0},.Chest={0.3,0,0},.Shoulder_L={1.4,0,-0.6},.Shoulder_R={1.4,0,0.6},.Knee_L={-0.9,0,0},.Knee_R={-0.7,0,0},.Hip_L={0.5,0,0}},{0,-0.2,0.1}),
        pose(0.55,down,{0,-0.7,0.5}),pose(1.4,down,{0,-0.7,0.5}),
    }
    steps:=[]asset.Animation_Marker_Desc{{time=RUN*0.32,name="step"},{time=RUN*0.82,name="step"}}
    clips:=[]asset.Animation_Clip_Desc{
        clip_make("Idle",skeleton,idle),clip_make("Run",skeleton,run_poses(),.Linear,steps),clip_make("Fall",skeleton,fall),
        clip_make("Spin",skeleton,spin),clip_make("Strike",skeleton,strike,glow=glow),clip_make("Hit",skeleton,hit,glow=dark),clip_make("Death",skeleton,death,glow=dark),
    }
    library:=content.id(w,"anim","hero/robot.anim")
    content.check(w,"assets/hero/robot.anim",asset.animation_save("assets/hero/robot.anim",&w.types,{id=library,clips=clips}))

    // The set: which clip the locomotion plays, the actions abilities name and the footsteps.
    set:=anim.character_set_make(library)
    // from and to: m/s of the body; to 0 has no end.
    row :: proc(clip:string,mode:locomotion.Locomotion_Mode,from,to,speed:f32,fade:f32=0.15) -> (r:anim.Chooser_Row) {
        r=anim.CHOOSER_ROW_DEFAULT
        r.target,r.modes,r.speed,r.fade=.Clip,1<<u32(mode),speed,fade
        base.text_set(r.clip[:],clip)
        if from>0 || to>0 {
            r.filters[0]={min=from,max=to,max_open=to==0}
            base.text_set(r.filters[0].name[:],"speed")
        }
        return
    }
    chooser:=[]anim.Chooser_Row{
        row("Fall",locomotion.MODE_FALLING,0,0,1),
        row("Run",locomotion.MODE_WALKING,3.5,0,1),row("Run",locomotion.MODE_WALKING,0.4,3.5,0.6),
        row("Idle",locomotion.MODE_WALKING,0,0.4,1,0.2),
    }
    names:=[]string{"Spin","Strike","Hit","Death"}
    actions:=make([]anim.Action_Definition,len(names),context.temp_allocator)
    for name,i in names {
        actions[i]=anim.ACTION_DEFINITION_DEFAULT
        actions[i].priority,actions[i].cancel=i16(i),.Allow
        base.text_set(actions[i].name[:],name);base.text_set(actions[i].clip[:],name)
    }
    actions[3].wrap=.Hold
    cue:anim.Marker_Cue
    base.text_set(cue.marker[:],"step")
    cue.cue.sound=asset_at(w,"sounds/step.sound")
    set.chooser,set.actions.actions,set.cues=chooser,actions,[]anim.Marker_Cue{cue}
    content.document_write(w,"hero/robot.character",set,anim.character_document)

    // A guard wears the same mesh with materials of its own.
    paint:=asset.MATERIAL_DEFAULTS
    paint.stylized.enabled,paint.stylized.softness,paint.stylized.shade=true,0.35,{0.75,0.65,0.95}
    paint.base_color={0.62,0.06,0.05}
    content.material_write(w,"hero/guard body.mat",paint)
    paint.base_color={0.12,0.10,0.14}
    content.material_write(w,"hero/guard trim.mat",paint)
    paint.base_color,paint.emission={0.2,0.02,0},{9000,2200,200}
    content.material_write(w,"hero/guard visor.mat",paint)
}
