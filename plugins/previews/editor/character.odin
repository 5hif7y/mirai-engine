package previews_editor

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "mirai:asset"
import "mirai:core"
import "mirai:editor"
import "mirai:editor/kit"
import "mirai:host"
import "mirai:std/base"
import mm "mirai:std/math"
import "mirai:std/serial"
import "mirai:ui"
import aed "plugins:animation/editor"
import eanim "plugins:animation/runtime"

// The document of a .character: its parts and their rows in the Hierarchy of the left panel, the
// clip the chosen row plays on its body over its time strip, and the fields of the row in Details.
// The rows are a copy of the set, written as a step of the history of the document once nothing
// holds them; one that lacks something waits, and Details says what. The modifiers of the pose
// (IK, look, grounding, rigs) keep what the animation methods of the API give them.

KEY_CHARACTER :: u64(0x6368617261637465)

Character :: struct {
    id:base.Asset_Id,
    frame:u64,              // of the editor when it was last in front
    file:asset.Asset,       // open: what the set does not copy stays in it
    arena:mem.Dynamic_Arena,
    open:bool,
    stamp:u64,              // content hash of the file the copy was read from
    set:eanim.Character_Set,
    picked:Character_Pick,
    before:[]u8,            // the row picked as the last frame left it
    changed:bool,           // the copy changed since: it is written once nothing holds it
    lacking:bool,           // the last change left a row the set does not take
    problem:string,         // why the file cannot be shown
    folded:bit_set[Character_Part],
    settings_folded:bit_set[Character_Settings],
    scroll,details_scroll:[2]f32,
    needle:[64]u8,
    needle_length:int,
}
Character_Settings :: enum u8 {Character,Search,Warp}

// The empty .character Create makes: it takes its animation in Details.
@(private)
character_create :: proc(s:^editor.Session,kind:asset.Fourcc,id:base.Asset_Id) -> []u8 {
    bytes,_:=character_bytes(&s.app.assets.types,id,eanim.character_set_make({}))
    return bytes
}

@(private)
character_bytes :: proc(types:^asset.Types,id:base.Asset_Id,set:eanim.Character_Set) -> (bytes:[]u8,ok:bool) {
    doc:asset.Document
    if eanim.character_document(&doc,types,id,set,context.temp_allocator)!=.None {return}
    error:asset.Error
    bytes,error=asset.document_bytes(&doc,context.temp_allocator)
    return bytes,error==.None
}

@(private)
character_close :: proc(c:^Character) {
    if c.open {
        asset.asset_close(&c.file)
        mem.dynamic_arena_destroy(&c.arena)
    }
    c.open,c.set,c.before,c.changed,c.lacking,c.problem=false,{},nil,false,false,""
}

// The copy of the set, read again when the document is another or its file changed under it.
@(private)
character_sync :: proc(s:^editor.Session,c:^Character,id:base.Asset_Id) {
    a:=s.app.assets
    record,found:=asset.registry_find(&a.registry,id)
    if !found || c.id==id && (c.changed || record.content_hash==c.stamp) {return}
    picked:=c.picked if c.id==id else {row=-1}
    if c.id!=id {
        c.scroll,c.details_scroll,c.needle_length={},{},0
        c.folded={.Window,.Span,.Library}
        c.settings_folded={.Search,.Warp}
    }
    character_close(c)
    c.id,c.stamp,c.picked=id,record.content_hash,{row=-1}
    if host.assets_file(a,id,eanim.CHARACTER_KIND,&c.file)!=.None {c.problem="The file cannot be read";return}
    mem.dynamic_arena_init(&c.arena,a.allocator,a.allocator)
    c.open=true
    context.allocator=mem.dynamic_arena_allocator(&c.arena)
    set,error:=eanim.character_view(&c.file,&a.types)
    if error!=.None {
        c.problem="The .character is damaged or of another version: mirai migrate brings it to this one"
        return
    }
    for part in Character_Part {
        rows,type:=part_rows(&set,part)
        copied,failed:=mem.alloc_bytes(rows.len*type.size,type.align)
        if failed!=nil {c.problem="No memory for the character";return}
        mem.copy(raw_data(copied),rows.data,len(copied))
        rows.data=raw_data(copied)
    }
    c.set=set
    if part_row(&c.set,picked.part,picked.row)!=nil {c.picked=picked}
}

