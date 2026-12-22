package anim

import "core:mem"
import "mirai:asset"
import "mirai:core"
import "mirai:host"
import "mirai:std/base"
import lib "mirai:std/anim"
import mm "mirai:std/math"
import "base:runtime"

// A .character is everything a character plays and adapts, shared by every character of its body:
// its locomotion by motion matching, the stack of layers over it and the actions play asks for,
// the aim spaces its layers sample, the warping of its stride and of its moves to a target, and
// the modifiers of its pose (IK, look, grounding, rigs, faces) and the cues its markers play.
// Animation.asset names it. Its
// limbs are those of the body of the skeleton (@foot_l, @pelvis); the sections and windows of its
// actions and its warp windows are spans of its clips.

Character_Info :: struct {animation:base.Asset_Id} // the .anim of its clips; empty for a set that names none (the modifiers of a rope)
// spaces: the aim offsets and additive poses its layers sample, each with its samples in
// space_samples, in the order of the spaces.
Character_Set :: struct {
    info:Character_Info,
    match:Match_Profile,
    chooser:[]Chooser_Row,
    actions:Action_Profile,
    spaces:[]Blend_Info,
    space_samples:[]Blend_Sample,
    motion:Motion_Profile,
    pose:Pose_Profile,
    cues:[]Marker_Cue,
}
// A set over the clips of animation whose locomotion and warping take their defaults.
character_set_make :: proc(animation:base.Asset_Id) -> Character_Set {
    return {info={animation=animation},match={info=MATCH_INFO_DEFAULT},motion={warp=POSE_WARP_PROFILE_DEFAULT}}
}

character_check :: proc(set:Character_Set) -> bool {
    clipless:=len(set.match.clips)+len(set.actions.actions)+len(set.actions.layers)+len(set.spaces)==0
    if !chooser_check(set.chooser) {return false}
    if len(set.chooser)>0 {
        for &row in set.chooser {
            if row.library=={} && set.info.animation=={} ||
                row.target==.Database && len(set.match.clips)==0 ||
                row.target==.Space && character_space(set,row.space)<0 {return false}
        }
        ids:[ANIMATION_SOURCES]base.Asset_Id
        count:=0
        if !source_id_add(&ids,&count,character_primary(set,{})) ||
            !character_sources_add(set,{},&ids,&count) {return false}
    }
    if set.info.animation=={} && !clipless || !match_check(set.match) || !action_profile_check(set.actions) || !motion_profile_check(set.motion) || !pose_profile_check(set.pose) || !marker_cues_check(set.cues) {return false}
    if len(set.spaces)>STACK_LAYERS || len(set.space_samples)>lib.BLEND_MAX_SAMPLES*len(set.spaces) {return false}
    for &space,i in set.spaces {
        first,count:=character_space_samples(set,i)
        if count==0 || !blend_definition_check(space,set.space_samples[first:][:count]) {return false}
        for &previous in set.spaces[:i] {if previous.name==space.name {return false}}
    }
    for sample,i in set.space_samples {if int(sample.space)>=len(set.spaces) || i>0 && sample.space<set.space_samples[i-1].space {return false}}
    for &layer in set.actions.layers {if layer.space[0]!=0 && character_space(set,layer.space)<0 {return false}}
    return true
}
// The space of a set of that name; -1 for none.
character_space :: proc(set:Character_Set,name:[32]u8) -> int {
    for &space,i in set.spaces {if space.name==name {return i}}
    return -1
}
// Where the samples of space index are in space_samples.
character_space_samples :: proc(set:Character_Set,index:int) -> (first,count:int) {
    for sample,i in set.space_samples {
        if int(sample.space)<index {continue}
        if int(sample.space)>index {break}
        if count==0 {first=i}
        count+=1
    }
    return
}

