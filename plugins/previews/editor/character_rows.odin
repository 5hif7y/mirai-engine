package previews_editor

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "mirai:core"
import anim "mirai:std/anim"
import "mirai:std/base"
import "mirai:ui"
import eanim "plugins:animation/runtime"

// The tables of a .character as the lists its document edits: rows of any type that are added,
// taken out and moved, while what names a row by its index or its name keeps naming it.

// Those from Section on belong to a row of another part, which their first field, a u16, says.
Character_Part :: enum u8 {Rule,Search,Action,Layer,Mask,Space,Cue,Window,Span,Library,Section,Release,Sample}
PARTS_LISTED :: [?]Character_Part{.Rule,.Search,.Action,.Layer,.Mask,.Space,.Cue,.Window,.Span,.Library}

Part_Info :: struct {
    title,one:string, // of the list, and of a row of it
    icon:ui.Icon,
    capacity:int,
    ordered:bool, // the order of its rows says something: which goes first, what is over what
    needs:string, // what a row lacks when the set does not take it
}
PART_INFO :: [Character_Part]Part_Info{
    .Rule={"Clip rules","Rule",.Filter,eanim.CHOOSER_CAPACITY,true,"it needs a clip, a space or searched clips to play, a speed over 0, and filters whose least is under their most; one row is the fallback, without modes or filters"},
    .Search={"Searched clips","Searched clip",.Target,eanim.MATCH_CLIPS,false,"it needs a clip no other row has and at least one mode"},
    .Action={"Actions","Action",.Lightning,eanim.ACTION_CAPACITY,true,"it needs a name no other action has, a clip, a speed and an exit over 0; one with root motion plays over the whole body or in a layer of the whole pose"},
    .Layer={"Layers","Layer",.Layers,eanim.STACK_LAYERS,true,"it needs a name no other layer has, and a clip or a space, not both"},
    .Mask={"Masks","Mask branch",.Split,eanim.MASK_ROWS,false,"it needs a name and a bone"},
    .Space={"Spaces","Space",.Axis,eanim.STACK_LAYERS,false,"it needs a name no other space has, axes with names of their own whose least is under their most, and samples inside them"},
    .Cue={"Cues","Cue",.Sound,eanim.CHARACTER_CUES,false,"it needs a marker no other cue has, and at a bone or a socket, its name"},
    .Window={"Warp windows","Warp window",.Move,eanim.MOTION_WINDOWS,false,"it needs a span no other window has, and to warp the translation or the rotation"},
    .Span={"Search spans","Search span",.Rows,eanim.MATCH_SPANS,false,"it needs a span no other row has"},
    .Library={"Other libraries","Library",.Rotate,eanim.MATCH_LIBRARIES,false,"it needs an animation no other row has"},
    .Section={"Sections","Section",.Rows,eanim.ACTION_ROWS,false,"it needs a span no other section of its action has"},
    .Release={"Releases","Release",.Split,eanim.ACTION_ROWS,false,"it needs a span no other release of its action has, and what it lets go"},
    .Sample={"Samples","Sample",.Dot,anim.BLEND_MAX_SAMPLES*eanim.STACK_LAYERS,false,"it needs a clip and a place inside the axes of its space"},
}

// A row of the set; row -1: the set itself.
Character_Pick :: struct {part:Character_Part,row:int}

part_owner :: proc(part:Character_Part) -> (owner:Character_Part,owned:bool) {
    #partial switch part {
    case .Section,.Release: return .Action,true
    case .Sample:           return .Space,true
    }
    return
}

// The rows of a part, and their type.
part_rows :: proc(set:^eanim.Character_Set,part:Character_Part) -> (rows:^runtime.Raw_Slice,type:^runtime.Type_Info) {
    of :: proc(rows:^[]$T) -> (^runtime.Raw_Slice,^runtime.Type_Info) {return (^runtime.Raw_Slice)(rows),type_info_of(T)}
    switch part {
    case .Rule:    return of(&set.chooser)
    case .Search:  return of(&set.match.clips)
    case .Action:  return of(&set.actions.actions)
    case .Layer:   return of(&set.actions.layers)
    case .Mask:    return of(&set.actions.masks)
    case .Space:   return of(&set.spaces)
    case .Cue:     return of(&set.cues)
    case .Window:  return of(&set.motion.windows)
    case .Span:    return of(&set.match.spans)
    case .Library: return of(&set.match.libraries)
    case .Section: return of(&set.actions.sections)
    case .Release: return of(&set.actions.span_suppressions)
    case .Sample:  return of(&set.space_samples)
    }
    return
}