@(private)
character_write :: proc(s:^editor.Session,c:^Character,d:^editor.Asset_Document) {
    info:=PART_INFO
    bytes,ok:=character_bytes(&s.app.assets.types,c.id,c.set)
    c.lacking=!ok
    if !ok {return}
    c.changed=false
    c.stamp=0 // read again: the rows go back to an arena of their own size
    record,found:=asset.registry_find(&s.app.assets.registry,c.id)
    if !found {return}
    label:=fmt.tprintf("Edit %s",strings.to_lower(info[c.picked.part].one,context.temp_allocator) if c.picked.row>=0 else "character")
    editor.asset_document_write(s,d,asset.registry_file_path(&s.app.assets.registry,record.path,context.temp_allocator),bytes,label)
}

@(private)
character_document :: proc(s:^editor.Session,previews:^Previews,w:core.World_Ref,app:^host.App,frame:core.Frame_Time,d:^editor.Asset_Document) {
    c,p:=&previews.character,&previews.animation
    a:=app.assets
    ctx:=s.gui.ctx
    // Its parts are what the Hierarchy lists: it shows when the document comes to the front.
    if c.id!=d.id || s.frame>c.frame+1 {editor.library_select(s,.Hierarchy)}
    c.frame=s.frame
    character_sync(s,c,d.id)
    if part:=base.text_get(d.part[:]);part!="" {
        // An action by that name, else the first row of another part.
        found:Maybe(Character_Pick)
        for each in Character_Part {
            rows,_:=part_rows(&c.set,each)
            for i in 0..<rows.len {if base.text_get(row_name(&c.set,each,i))==part && (found==nil || each==.Action) {found=Character_Pick{each,i};break}}
        }
        if pick,has:=found.?;has {character_pick(c,pick.part,pick.row)}
        base.text_clear(d.part[:])
    }
    scene:=scene_of(w)
    source,name,start:=row_clip(&c.set,c.picked.part,c.picked.row)
    if p.chosen!=source || p.subject_asset!=d.id {animation_choose(previews,a,scene,source,d.id)}
    if name!="" && base.text_get(p.clip_name[:])!=name {
        base.text_set(p.clip_name[:],name)
        p.time,p.playing,p.loop=0,true,true
    }
    animation_load(a,previews.allocator,p)
    clip,duration:=animation_advance(p,frame.dt)
    root:=animation_scene_subject(s,scene,d.id)

    editor.asset_preview_sun(s,&p.sun)
    character_hierarchy(s,c,p)
    character_say(d,c)
    document,details,room:=editor.asset_workspace_details(s)
    animation_stage(s,p,a,clip,duration,document)
    id:=ui.id_derive(ctx,DOCUMENT_SCOPE,"character_details")
    if ui.panel(ctx,id,details) {
        ui.id_push(ctx,id)
        defer ui.id_pop(ctx)
        character_details(s,c,p,start,details.width.value,room)
    }
    animation_refresh(s,app,w,scene,p,root)
    if c.changed && ctx.active==0 && ctx.edit.id==0 && ctx.popup.count==0 {character_write(s,c,d)}
}

@(private)
character_pick :: proc(c:^Character,part:Character_Part,row:int) {
    c.picked,c.before,c.details_scroll={part,row},nil,{}
}

// What the user has chosen, for the context of the AI.
@(private)
character_say :: proc(d:^editor.Asset_Document,c:^Character) {
    if c.picked.row<0 {
        d.picked_count=0
        editor.asset_document_show_say(d,fmt.tprintf("the character: %d clip rules, %d searched clips, %d actions, %d layers",len(c.set.chooser),len(c.set.match.clips),len(c.set.actions.actions),len(c.set.actions.layers)))
        return
    }
    info:=PART_INFO
    name:=base.text_get(row_name(&c.set,c.picked.part,c.picked.row))
    editor.asset_document_pick(d,{name})
    editor.asset_document_show_say(d,fmt.tprintf("%s %d, %s",info[c.picked.part].one,c.picked.row,name))
}

// ---------------------------------------------------------------- the parts