character_document :: proc(doc:^asset.Document,types:^asset.Types,id:base.Asset_Id,set:Character_Set,allocator:=context.allocator) -> asset.Error {
    if !character_check(set) {return .Invalid}
    asset.document_init(doc,CHARACTER_KIND,id,allocator);doc.kind_version=CHARACTER_VERSION
    error:=character_tables(doc,types,set)
    if error!=.None {asset.document_destroy(doc)}
    return error
}
@(private)
character_tables :: proc(doc:^asset.Document,types:^asset.Types,set:Character_Set) -> asset.Error {
    info,locomotion,warp,grounding:=set.info,set.match.info,set.motion.warp,set.pose.grounding.definition
    pose:=set.pose
    asset.document_put_row(doc,types,"info",&info) or_return
    asset.document_put_row(doc,types,"match",&locomotion) or_return
    asset.document_put(doc,types,"clips",set.match.clips) or_return
    asset.document_put(doc,types,"spans",set.match.spans) or_return
    asset.document_put(doc,types,"libraries",set.match.libraries) or_return
    if len(set.chooser)>0 {asset.document_put(doc,types,"chooser",set.chooser) or_return}
    if len(set.actions.span_suppressions)>0 {
        asset.document_put(doc,types,"span_suppressions",set.actions.span_suppressions) or_return
    }
    if len(set.actions.masks)>0 {asset.document_put(doc,types,"masks",set.actions.masks) or_return}
    asset.document_put(doc,types,"layers",set.actions.layers) or_return
    asset.document_put(doc,types,"actions",set.actions.actions) or_return
    asset.document_put(doc,types,"sections",set.actions.sections) or_return
    asset.document_put(doc,types,"spaces",set.spaces) or_return
    asset.document_put(doc,types,"space_samples",set.space_samples) or_return
    asset.document_put_row(doc,types,"warp",&warp) or_return
    asset.document_put(doc,types,"windows",set.motion.windows) or_return
    asset.document_put(doc,types,"ik",pose.ik) or_return
    asset.document_put(doc,types,"look",pose.look) or_return
    asset.document_put(doc,types,"limits",pose.limits) or_return
    asset.document_put_row(doc,types,"grounding",&grounding) or_return
    asset.document_put(doc,types,"grounding_legs",pose.grounding.legs) or_return
    asset.document_put(doc,types,"twist",pose.twist) or_return
    character_dynamics_write(doc,types,pose.dynamics) or_return
    asset.document_put(doc,types,"dynamics_colliders",pose.dynamics_colliders) or_return
    character_multi_write(doc,types,pose.multi_ik) or_return
    asset.document_put(doc,types,"spline_ik",pose.spline_ik) or_return
    if len(pose.correctives)>0 {asset.document_put(doc,types,"correctives",pose.correctives) or_return}
    asset.document_put(doc,types,"follow",pose.follow) or_return
    asset.document_put(doc,types,"curve_poses",pose.curve_poses) or_return
    asset.document_put(doc,types,"cues",set.cues) or_return
    return .None
}
@(private)
Bone_Dynamics_Row :: struct {definition:Bone_Dynamics_Definition,roots,tips,excluded:u8}

@(private)
character_dynamics_write :: proc(doc:^asset.Document,types:^asset.Types,
    configs:[]Bone_Dynamics) -> asset.Error {
    rows,error:=make([]Bone_Dynamics_Row,len(configs),doc.allocator)
    if error!=nil {return .Out_Of_Memory}
    defer delete(rows,doc.allocator)
    bones:=make([dynamic]Bone_Ref,doc.allocator)
    defer delete(bones)
    for &config,i in configs {
        rows[i]={config.definition,u8(len(config.roots)),u8(len(config.tips)),u8(len(config.excluded))}
        for list in ([3][]Bone_Ref{config.roots,config.tips,config.excluded}) {
            if append(&bones,..list)!=len(list) {return .Out_Of_Memory}
        }
    }
    asset.document_put(doc,types,"bone_dynamics",rows) or_return
    asset.document_put(doc,types,"dynamics_bones",bones[:]) or_return
    return .None
}