part_row :: proc(set:^eanim.Character_Set,part:Character_Part,row:int) -> rawptr {
    rows,type:=part_rows(set,part)
    if row<0 || row>=rows.len {return nil}
    return rawptr(uintptr(rows.data)+uintptr(row*type.size))
}

// The row an owned row belongs to.
row_owner :: proc(set:^eanim.Character_Set,part:Character_Part,row:int) -> ^u16 {return (^u16)(part_row(set,part,row))}

// The text that names a row in its list.
row_name :: proc(set:^eanim.Character_Set,part:Character_Part,row:int) -> []u8 {
    if part_row(set,part,row)==nil {return nil}
    switch part {
    case .Rule:    return set.chooser[row].clip[:] if set.chooser[row].target!=.Space else set.chooser[row].space[:]
    case .Search:  return set.match.clips[row].clip[:]
    case .Action:  return set.actions.actions[row].name[:]
    case .Layer:   return set.actions.layers[row].name[:]
    case .Mask:    return set.actions.masks[row].mask[:]
    case .Space:   return set.spaces[row].name[:]
    case .Cue:     return set.cues[row].marker[:]
    case .Window:  return set.motion.windows[row].name[:]
    case .Span:    return set.match.spans[row].name[:]
    case .Section: return set.actions.sections[row].name[:]
    case .Release: return set.actions.span_suppressions[row].span[:]
    case .Sample:  return set.space_samples[row].clip[:]
    case .Library:
    }
    return nil
}

// Puts a row at an index, moving those after it. False without room or memory.
row_insert :: proc(set:^eanim.Character_Set,part:Character_Part,at:int,value:rawptr,allocator:runtime.Allocator) -> bool {
    info:=PART_INFO
    rows,type:=part_rows(set,part)
    if at<0 || at>rows.len || rows.len>=info[part].capacity {return false}
    grown,error:=mem.alloc_bytes((rows.len+1)*type.size,type.align,allocator)
    if error!=nil {return false}
    before:=at*type.size
    mem.copy(raw_data(grown),rows.data,before)
    mem.copy(&grown[before],value,type.size)
    if at<rows.len {mem.copy(&grown[before+type.size],rawptr(uintptr(rows.data)+uintptr(before)),(rows.len-at)*type.size)}
    rows^={raw_data(grown),rows.len+1}
    for part_owned in Character_Part {
        if owner,owned:=part_owner(part_owned);!owned || owner!=part {continue}
        list,_:=part_rows(set,part_owned)
        for i in 0..<list.len {if owner:=row_owner(set,part_owned,i);int(owner^)>=at {owner^+=1}}
    }
    if part==.Section {
        for &section,i in set.actions.sections {if i!=at && int(section.next)>=at {section.next+=1}}
    }
    return true
}

// Takes a row out, with the rows that belong to it.
row_remove :: proc(set:^eanim.Character_Set,part:Character_Part,at:int) {
    rows,type:=part_rows(set,part)
    if at<0 || at>=rows.len {return}
    if at<rows.len-1 {mem.copy(part_row(set,part,at),part_row(set,part,at+1),(rows.len-1-at)*type.size)}
    rows.len-=1
    for part_owned in Character_Part {
        if owner,owned:=part_owner(part_owned);!owned || owner!=part {continue}
        list,_:=part_rows(set,part_owned)
        for i:=list.len-1;i>=0;i-=1 {
            owner:=row_owner(set,part_owned,i)
            if int(owner^)==at {row_remove(set,part_owned,i)} else if int(owner^)>at {owner^-=1}
        }
    }
    if part==.Section {
        for &section in set.actions.sections {
            if int(section.next)==at {section.next=-1} else if int(section.next)>at {section.next-=1}
        }
    }
}

// Exchanges a row with the one before it.
row_raise :: proc(set:^eanim.Character_Set,part:Character_Part,at:int) -> bool {
    rows,type:=part_rows(set,part)
    if at<1 || at>=rows.len {return false}
    slice.ptr_swap_non_overlapping(part_row(set,part,at),part_row(set,part,at-1),type.size)
    for part_owned in Character_Part {
        if owner,owned:=part_owner(part_owned);!owned || owner!=part {continue}
        list,_:=part_rows(set,part_owned)
        for i in 0..<list.len {
            owner:=row_owner(set,part_owned,i)
            if int(owner^)==at {owner^=u16(at-1)} else if int(owner^)==at-1 {owner^=u16(at)}
        }
    }
    return true
}