@(private)
character_hierarchy :: proc(s:^editor.Session,c:^Character,p:^Animation) {
    ctx:=s.gui.ctx
    room,found:=editor.hierarchy_room(s.gui)
    if !found || room.w<=0 || room.h<=0 {return}
    column:=ui.Box{width=ui.fixed(room.w),height=ui.fixed(room.h),direction=.Column,gap=4,float={to=.Surface,offset={room.x,room.y},layer=ui.LAYER_BAR}}
    ui.box_begin(ctx,column)
    defer ui.box_end(ctx,column)
    ui.id_push(ctx,ui.id_derive(ctx,DOCUMENT_SCOPE,"character_hierarchy"))
    defer ui.id_pop(ctx)
    editor.search_field(s,ui.id(ctx,"search"),c.needle[:],&c.needle_length,"Search")
    needle:=strings.to_lower(string(c.needle[:c.needle_length]),context.temp_allocator)
    if ui.row(ctx,ui.id(ctx,"character"),{label="Character",icon=.Group,icon_size=14,selected=c.picked.row<0,height=editor.OUTLINER_ROW}).clicked {character_pick(c,.Rule,-1)}
    if c.problem!="" {return}
    info:=PART_INFO
    modes:=aed.mode_names(s.info)
    if ui.scroll_area(ctx,ui.id(ctx,"parts"),&c.scroll,{width=ui.GROW,height=ui.GROW,direction=.Column}) {
        for part in PARTS_LISTED {
            ui.id_push(ctx,ui.id(ctx,"part",int(part)+1))
            defer ui.id_pop(ctx)
            rows,_:=part_rows(&c.set,part)
            open:=part not_in c.folded || needle!=""
            pressed:int
            title:=info[part].title if rows.len==0 else fmt.tprintf("%s  %d",info[part].title,rows.len)
            if editor.section_band(s,ui.id(ctx,"band"),title,open,info[part].icon,buttons={{icon=.Plus}},pressed=&pressed).clicked {c.folded~={part}}
            if pressed==0 {
                c.folded-={part}
                character_add(s,c,p,part,c.picked.row if c.picked.part==part else -1,-1)
            }
            if !open {continue}
            for row in 0..<rows.len {
                character_row(s,c,modes,part,row,1,needle)
                for owned in Character_Part {
                    if owner,has:=part_owner(owned);!has || owner!=part {continue}
                    list,_:=part_rows(&c.set,owned)
                    for i in 0..<list.len {if int(row_owner(&c.set,owned,i)^)==row {character_row(s,c,modes,owned,i,2,needle)}}
                }
            }
        }
    }
}

@(private)
character_row :: proc(s:^editor.Session,c:^Character,modes:[]string,part:Character_Part,row,depth:int,needle:string) {
    ctx:=s.gui.ctx
    label,detail:=row_text(&c.set,modes,part,row)
    if part==.Library {label=editor.asset_name_of(s.app.assets,c.set.match.libraries[row].animation)}
    if needle!="" && !strings.contains(strings.to_lower(label,context.temp_allocator),needle) && !strings.contains(strings.to_lower(detail,context.temp_allocator),needle) {return}
    if label=="" {label="No clip"}
    info:=PART_INFO
    id:=ui.id(ctx,"row",int(part)<<20|row+1)
    if ui.row(ctx,id,{label=label,detail=detail,icon=info[part].icon if depth>1 else .None,icon_size=12,depth=depth,selected=c.picked=={part,row},height=editor.OUTLINER_ROW}).clicked {character_pick(c,part,row)}
}

// Adds a row and picks it.
@(private)
character_add :: proc(s:^editor.Session,c:^Character,p:^Animation,part:Character_Part,after,owner:int) {
    row,problem:=row_add(&c.set,part,after,owner,character_seeds(s,c,p,part,owner),mem.dynamic_arena_allocator(&c.arena))
    if problem!="" {editor.notify(s,problem);return}
    c.changed=true
    character_pick(c,part,row)
}

// What a row of a part starts with: names of its assets the other rows of the part do not have.
@(private)
character_seeds :: proc(s:^editor.Session,c:^Character,p:^Animation,part:Character_Part,owner:int) -> (seeds:Row_Seeds) {
    names:=Character_Names{c,p,{part,-1}}
    if owner>=0 && (part==.Section || part==.Release) {names.pick={.Action,owner}}
    first :: proc(set:^eanim.Character_Set,part:Character_Part,owner:int,names:[]string,free:bool) -> string {
        rows,_:=part_rows(set,part)
        for name in names {
            taken:=false
            for i in 0..<rows.len {
                if owner>=0 && int(row_owner(set,part,i)^)!=owner {continue}
                taken||=base.text_get(row_name(set,part,i))==name
            }
            if !taken {return name}
        }
        return names[0] if len(names)>0 && !free else ""
    }
    list :: proc(s:^editor.Session,names:^Character_Names,kind:string) -> []string {
        listed,_:=character_names({session=s,kind=kind,value=names})
        return listed
    }
    seeds.clip=first(&c.set,part,-1,list(s,&names,"clip"),false)
    #partial switch part {
    case .Cue:                              seeds.marker=first(&c.set,part,-1,list(s,&names,"marker"),true)
    case .Window,.Span,.Section,.Release:   seeds.span=first(&c.set,part,owner if owner>=0 else -1,list(s,&names,"span"),true)
    case .Mask:                             if bones:=list(s,&names,"bone");len(bones)>0 {base.text_set(seeds.bone.path[:],bones[0])}
    }
    seeds.mode=1
    if walking,known:=eanim.locomotion_mode_value(eanim.locomotion_modes(s.info),"walking");known {seeds.mode=1<<walking}
    return
}

