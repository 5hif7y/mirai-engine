package animation_editor

import "core:fmt"
import "mirai:asset"
import "mirai:editor"
import "mirai:editor/api"
import "mirai:host"
import "mirai:std/base"
import lib "mirai:std/anim"
import anim "plugins:animation/runtime"

Chooser_Row_Params :: struct {
    fallback:bool `mirai:"optional,label=One unfiltered row used only when no regular row matches"`,
    modes:[32][32]u8 `mirai:"text,optional,label=Any listed locomotion mode or all when empty"`,
    tags,exclude_tags:u64 `mirai:"optional"`,
    min_speed,max_speed:f32 `mirai:"optional,min=0,unit=m/s"`,
    min_angle,max_angle:f32 `mirai:"optional,angle"`,
    filters:[anim.CHOOSER_FILTERS]anim.Chooser_Filter `mirai:"optional,trim,label=All named ranges must match. Use min_open to ignore min or max_open to ignore max"`,
    priority:i16 `mirai:"optional,label=Highest wins with ties in row order"`,
    target:anim.Chooser_Target `mirai:"optional"`,
    interrupt:anim.Chooser_Interrupt `mirai:"optional"`,
    library:base.Asset_Id `mirai:"optional,kind=.anim,label=Defaults to the character library"`,
    clip:[64]u8 `mirai:"text,optional,label=Required only for Clip"`,
    space:[32]u8 `mirai:"text,optional,label=Required only for Space"`,
    loop:bool `mirai:"optional"`,
    speed:f32 `mirai:"optional,label=Clip playback rate"`,
    fade:f32 `mirai:"optional,min=-1,unit=s,label=-1 inherits blend and 0 cuts"`,
}
// Database and loop=false are zero values that must survive inspection and re-authoring.
Asset_Chooser_Row :: struct {
    fallback:bool `mirai:"optional"`,
    modes:[][32]u8 `mirai:"text"`,
    tags,exclude_tags:u64 `mirai:"optional"`,
    min_speed,max_speed:f32 `mirai:"optional,unit=m/s"`,
    min_angle,max_angle:f32 `mirai:"optional,angle"`,
    filters:[anim.CHOOSER_FILTERS]anim.Chooser_Filter `mirai:"optional,trim"`,
    priority:i16 `mirai:"optional"`,
    target:anim.Chooser_Target,
    interrupt:anim.Chooser_Interrupt,
    library:base.Asset_Id `mirai:"optional,kind=.anim"`,
    clip:[64]u8 `mirai:"text,optional"`,
    space:[32]u8 `mirai:"text,optional"`,
    loop:bool,
    speed:f32,
    fade:f32 `mirai:"unit=s"`,
}
Chooser_Write_Params :: struct {
    path:[1024]u8 `mirai:"text,label=The .character to edit or create"`,
    animation:base.Asset_Id `mirai:"optional,kind=.anim,label=Default library for a new character"`,
    rows:[anim.CHOOSER_CAPACITY]Chooser_Row_Params `mirai:"label=Ordered chooser rows or an empty list to clear"`,
    dry_run:bool `mirai:"optional"`,
}

chooser_write_defaults :: proc() -> ^Chooser_Write_Params {
    p:=new(Chooser_Write_Params,context.temp_allocator)
    if p!=nil {for &row in p.rows {authoring_struct_fields(&row,anim.CHOOSER_ROW_DEFAULT)}}
    return p
}

@(private)
authoring_chooser_register :: proc(s:^editor.Session) {
    defaults:=chooser_write_defaults()
    if defaults==nil {return}
    editor.api_method_register(s,{name="animation.chooser.set",params=type_info_of(Chooser_Write_Params),
        result=type_info_of(Authoring_Write_Result),defaults=defaults,run=authoring_chooser_set,
        summary="Replaces only the chooser of a .character. Selects a database or a clip by locomotion mode, tags, speed, signed angle and parameter ranges. In Edit."})
}