// What a new row starts with, from the assets of the set.
Row_Seeds :: struct {clip,marker,span:string,bone:eanim.Bone_Ref,mode:u32}

// Adds a row of a part after one of them (-1: at the end), owned by a row of its owner. The index
// it has, -1 when there is no room or, in problem, nothing to make it with.
row_add :: proc(set:^eanim.Character_Set,part:Character_Part,after,owner:int,seeds:Row_Seeds,allocator:runtime.Allocator) -> (row:int,problem:string) {
    rows,type:=part_rows(set,part)
    at:=after+1 if after>=0 && after<rows.len else rows.len
    value,error:=mem.alloc_bytes(type.size,type.align,context.temp_allocator)
    if error!=nil {return -1,"No memory for another row"}
    free_name :: proc(set:^eanim.Character_Set,part:Character_Part,text:[]u8,name:string) {
        rows,_:=part_rows(set,part)
        tried:=name
        for n:=2;;n+=1 {
            taken:=false
            for i in 0..<rows.len {if base.text_get(row_name(set,part,i))==tried {taken=true;break}}
            if !taken {break}
            tried=fmt.tprintf("%s_%d",name,n)
        }
        base.text_set(text,tried)
    }
    p:=raw_data(value)
    #partial switch part {
    case .Rule,.Search,.Action,.Sample: if seeds.clip=="" {return -1,"Give the character an animation with clips first"}
    case .Space: if seeds.clip=="" {return -1,"Give the character an animation with clips first"}
    case .Cue: if seeds.marker=="" {return -1,"No clip has a marker left for a cue: add one in the time strip"}
    case .Window,.Span,.Section,.Release: if seeds.span=="" {return -1,"No span is left for it: a span is a marker with a duration"}
    case .Mask: if seeds.bone=={} {return -1,"The animation has no skeleton whose bones a mask could name"}
    }
    switch part {
    case .Rule:
        rule:=(^eanim.Chooser_Row)(p)
        rule^=eanim.CHOOSER_ROW_DEFAULT
        rule.target=.Clip
        base.text_set(rule.clip[:],seeds.clip)
    case .Search:
        clip:=(^eanim.Match_Source)(p)
        clip.modes,clip.loop=seeds.mode,true
        base.text_set(clip.clip[:],seeds.clip)
    case .Action:
        action:=(^eanim.Action_Definition)(p)
        action^=eanim.ACTION_DEFINITION_DEFAULT
        free_name(set,part,action.name[:],seeds.clip)
        base.text_set(action.clip[:],seeds.clip)
    case .Layer:
        layer:=(^eanim.Stack_Layer)(p)
        layer^=eanim.STACK_LAYER_DEFAULT
        free_name(set,part,layer.name[:],"layer")
    case .Mask:
        mask:=(^eanim.Mask_Branch)(p)
        name:="mask"
        if after>=0 && after<rows.len {name=base.text_get(row_name(set,part,after))}
        base.text_set(mask.mask[:],name)
        mask.bone=seeds.bone
    case .Space:
        space:=(^eanim.Blend_Info)(p)
        free_name(set,part,space.name[:],"space")
        base.text_set(space.x.name[:],"speed")
        base.text_set(space.y.name[:],"angle")
        space.x.max,space.y.max=5,1
    case .Cue:     base.text_set((^eanim.Marker_Cue)(p).marker[:],seeds.marker)
    case .Window:
        (^eanim.Motion_Window)(p)^=eanim.MOTION_WINDOW_DEFAULT
        base.text_set((^eanim.Motion_Window)(p).name[:],seeds.span)
    case .Span:    base.text_set((^eanim.Match_Span)(p).name[:],seeds.span)
    case .Library:
    case .Section:
        section:=(^eanim.Action_Section)(p)
        section.action,section.next=u16(owner),-1
        base.text_set(section.name[:],seeds.span)
    case .Release:
        release:=(^eanim.Action_Span_Suppression)(p)
        release.action,release.suppress_layers=u16(owner),{.Layers}
        base.text_set(release.span[:],seeds.span)
    case .Sample:
        sample:=(^eanim.Blend_Sample)(p)
        sample.space,sample.speed=u16(owner),1
        space:=set.spaces[owner]
        sample.position,sample.level={space.x.min,space.y.min if space.dimension==.Two else 0},space.levels.min if space.levels.name[0]!=0 else 0
        base.text_set(sample.clip[:],seeds.clip)
        // The samples go in the order of their spaces, and of their levels in each.
        at=0
        for at<len(set.space_samples) && int(set.space_samples[at].space)<owner {at+=1}
    }
    if !row_insert(set,part,at,p,allocator) {return -1,"The character holds no more of them"}
    if part==.Space {
        if _,problem=row_add(set,.Sample,-1,at,seeds,allocator);problem!="" {row_remove(set,part,at);return -1,problem}
    }
    return at,""
}