// ---------------------------------------------------------------- Details

// Whose names the fields of a row take.
Character_Names :: struct {c:^Character,p:^Animation,pick:Character_Pick}

// The names of the assets and of the other rows of the set that a field of a row takes.
@(private)
character_names :: proc(q:editor.Names_Query) -> (names:[]string,ok:bool) {
    n:=(^Character_Names)(q.value)
    set:=&n.c.set
    a:=q.session.app.assets
    listed:=make([dynamic]string,context.temp_allocator)
    once :: proc(names:^[dynamic]string,text:[]u8) {
        name:=base.text_get(text)
        if name=="" {return}
        for other in names {if other==name {return}}
        append(names,name)
    }
    source,clip,_:=row_clip(set,n.pick.part,n.pick.row)
    switch q.kind {
    case "layer":     for &layer in set.actions.layers {once(&listed,layer.name[:])}
    case "space":     for &space in set.spaces {once(&listed,space.name[:])}
    case "mask":      for &mask in set.actions.masks {once(&listed,mask.mask[:])}
    case "parameter":
        for measure in eanim.MOTION_MEASURES {if measure!="" {append(&listed,measure)}}
        for &space in set.spaces {for &axis in ([]^eanim.Blend_Axis{&space.x,&space.y,&space.levels}) {once(&listed,axis.name[:])}}
        for &layer in set.actions.layers {once(&listed,layer.name[:])}
        for &rule in set.chooser {for &filter in rule.filters {once(&listed,filter.name[:])}}
    case "clip":
        if source=={} {return nil,true}
        return aed.names_from(q.session,.Clip,{source}),true
    case "marker","span":
        if source=={} {return nil,true}
        kind:=aed.Names_Kind.Marker if q.kind=="marker" else .Span
        // Of one clip, those of that clip; else those of any.
        at:=animation_clip(n.p) if clip!="" && n.p.loaded==source else 0
        if at==0 || base.text_get(n.p.clips[at-1].name[:])!=clip {return aed.names_from(q.session,kind,{source}),true}
        info:=&n.p.clips[at-1]
        for &marker in n.p.markers[info.first_marker:][:info.marker_count] {if kind==.Marker || marker.duration>0 {once(&listed,marker.name[:])}}
    case "bone","bone_name","socket","point":
        file,found:=asset.registry_find(&a.registry,source)
        if !found {return nil,true}
        skeleton:=asset.registry_skeleton(&a.registry,file)
        if skeleton=={} {return nil,false}
        kind:=aed.Names_Kind.Bone
        switch q.kind {
        case "bone_name": kind=.Bone_Name
        case "socket":    kind=.Socket
        case "point":     kind=.Point
        }
        return aed.names_with(q.session,kind,{skeleton},q.current),true
    case: return nil,false
    }
    return listed[:],true
}