@(private)
character_dynamics_read :: proc(file:^asset.Asset,types:^asset.Types) -> (
    configs:[]Bone_Dynamics,error:asset.Error,
) {
    rows:=asset.asset_rows(file,types,"bone_dynamics","",Bone_Dynamics_Row) or_return
    bones:=asset.asset_rows(file,types,"dynamics_bones","",Bone_Ref) or_return
    if len(rows)>POSE_CONSTRAINTS {return nil,.Corrupt}
    block:=asset.asset_alloc(file,len(rows)*size_of(Bone_Dynamics),align_of(Bone_Dynamics)) or_return
    configs=mem.slice_data_cast([]Bone_Dynamics,block)
    for row,i in rows {
        a:=int(row.roots)
        b:=a+int(row.tips)
        end:=b+int(row.excluded)
        if end>len(bones) {return nil,.Corrupt}
        configs[i]={definition=row.definition,roots=bones[:a],tips=bones[a:b],excluded=bones[b:end]}
        bones=bones[end:]
    }
    if len(bones)!=0 {return nil,.Corrupt}
    return configs,.None
}

@(private)
Multi_IK_Row :: struct {definition:Multi_IK_Definition,joints,effectors:u8}

@(private)
character_multi_write :: proc(doc:^asset.Document,types:^asset.Types,configs:[]Multi_IK_Constraint) -> asset.Error {
    rows,error:=make([]Multi_IK_Row,len(configs),doc.allocator)
    if error!=nil {return .Out_Of_Memory}
    defer delete(rows,doc.allocator)
    joints:=make([dynamic]Multi_IK_Joint,doc.allocator)
    effectors:=make([dynamic]Multi_IK_Effector,doc.allocator)
    defer {delete(joints);delete(effectors)}
    for config,i in configs {
        rows[i]={definition=config.definition,joints=u8(len(config.joints)),effectors=u8(len(config.effectors))}
        if append(&joints,..config.joints)!=len(config.joints) || append(&effectors,..config.effectors)!=len(config.effectors) {return .Out_Of_Memory}
    }
    asset.document_put(doc,types,"multi_ik",rows) or_return
    asset.document_put(doc,types,"multi_ik_joints",joints[:]) or_return
    asset.document_put(doc,types,"multi_ik_effectors",effectors[:]) or_return
    return .None
}

@(private)
character_multi_read :: proc(file:^asset.Asset,types:^asset.Types) -> (configs:[]Multi_IK_Constraint,error:asset.Error) {
    rows:=asset.asset_rows(file,types,"multi_ik","",Multi_IK_Row) or_return
    joints:=asset.asset_rows(file,types,"multi_ik_joints","",Multi_IK_Joint) or_return
    effectors:=asset.asset_rows(file,types,"multi_ik_effectors","",Multi_IK_Effector) or_return
    if len(rows)>POSE_CONSTRAINTS {return nil,.Corrupt}
    block:=asset.asset_alloc(file,len(rows)*size_of(Multi_IK_Constraint),align_of(Multi_IK_Constraint)) or_return
    configs=mem.slice_data_cast([]Multi_IK_Constraint,block)
    for row,i in rows {
        n,m:=int(row.joints),int(row.effectors)
        if n>len(joints) || m>len(effectors) {return nil,.Corrupt}
        configs[i]={definition=row.definition,joints=joints[:n],effectors=effectors[:m]}
        joints,effectors=joints[n:],effectors[m:]
    }
    if len(joints)!=0 || len(effectors)!=0 {return nil,.Corrupt}
    return configs,.None
}