// After a field of a row changed from before: what no longer applies goes, what another row called by
// its old name follows it, and what it now needs starts with something.
row_settle :: proc(set:^eanim.Character_Set,part:Character_Part,row:int,before:rawptr,seeds:Row_Seeds) {
    #partial switch part {
    case .Rule:
        rule:=&set.chooser[row]
        if rule.target!=.Clip {rule.clip={}} else if rule.clip=={} {base.text_set(rule.clip[:],seeds.clip)}
        if rule.target!=.Space {rule.space={}} else if rule.space=={} && len(set.spaces)>0 {rule.space=set.spaces[0].name}
        if rule.target!=.Database {rule.search=0}
        if rule.fallback {
            rule.filters,rule.modes={},0
            for &other,i in set.chooser {if i!=row {other.fallback=false}}
        }
    case .Search:
        clip,was:=&set.match.clips[row],(^eanim.Match_Source)(before)
        if clip.entry && clip.loop {if was.entry {clip.entry=false} else {clip.loop=false}}
    case .Action:
        action:=&set.actions.actions[row]
        if action.layer=={} {action.mask,action.yields={},false} else {action.keep_layers={}}
        if action.root_motion==.None {action.body_move=.None}
        if action.body_move==.None {action.body_vertical,action.no_collide=false,false}
    case .Layer:
        layer,was:=&set.actions.layers[row],(^eanim.Stack_Layer)(before)
        if layer.clip!={} && layer.space!={} {if was.clip!={} {layer.clip={}} else {layer.space={}}}
        if layer.clip=={} {layer.animation,layer.sync={},false}
        if layer.name!=was.name && layer.name!={} {
            for &action in set.actions.actions {if action.layer==was.name {action.layer=layer.name}}
        }
    case .Space:
        space,was:=&set.spaces[row],(^eanim.Blend_Info)(before)
        if space.name!=was.name && space.name!={} {
            for &rule in set.chooser {if rule.space==was.name {rule.space=space.name}}
            for &layer in set.actions.layers {if layer.space==was.name {layer.space=space.name}}
        }
    case .Sample:
        // The samples of a space go by their level.
        slice.stable_sort_by(set.space_samples,proc(a,b:eanim.Blend_Sample) -> bool {return a.level<b.level if a.space==b.space else a.space<b.space})
    case .Cue:
        if set.cues[row].anchor==.Entity {set.cues[row].at={}}
    }
}

// Whether a field of a row says something with what the rest of the row says; the owner of a row is
// never one.
row_field_shown :: proc(set:^eanim.Character_Set,part:Character_Part,row:int,name:string) -> bool {
    #partial switch part {
    case .Rule:
        rule:=&set.chooser[row]
        switch name {
        case "clip","loop":     return rule.target==.Clip
        case "space":           return rule.target==.Space
        case "search":          return rule.target==.Database
        case "speed":           return rule.target!=.Database
        case "modes":           return !rule.fallback
        case "filters":         return false // character_filters
        }
    case .Action:
        action:=&set.actions.actions[row]
        switch name {
        case "mask","yields":              return action.layer!={}
        case "keep_layers":                return false // character_keep
        case "body_move":                  return action.root_motion!=.None
        case "body_vertical","no_collide": return action.body_move!=.None
        }
    case .Layer:
        layer:=&set.actions.layers[row]
        switch name {
        case "animation","sync":            return layer.clip!={}
        case "reference","reference_clip":  return layer.mode==.Additive
        }
    case .Cue:     if name=="at" {return set.cues[row].anchor!=.Entity}
    case .Section: return name!="action" && name!="next"
    case .Release: return name!="action"
    case .Sample:  return name!="space" && (name!="level" || set.spaces[set.space_samples[row].space].levels.name[0]!=0)
    }
    return true
}