@(private)
character_details :: proc(s:^editor.Session,c:^Character,p:^Animation,start:string,width,room:f32) {
    ctx:=s.gui.ctx
    info:=PART_INFO
    part,row:=c.picked.part,c.picked.row
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(editor.INSPECTOR_HEAD),padding={11,0,7,0},gap=6,align_y=.Center}) {
        title:=editor.asset_name_of(s.app.assets,c.id)
        if row>=0 {title,_=row_text(&c.set,nil,part,row)}
        ui.icon(ctx,info[part].icon if row>=0 else .Group,ui.tone(ctx,"text_muted"),15)
        ui.label(ctx,title if title!="" else info[part].one,ui.metric(ctx,"font_heading"),ui.tone(ctx,"text"),0,font=ui.FONT_SEMIBOLD,fade=true)
        ui.spacer(ctx)
        if row>=0 {
            rows,_:=part_rows(&c.set,part)
            button :: proc(ctx:^ui.Context,name:string,icon:ui.Icon,tip:string,disabled:=false) -> bool {
                return ui.button(ctx,ui.id(ctx,name),{icon=icon,icon_color=ui.tone(ctx,"text_muted"),icon_size=13,variant="ghost",width=22,height=22,tip=tip,disabled=disabled}).clicked
            }
            if info[part].ordered {
                if button(ctx,"earlier",.Chevron_Up,"Move up",row==0) && row_raise(&c.set,part,row) {c.picked.row,c.before,c.changed=row-1,nil,true}
                if button(ctx,"later",.Chevron_Down,"Move down",row==rows.len-1) && row_raise(&c.set,part,row+1) {c.picked.row,c.before,c.changed=row+1,nil,true}
            }
            if button(ctx,"remove",.Cross,"Delete") {
                row_remove(&c.set,part,row)
                c.changed=true
                character_pick(c,part,min(row,rows.len-1))
            }
        }
    }
    if c.problem!="" || c.lacking && c.changed {
        text:=c.problem if c.problem!="" else fmt.tprintf("Not saved: %s",info[part].needs if row>=0 else "a value is out of range")
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,padding={11,0,11,6}}) {ui.text(ctx,text,ui.prose(ctx,ui.metric(ctx,"font_small"),ui.tone(ctx,"danger_soft")))}
        if c.problem!="" {return}
    }
    if ui.scroll_area(ctx,ui.id(ctx,"details"),&c.details_scroll,{height=ui.FIT,max_height=max(room-editor.INSPECTOR_HEAD,40),padding={8,7,8,8},gap=7,fade=ui.tone(ctx,"panel")}) {
        // The buttons over it may have picked another row.
        if c.picked.row>=0 {character_fields(s,c,p,width)} else {character_settings(s,c,p,width)}
    }
}

// The rows of one struct of the set in a card; key: of a part, or of a card from 100, over its row. True when they changed it.
@(private)
character_values :: proc(s:^editor.Session,names:^Character_Names,type:typeid,value,defaults:rawptr,key:u64,width:f32) -> (changed:bool) {
    // As Details: the rows of a card, short of its padding and that of the scroll.
    held:=editor.Held_Values{key=KEY_CHARACTER~key,info=type_info_of(type),value=value,defaults=defaults,width=width-28,names=character_names,user=names}
    // The structs of several cards have fields at the same offsets.
    ui.id_push(s.gui.ctx,ui.id(s.gui.ctx,"values",int(key>>16|key&0xffff)+1))
    defer ui.id_pop(s.gui.ctx)
    fields:=editor.type_fields(s.info,held.info)
    // What a rule plays goes before when it does.
    if type==typeid_of(eanim.Chooser_Row) {
        fields=slice.clone(fields,context.temp_allocator)
        slice.sort_by(fields,proc(a,b:serial.Field) -> bool {
            order :: proc(name:string) -> int {
                for each,i in ([]string{"target","clip","space","search","library","speed","loop","fade","fallback","modes"}) {if each==name {return i}}
                return 100
            }
            return order(a.name)<order(b.name)
        })
    }
    for field in fields {
        if names.pick.row>=0 && !row_field_shown(&names.c.set,names.pick.part,names.pick.row,field.name) {continue}
        changed|=editor.held_field_row(s,held,field.name,editor.field_label(field))
    }
    return
}