character_save :: proc(path:string,types:^asset.Types,id:base.Asset_Id,set:Character_Set,allocator:=context.allocator) -> asset.Error {
    doc:asset.Document
    character_document(&doc,types,id,set,allocator) or_return
    defer asset.document_destroy(&doc)
    return asset.document_save(&doc,path)
}
// The set of an open file: its tables are views into the file, valid while it stays open.
character_view :: proc(file:^asset.Asset,types:^asset.Types) -> (set:Character_Set,error:asset.Error) {
    asset.kind_check(file,CHARACTER_KIND,CHARACTER_VERSION) or_return
    set.info=(asset.asset_row(file,types,"info",Character_Info) or_return)^
    set.match.info=(asset.asset_row(file,types,"match",Match_Info) or_return)^
    set.match.clips=asset.asset_rows(file,types,"clips","",Match_Source) or_return
    set.match.spans=asset.asset_rows(file,types,"spans","",Match_Span) or_return
    set.match.libraries=asset.asset_rows(file,types,"libraries","",Match_Library) or_return
    if _,found:=asset.asset_table(file,"chooser");found {
        set.chooser=asset.asset_rows(file,types,"chooser","",Chooser_Row,whole=true) or_return
    }
    if _,found:=asset.asset_table(file,"span_suppressions");found {
        set.actions.span_suppressions=asset.asset_rows(file,types,"span_suppressions","",
            Action_Span_Suppression) or_return
    }
    if _,found:=asset.asset_table(file,"masks");found {set.actions.masks=asset.asset_rows(file,types,"masks","",Mask_Branch) or_return}
    set.actions.layers=asset.asset_rows(file,types,"layers","",Stack_Layer) or_return
    set.actions.actions=asset.asset_rows(file,types,"actions","",Action_Definition) or_return
    set.actions.sections=asset.asset_rows(file,types,"sections","",Action_Section) or_return
    set.spaces=asset.asset_rows(file,types,"spaces","",Blend_Info) or_return
    set.space_samples=asset.asset_rows(file,types,"space_samples","",Blend_Sample) or_return
    set.motion.warp=(asset.asset_row(file,types,"warp",Pose_Warp_Profile) or_return)^
    set.motion.windows=asset.asset_rows(file,types,"windows","",Motion_Window,whole=true) or_return
    pose:=&set.pose
    pose.ik=asset.asset_rows(file,types,"ik","",IK_Constraint) or_return
    pose.look=asset.asset_rows(file,types,"look","",Look_Constraint) or_return
    pose.limits=asset.asset_rows(file,types,"limits","",Rotation_Constraint) or_return
    pose.grounding.definition=(asset.asset_row(file,types,"grounding",Grounding_Definition) or_return)^
    pose.grounding.legs=asset.asset_rows(file,types,"grounding_legs","",Grounded_Leg) or_return
    pose.twist=asset.asset_rows(file,types,"twist","",Twist_Constraint) or_return
    pose.dynamics=character_dynamics_read(file,types) or_return
    pose.dynamics_colliders=asset.asset_rows(file,types,"dynamics_colliders","",Bone_Dynamics_Collider) or_return
    pose.multi_ik=character_multi_read(file,types) or_return
    pose.spline_ik=asset.asset_rows(file,types,"spline_ik","",Spline_IK_Constraint) or_return
    if _,found:=asset.asset_table(file,"correctives");found {
        pose.correctives=asset.asset_rows(file,types,"correctives","",Pose_Corrective) or_return
    }
    pose.follow=asset.asset_rows(file,types,"follow","",Follow_Constraint) or_return
    pose.curve_poses=asset.asset_rows(file,types,"curve_poses","",Curve_Pose) or_return
    set.cues=asset.asset_rows(file,types,"cues","",Marker_Cue) or_return
    if !character_check(set) {return {},.Corrupt}
    return set,.None
}