// The line of a row in its list: what it is, and what tells it apart from the others.
row_text :: proc(set:^eanim.Character_Set,modes:[]string,part:Character_Part,row:int) -> (label,detail:string) {
    label=base.text_get(row_name(set,part,row))
    named :: proc(modes:[]string,bits:u32) -> string {
        parts:=make([dynamic]string,context.temp_allocator)
        for mode,bit in modes {if mode!="" && bits&(1<<u32(bit))!=0 {append(&parts,mode)}}
        return strings.join(parts[:],", ",context.temp_allocator)
    }
    switch part {
    case .Rule:
        rule:=&set.chooser[row]
        if rule.target==.Database {label="Search the clips"}
        if rule.fallback {return label,"Otherwise"}
        parts:=make([dynamic]string,context.temp_allocator)
        if text:=named(modes,rule.modes);text!="" {append(&parts,text)}
        for &f in rule.filters {
            if f.name=={} {continue}
            name:=base.text_get(f.name[:])
            switch {
            case f.min_open && f.max_open: append(&parts,name)
            case f.min_open:               append(&parts,fmt.tprintf("%s up to %.4g",name,f.max))
            case f.max_open:               append(&parts,fmt.tprintf("%s from %.4g",name,f.min))
            case:                          append(&parts,fmt.tprintf("%s %.4g–%.4g",name,f.min,f.max))
            }
        }
        detail=strings.join(parts[:]," · ",context.temp_allocator)
    case .Search:  detail=named(modes,set.match.clips[row].modes)
    case .Action:
        action:=&set.actions.actions[row]
        detail=base.text_get(action.layer[:]) if action.layer!={} else "whole body"
    case .Layer:
        layer:=&set.actions.layers[row]
        detail=base.text_get(layer.space[:] if layer.space!={} else layer.clip[:])
    case .Mask:
        path:=base.text_get(set.actions.masks[row].bone.path[:])
        detail=path[strings.last_index_byte(path,'/')+1:]
    case .Space:
        space:=&set.spaces[row]
        detail=base.text_get(space.x.name[:])
        if space.dimension==.Two {detail=fmt.tprintf("%s, %s",detail,base.text_get(space.y.name[:]))}
    case .Span:    detail=fmt.tprint(set.match.spans[row].kind)
    case .Section:
        next:=int(set.actions.sections[row].next)
        if next>=0 {detail=fmt.tprintf("then %s",base.text_get(set.actions.sections[next].name[:]))}
    case .Release: detail="released"
    case .Sample:
        sample:=set.space_samples[row]
        detail=fmt.tprintf("%.4g",sample.position.x)
        if set.spaces[sample.space].dimension==.Two {detail=fmt.tprintf("%s, %.4g",detail,sample.position.y)}
    case .Library,.Cue,.Window:
    }
    return
}

// The clip a row plays, of the animation it names or that of the set; start: where in it, by a span.
row_clip :: proc(set:^eanim.Character_Set,part:Character_Part,row:int) -> (source:base.Asset_Id,clip,start:string) {
    source=set.info.animation
    if part_row(set,part,row)==nil {return}
    own :: proc(given,inherited:base.Asset_Id) -> base.Asset_Id {return given if given!={} else inherited}
    #partial switch part {
    case .Rule:    return own(set.chooser[row].library,source),base.text_get(set.chooser[row].clip[:]),""
    case .Search:  return own(set.match.clips[row].animation,source),base.text_get(set.match.clips[row].clip[:]),""
    case .Action:  return own(set.actions.actions[row].animation,source),base.text_get(set.actions.actions[row].clip[:]),""
    case .Layer:   return own(set.actions.layers[row].animation,source),base.text_get(set.actions.layers[row].clip[:]),""
    case .Sample:  return own(set.space_samples[row].animation,source),base.text_get(set.space_samples[row].clip[:]),""
    case .Library: return own(set.match.libraries[row].animation,source),"",""
    case .Section,.Release:
        source,clip,_=row_clip(set,.Action,int(row_owner(set,part,row)^))
        return source,clip,base.text_get(row_name(set,part,row))
    case .Space:
        for sample,i in set.space_samples {if int(sample.space)==row {return row_clip(set,.Sample,i)}}
    }
    return
}

@(private)
part_default :: proc(part:Character_Part) -> rawptr {
    _,type:=part_rows(&{},part)
    bytes,_:=mem.alloc_bytes(type.size,type.align,context.temp_allocator)
    p:=raw_data(bytes)
    #partial switch part {
    case .Rule:   (^eanim.Chooser_Row)(p)^=eanim.CHOOSER_ROW_DEFAULT
    case .Action: (^eanim.Action_Definition)(p)^=eanim.ACTION_DEFINITION_DEFAULT
    case .Layer:  (^eanim.Stack_Layer)(p)^=eanim.STACK_LAYER_DEFAULT
    case .Window: (^eanim.Motion_Window)(p)^=eanim.MOTION_WINDOW_DEFAULT
    }
    return p
}