@(private)
character_fields :: proc(s:^editor.Session,c:^Character,p:^Animation,width:f32) {
    ctx:=s.gui.ctx
    part,row:=c.picked.part,c.picked.row
    _,type:=part_rows(&c.set,part)
    value:=part_row(&c.set,part,row)
    if value==nil {return}
    if len(c.before)!=type.size {
        c.before,_=mem.alloc_bytes(type.size,type.align,mem.dynamic_arena_allocator(&c.arena))
        mem.copy(raw_data(c.before),value,len(c.before))
    }
    names:=Character_Names{c,p,c.picked}
    editor.card_begin(s)
    editor.card_body_begin(s)
    changed:=character_values(s,&names,type.id,value,part_default(part),u64(part)<<32|u64(row),width)
    if part==.Rule && !c.set.chooser[row].fallback {changed|=character_filters(s,&names,&c.set.chooser[row])}
    if part==.Section {changed|=character_next(ctx,&c.set,row)}
    if part==.Action && c.set.actions.actions[row].layer=={} {changed|=character_keep(ctx,&c.set.actions.actions[row])}
    editor.card_body_end(s)
    editor.card_end(s)
    if changed && mem.compare(c.before,mem.byte_slice(value,type.size))!=0 {
        row_settle(&c.set,part,row,raw_data(c.before),character_seeds(s,c,p,part,-1))
        mem.copy(raw_data(c.before),value,len(c.before))
        c.changed=true
    }
    // What belongs to it.
    info:=PART_INFO
    control:=ui.metric(ctx,"control")
    for owned in Character_Part {
        if owner,has:=part_owner(owned);!has || owner!=part {continue}
        if ui.button(ctx,ui.id(ctx,"add",int(owned)),{label=fmt.tprintf("Add %s",strings.to_lower(info[owned].one,context.temp_allocator)),icon=.Plus,variant="field",width=-1,height=control,size=ui.metric(ctx,"font_small")}).clicked {character_add(s,c,p,owned,-1,row)}
    }
}

// The conditions of a rule: a parameter, and the least and the most it takes, each with the box that
// says whether it has one; and one more to fill.
@(private)
character_filters :: proc(s:^editor.Session,names:^Character_Names,rule:^eanim.Chooser_Row) -> (changed:bool) {
    ctx:=s.gui.ctx
    parameters,_:=character_names({session=s,kind="parameter",value=names})
    bound :: proc(ctx:^ui.Context,id:ui.Id,label:string,open:^bool,value:^f32,angle:bool) -> (changed:bool) {
        if kit.property(ctx,label) {
            has:=!open^
            if ui.checkbox(ctx,ui.id_derive(ctx,id,"has"),&has) {open^=!has;changed=true}
            if !has {ui.disabled_begin(ctx)}
            scale:=f64(mm.DEG_PER_RAD) if angle else 1
            shown:=f64(value^)*scale
            if ui.number_field(ctx,id,&shown,{height=ui.metric(ctx,"row"),speed=0.5 if angle else 0.05,decimals=2,unit="°" if angle else ""}).changed {value^=f32(shown/scale);changed=true}
            if !has {ui.disabled_end(ctx)}
        }
        return
    }
    column:=ui.Box{width=ui.GROW,height=ui.FIT,direction=.Column,gap=3,padding={0,0,editor.REVERT_SIDE+4,0}}
    ui.box_begin(ctx,column)
    defer ui.box_end(ctx,column)
    for &filter,i in rule.filters {
        ui.id_push(ctx,ui.id(ctx,"filter",i+1))
        defer ui.id_pop(ctx)
        named:=filter.name!={}
        if kit.property(ctx,"When" if i==0 else "And") {
            if editor.name_choice(ctx,ui.id(ctx,"name"),parameters,filter.name[:]) {
                if !named {filter.max_open=true}
                if filter.name=={} {
                    copy(rule.filters[i:],rule.filters[i+1:])
                    rule.filters[len(rule.filters)-1]={}
                }
                return true
            }
        }
        if !named {break}
        measure:=eanim.parameter_name(base.text_get(filter.name[:])).measure
        angle:=measure==.Angle || measure==.Turn
        // A condition keeps one of its ends.
        least,most:=filter.min_open,filter.max_open
        if bound(ctx,ui.id(ctx,"least"),"At least",&filter.min_open,&filter.min,angle) {changed=true;if !least && filter.min_open && most {filter.max_open=false}}
        if bound(ctx,ui.id(ctx,"most"),"At most",&filter.max_open,&filter.max,angle) {changed=true;if !most && filter.max_open && least {filter.min_open=false}}
    }
    return
}

// The section that follows one: another of its action, or none, which ends it.
@(private)
character_next :: proc(ctx:^ui.Context,set:^eanim.Character_Set,row:int) -> (changed:bool) {
    section:=&set.actions.sections[row]
    names:=make([dynamic]string,context.temp_allocator)
    rows:=make([dynamic]i16,context.temp_allocator)
    append(&names,"None")
    append(&rows,-1)
    selected:=0
    for &other,i in set.actions.sections {
        if other.action!=section.action {continue}
        if i==int(section.next) {selected=len(names)}
        append(&names,base.text_get(other.name[:]))
        append(&rows,i16(i))
    }
    if kit.property(ctx,"Then") {
        if ui.dropdown(ctx,ui.id(ctx,"next"),{list=names[:]},&selected,{width=-1,height=ui.metric(ctx,"row")}) {
            section.next=rows[selected]
            changed=true
        }
    }
    return
}