// A space of a set made ready to sample: its places normalized and triangulated, the names of the
// clips of its samples and of its axes (base.name_hash).
Space_Level :: struct {at:f32,first:int,space:lib.Blend_Space}
Space_Ready :: struct {levels:[SPACE_LEVELS]Space_Level,level_count:int,first:int,names:[]u64,axis_names:[3]Parameter_Name,allocator:mem.Allocator}
// samples: those of the space alone, already checked. What it returns with a failure is freed by the caller too.
space_ready_make :: proc(info:Blend_Info,samples:[]Blend_Sample,allocator:mem.Allocator) -> (ready:Space_Ready,failure:lib.Blend_Error) {
    if len(samples)==0 || len(samples)>lib.BLEND_MAX_SAMPLES {return ready,.Invalid}
    names,named:=make([]u64,len(samples),allocator)
    if named!=nil {return ready,.Out_Of_Memory}
    ready.names,ready.allocator=names,allocator
    points:[lib.BLEND_MAX_SAMPLES]mm.Vec2
    for &sample,k in samples {points[k]=blend_position(info,sample.position);names[k]=base.name_hash(base.text_get(sample.clip[:]))}
    for from:=0;from<len(samples); {
        to:=from+1
        for to<len(samples) && samples[to].level==samples[from].level {to+=1}
        if ready.level_count==SPACE_LEVELS {return ready,.Invalid}
        space:=lib.blend_space_prepare(points[from:to],info.dimension,allocator,&failure) or_else {}
        if failure!=.None {return}
        ready.levels[ready.level_count]={samples[from].level,from,space}
        ready.level_count+=1
        from=to
    }
    axes:=space_axes(info)
    for &axis,a in axes {ready.axis_names[a]=parameter_name(base.text_get(axis.name[:]))}
    return
}
space_ready_free :: proc(ready:^Space_Ready) {
    for &level in ready.levels[:ready.level_count] {lib.blend_space_destroy(&level.space)}
    if ready.allocator.procedure!=nil {delete(ready.names,ready.allocator)}
    ready^={}
}
// A database built for a library and a skeleton, with its turned clips.
@(private)
Match_Built :: struct {key:[8]u64,database:lib.Match_Database,error:lib.Match_Build_Error,fault:Match_Fault,span:Match_Span_Fault,turned:Match_Turned}
MATCH_TURNED :: 8
// The names of the turned clips of a database (lib.Match_Range), once each: count of them in names,
// and more when others did not fit.
Match_Turned :: struct {names:[MATCH_TURNED][asset.ANIMATION_NAME_CAPACITY]u8,count:int,more:bool}
// What a set reads into while it is the asset: the open file its tables are views into, its
// spaces ready to sample, its cues by the hashes of their names (one per row of set.cues) and
// the motion matching databases built for it.
Character_Content :: struct {
    id:base.Asset_Id,checked,revision:u64,stamp:[2]i64,valid:bool,error:asset.Error,
    file:asset.Asset,
    set:Character_Set,
    filter_names:[]Chooser_Filter_Names,
    spaces:[]Space_Ready,
    cues:[]Cue_Ready,
    databases:[dynamic]Match_Built,
}
@(storage,life="host",shared,replay_driver="cache")
Character_Assets :: struct {allocator:mem.Allocator,contents:[dynamic]Character_Content}
character_assets_free :: proc(cache:^Character_Assets) {
    context.allocator=cache.allocator if cache.allocator.procedure!=nil else context.allocator
    for &content in cache.contents {character_content_release(&content)}
    delete(cache.contents);cache^={}
}
@(private)
character_content_release :: proc(content:^Character_Content) {
    for &ready in content.spaces {space_ready_free(&ready)}
    delete(content.spaces)
    delete(content.cues)
    delete(content.filter_names)
    for &built in content.databases {lib.match_database_free(&built.database)}
    delete(content.databases)
    asset.asset_close(&content.file)
    content.file,content.set,content.spaces,content.cues,content.databases={},{},nil,nil,nil
    content.filter_names=nil
}