@(private)
authoring_chooser_set :: proc(s:^editor.Session,call:^api.Call) {
    if !authoring_editable(s,call) {return}
    p:=api.call_params(call,Chooser_Write_Params)
    raw,found:=api.json_elements(api.json_member(call.raw,"rows"))
    if !found || len(raw)>len(p.rows) {
        authoring_failure(call,"rows","Capacity",fmt.tprintf("up to %d rows",len(p.rows)),
            fmt.tprint(len(raw)),"Expected a bounded list of chooser rows")
        return
    }
    file:Authoring_File
    defer asset.asset_close(&file.file)
    set,id,ok:=character_target(s,call,base.text_get(p.path[:]),{},&file,clips=false)
    if !ok {return}
    if !file.replaced {set.info.animation=p.animation}
    else if p.animation!={} && set.info.animation!=p.animation {
        authoring_failure(call,"animation","Invalid_Asset","the existing default library",
            fmt.tprint(p.animation),"Set library on a row to choose a different source")
        return
    }
    set.chooser=make([]anim.Chooser_Row,len(raw),call.allocator)
    if len(raw)>0 && set.chooser==nil {
        authoring_failure(call,"rows","Out_Of_Memory","memory for rows","allocation failed",
            "The chooser could not be allocated",api.SERVER_ERROR)
        return
    }
    modes:=anim.locomotion_modes(s.info)
    for &row,i in set.chooser {
        input:=&p.rows[i]
        authoring_struct_fields(&row,input^)
        names,_:=api.json_elements(api.json_member(raw[i],"modes"))
        if len(names)>len(input.modes) {
            authoring_failure(call,fmt.tprintf("rows[%d].modes",i),"Capacity","up to 32 modes",
                fmt.tprint(len(names)),"Too many locomotion modes")
            return
        }
        for _,k in names {
            name:=base.text_get(input.modes[k][:])
            bit,known:=anim.locomotion_mode_value(modes,name)
            if !known {
                authoring_failure(call,fmt.tprintf("rows[%d].modes[%d]",i,k),"Unknown_Mode",
                    locomotion_mode_names(modes),name,"Unknown locomotion mode")
                return
            }
            row.modes|=u32(1)<<bit
        }
        path:=fmt.tprintf("rows[%d]",i)
        first:=0 if row.fallback else i
        if !anim.chooser_check(set.chooser[first:i+1]) {
            authoring_failure(call,path,"Invalid_Row","disjoint tags, ordered speeds and parameter ranges with at most one open end, yaw within +/- pi and a valid target",
                "invalid row","Check the filters, clip name, rate and fade. Use at most one fallback, without filters")
            return
        }
        source:=anim.source_effective(row.library,set.info.animation,{})
        if source=={} || host.content_animation_wait(s.app,source)==nil {
            authoring_failure(call,path,"Invalid_Asset","a loadable .anim",fmt.tprint(source),
                "The chooser needs a library on the character or the row")
            return
        }
        if row.target==.Clip {
            if !chooser_clip(s,call,path,source,base.text_get(row.clip[:])) {return}
        } else if row.target==.Space {
            if anim.character_space(set,row.space)<0 {
                authoring_failure(call,path,"Missing_Reference","a space of the .character",base.text_get(row.space[:]),
                    "Set up the space with animation.space.set before selecting it")
                return
            }
        } else {
            if len(set.match.clips)==0 {
                authoring_failure(call,path,"Missing_Database","a character with match clips","none",
                    "Set up locomotion before selecting a database")
                return
            }
            for &clip in set.match.clips {
                names,count:=anim.match_source_clips(&clip)
                library:=anim.source_effective(clip.animation,set.info.animation,source)
                for name in names[:count] {if !chooser_clip(s,call,path,library,name) {return}}
            }
        }
    }
    _=character_publish(s,call,file,id,set)
}

@(private)
chooser_clip :: proc(s:^editor.Session,call:^api.Call,path:string,id:base.Asset_Id,name:string) -> bool {
    content:=host.content_animation_wait(s.app,id)
    if content!=nil && lib.clip_find(&content.lib,base.name_hash(name))!=0 {return true}
    authoring_failure(call,path,"Missing_Clip","a clip of the selected library",name,
        "The chooser source does not have this clip")
    return false
}