// What an action of the whole body leaves over it: the only layers it may keep.
@(private)
character_keep :: proc(ctx:^ui.Context,action:^eanim.Action_Definition) -> (changed:bool) {
    for layer in eanim.ACTION_HIDES {
        kept:=layer in action.keep_layers
        if kit.property(ctx,fmt.tprintf("Keep %s",strings.to_lower(fmt.tprint(layer),context.temp_allocator))) {
            if ui.checkbox(ctx,ui.id(ctx,"keep",int(layer)),&kept) {action.keep_layers~={layer};changed=true}
        }
    }
    return
}

// The set itself: the animation of its clips, how it searches and how it warps.
@(private)
character_settings :: proc(s:^editor.Session,c:^Character,p:^Animation,width:f32) {
    ctx:=s.gui.ctx
    names:=Character_Names{c,p,{.Rule,-1}}
    empty:=len(c.set.chooser)+len(c.set.match.clips)+len(c.set.actions.actions)==0
    if character_card(s,c,.Character,"Character",.Group) {
        defaults:eanim.Character_Info
        c.changed|=character_values(s,&names,eanim.Character_Info,&c.set.info,&defaults,100<<32,width)
        // Clips whose names say what they are (idle, walk, run, jump) set its locomotion by themselves.
        if empty && c.set.info.animation!={} {
            if ui.button(ctx,ui.id(ctx,"setup"),{label="Set up from the names of the clips",icon=.Sparkle,variant="field",width=-1,height=ui.metric(ctx,"control"),size=ui.metric(ctx,"font_small")}).clicked {character_setup(s,c)}
        }
    }
    if character_card(s,c,.Search,"Search",.Target) {
        defaults:=eanim.MATCH_INFO_DEFAULT
        c.changed|=character_values(s,&names,eanim.Match_Info,&c.set.match.info,&defaults,101<<32,width)
    }
    if character_card(s,c,.Warp,"Stride warp",.Move) {
        defaults:=eanim.POSE_WARP_PROFILE_DEFAULT
        c.changed|=character_values(s,&names,eanim.Pose_Warp_Profile,&c.set.motion.warp,&defaults,102<<32,width)
    }
}

// The locomotion, the modifiers and the stride of a body from its skeleton and the names of its clips.
@(private)
character_setup :: proc(s:^editor.Session,c:^Character) {
    a:=s.app.assets
    file,found:=asset.registry_find(&a.registry,c.set.info.animation)
    if !found {return}
    clips,skeleton:asset.Asset
    if host.assets_file(a,file.id,asset.KIND_ANIMATION,&clips)!=.None {return}
    defer asset.asset_close(&clips)
    if host.assets_file(a,asset.registry_skeleton(&a.registry,file),asset.KIND_SKELETON,&skeleton)!=.None {
        editor.notify(s,"The animation has no skeleton to set up")
        return
    }
    defer asset.asset_close(&skeleton)
    animation,animation_error:=asset.animation_view(&clips,&a.types)
    bones,skeleton_error:=asset.skeleton_view(&skeleton,&a.types)
    if animation_error!=.None || skeleton_error!=.None {return}
    set,ok:=eanim.character_calibrate(bones,animation,file.id,s.info,allocator=mem.dynamic_arena_allocator(&c.arena))
    if !ok || len(set.match.clips)==0 {
        editor.notify(s,"No clip has a name of locomotion on a body it knows: add clip rules by hand")
        return
    }
    c.set,c.changed=set,true
}

@(private,deferred_in_out=character_card_end)
character_card :: proc(s:^editor.Session,c:^Character,card:Character_Settings,title:string,icon:ui.Icon) -> (open:bool) {
    editor.card_begin(s)
    open=card not_in c.settings_folded
    if editor.section_band(s,ui.id(s.gui.ctx,"card",int(card)+1),title,open,icon).clicked {
        c.settings_folded~={card}
        open=!open
    }
    if open {editor.card_body_begin(s)}
    return
}
@(private)
character_card_end :: proc(s:^editor.Session,c:^Character,card:Character_Settings,title:string,icon:ui.Icon,open:bool) {
    if open {editor.card_body_end(s)}
    editor.card_end(s)
}