// The set id names, read again when its file changes; nil while it cannot be read (content_error
// says why). hint: where it was found the last time, kept by the caller.
character_content :: proc(cache:^Character_Assets,assets:^host.Assets,allocator:runtime.Allocator,id:base.Asset_Id,hint:^i32=nil) -> ^Character_Content {
    if cache==nil || assets==nil || id=={} {return nil}
    if cache.allocator.procedure==nil {cache.allocator=allocator}
    context.allocator=cache.allocator
    row:=int(hint^)-1 if hint!=nil else -1
    if row<0 || row>=len(cache.contents) || cache.contents[row].id!=id {row=-1;for &content,i in cache.contents {if content.id==id {row=i;break}}}
    if row<0 {row=len(cache.contents);if !program_array_reserve(&cache.contents,row+1) || append(&cache.contents,Character_Content{id=id})!=1 {return nil}}
    if hint!=nil {hint^=i32(row+1)}
    content:=&cache.contents[row]
    if content.checked==assets_stamp(assets) {return content if content.valid else nil}
    record,found:=asset.registry_find(&assets.registry,id)
    stamp:=[2]i64{}
    if found {stamp={record.size,record.time}}
    if content.checked!=0 && stamp==content.stamp {content.checked=assets_stamp(assets);return content if content.valid else nil}
    // Without memory for the new version the old one stays, and the next call reads it again.
    next:=Character_Content{id=id}
    error:=asset.Error.Not_Found
    if found {error=character_read(&next,assets,cache.allocator,id)}
    if error!=.None {character_content_release(&next)}
    if error==.Out_Of_Memory || error==.Not_Here {content.error,content.checked=error,0;return nil}
    revision:=content.revision
    character_content_release(content)
    content^=next
    content.error,content.valid=error,error==.None
    content.stamp,content.revision,content.checked=stamp,revision+1,assets_stamp(assets)
    return content if content.valid else nil
}
@(private)
character_read :: proc(content:^Character_Content,assets:^host.Assets,allocator:runtime.Allocator,id:base.Asset_Id) -> asset.Error {
    host.assets_file(assets,id,CHARACTER_KIND,&content.file) or_return
    content.set=character_view(&content.file,&assets.types) or_return
    set:=content.set
    filter_names,names_error:=make([]Chooser_Filter_Names,len(set.chooser),allocator)
    if names_error!=nil {return .Out_Of_Memory}
    content.filter_names=filter_names
    for &row,i in set.chooser {
        for &filter,j in row.filters {
            filter_names[i][j]=parameter_name(base.text_get(filter.name[:]))
        }
    }
    spaces,error:=make([]Space_Ready,len(set.spaces),allocator)
    if error!=nil {return .Out_Of_Memory}
    content.spaces=spaces
    cues,cued:=make([]Cue_Ready,len(set.cues),allocator)
    if cued!=nil {return .Out_Of_Memory}
    content.cues=cues
    marker_cues_ready(set.cues,cues)
    for &space,i in set.spaces {
        ready:=&content.spaces[i]
        first,count:=character_space_samples(set,i)
        made,failure:=space_ready_make(space,set.space_samples[first:][:count],allocator)
        ready^=made
        ready.first=first
        if failure!=.None {return .Out_Of_Memory if failure==.Out_Of_Memory else .Corrupt}
    }
    return .None
}

// Whether what a set plays follows the body: a rig of one is told what its body does (match_goal).
character_follows :: proc "contextless" (set:Character_Set) -> bool {return len(set.match.clips)+len(set.chooser)+len(set.spaces)>0}

// The .character an Animation plays: its asset when it is one.
animation_character :: proc(assets:^host.Assets,animation:Animation) -> base.Asset_Id {
    if assets==nil || animation.asset=={} {return {}}
    record,found:=asset.registry_find(&assets.registry,animation.asset)
    return animation.asset if found && record.kind==CHARACTER_KIND else {}
}
// The content of a set already read, without reading it again: nil when it is not valid.
character_cached :: proc(cache:core.Ref(Character_Assets),id:base.Asset_Id,hint:^i32=nil) -> ^Character_Content {
    if cache.ptr==nil || id=={} {return nil}
    row:=int(hint^)-1 if hint!=nil else -1
    if row<0 || row>=len(cache.contents) || cache.contents[row].id!=id {row=-1;for &content,i in cache.contents {if content.id==id {row=i;break}}}
    if row<0 || !cache.contents[row].valid {return nil}
    if hint!=nil {hint^=i32(row+1)}
    return &cache.contents[row]
}
