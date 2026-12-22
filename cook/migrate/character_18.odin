package migrate

import "core:fmt"
import "core:math/bits"
import "mirai:asset"
import "mirai:std/base"

CHARACTER_KIND :: asset.Fourcc(u32('C')|u32('H')<<8|u32('A')<<16|u32('R')<<24)

// Rows of version 18, frozen here: the animation plugin is not imported into the CLI.
@(private="file")
Filter_18 :: struct {name:[32]u8 `mirai:"text"`,min,max:f32,min_open,max_open:bool}
@(private="file")
Chooser_18 :: struct {
    fallback:bool,
    modes:u32,
    target:enum u8 {Database,Clip,Space},
    library:base.Asset_Id,
    clip:[64]u8 `mirai:"text"`,
    space:[32]u8 `mirai:"text"`,
    loop:bool,
    speed:f32,
    fade:f32,
    filters:[6]Filter_18,
}
@(private="file")
Clip_18 :: struct {
    clip:[64]u8 `mirai:"text"`,
    animation:base.Asset_Id,
    modes:u32,
    loop,entry:bool,
    speed,min_rate,max_rate:f32,
    mirror:enum u8 {Off,Both,Only},
    bias:f32,
}
@(private="file")
Hidden_18 :: bit_set[enum u8 {Locomotion,Layers,Aim,Look,Grounding,IK};u8]
@(private="file")
Action_18 :: struct {
    name,clip,layer:[64]u8 `mirai:"text"`,
    root_motion:enum u8 {None,Extract,In_Place},
    fade_in,fade_out,weight,speed:f32,
    priority:i16,
    cancel:enum u8 {Allow,Finish_Section,Deny},
    animation:base.Asset_Id,
    clock:enum u8 {Own,World},
    body_move:enum u8 {None,Additive,Override},
    body_vertical,no_collide:bool,
    entry:enum u8 {Start,Keep_Time,Match_Phase},
    exit:f32,
    exit_marker:[64]u8 `mirai:"text"`,
    wrap:enum u8 {Once,Loop,Hold},
    keep_layers:Hidden_18,
}

// What version 17 had and 18 has not.
@(private="file")
Chooser_17 :: struct {
    tags,exclude_tags:u64,
    min_speed,max_speed,min_angle,max_angle:f32,
    interrupt:enum u8 {On_Change,Keep_Current,Force},
    priority:i16,
}
@(private="file")
Clip_17 :: struct {blend:[7][64]u8 `mirai:"text"`}
@(private="file")
Action_17 :: struct {layer:[64]u8 `mirai:"text"`,suppress_layers:Hidden_18}
@(private="file")
Layer_17 :: struct {clip,space:[64]u8 `mirai:"text"`}
@(private="file")
Look_17 :: struct {weight:f32}

// The tags, speeds and angles of a chooser row become filters of the parameters tag_<bit>, speed and
// angle; an action of the whole body keeps by name what it did not suppress and the set has. A set
// with what 18 has no word for is refused as of an older version: the fixed blends of motion
// matching, a row past its filters or with a priority or an interrupt, and an action that suppressed locomotion, grounding or IK, or
// did it from a layer.
@(private)
character_18 :: proc(old:^asset.Blob) -> (bytes:[]u8,error:asset.Error) {
    file:asset.Asset
    asset.asset_open(&file,old.data) or_return
    defer asset.asset_close(&file)
    doc:asset.Document
    asset.document_from_asset(&doc,&file) or_return
    defer asset.document_destroy(&doc)
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    doc.kind_version=18
    if samples,found:=asset.document_table(&doc,"samples");found {
        if doc.tables[samples].rows>0 {return nil,refused(BLENDS)}
        asset.document_table_remove(&doc,samples)
    }
    for clip in character_rows(&file,&types,"clips",Clip_17) or_return {if clip.blend!={} {return nil,refused(BLENDS)}}
    _=character_convert(&doc,&types,"clips",Clip_18) or_return

    tests:=character_rows(&file,&types,"chooser",Chooser_17) or_return
    for &row,i in character_convert(&doc,&types,"chooser",Chooser_18) or_return {
        old:=tests[i]
        if old.priority!=0 {return nil,refused("a chooser row has a priority; put the rows in the order they win and leave every priority at 0")}
        if old.interrupt!=.On_Change {return nil,refused("a chooser row has an interrupt of its own; leave it at On_Change, and restart a clip as an action")}
        if old.min_speed>0 || old.max_speed>0 {
            filter_add(&row,"speed",{min=old.min_speed,max=old.max_speed,min_open=old.min_speed<=0,max_open=old.max_speed<=0}) or_return
        }
        if old.min_angle!=0 || old.max_angle!=0 {filter_add(&row,"angle",{min=old.min_angle,max=old.max_angle}) or_return}
        for tags,excluded in ([2]u64{old.tags,old.exclude_tags}) {
            for left:=tags;left!=0;left&=left-1 {
                filter:=Filter_18{max_open=true,min=1} if excluded==0 else Filter_18{min_open=true}
                filter_add(&row,fmt.tprintf("tag_%d",bits.trailing_zeros(left)),filter) or_return
            }
        }
    }

    has:Hidden_18
    for &layer in character_rows(&file,&types,"layers",Layer_17) or_return {
        if layer.clip!={} {has+={.Layers}}
        if layer.space!={} {has+={.Aim}}
    }
    if len(character_rows(&file,&types,"look",Look_17) or_return)>0 {has+={.Look}}
    were:=character_rows(&file,&types,"actions",Action_17) or_return
    for &action,i in character_convert(&doc,&types,"actions",Action_18) or_return {
        if were[i].suppress_layers-({.Layers,.Aim,.Look} if action.layer=={} else {})!={} {
            return nil,refused("an action suppresses locomotion, grounding or IK by itself, or from a layer; name a span of its clip in span_suppressions")
        }
        if action.layer=={} {action.keep_layers=has-were[i].suppress_layers}
    }
    return asset.document_bytes(&doc)
}

// The rows of a table with the fields T names; none when the set has no such table.
@(private="file")
character_rows :: proc(file:^asset.Asset,types:^asset.Types,name:string,$T:typeid) -> ([]T,asset.Error) {
    rows,error:=asset.asset_rows(file,types,name,"",T)
    return rows,.None if error==.Not_Found else error
}
// Makes the rows of a table be of T, and gives them to finish.
@(private="file")
character_convert :: proc(doc:^asset.Document,types:^asset.Types,name:string,$T:typeid) -> (rows:[]T,error:asset.Error) {
    table,found:=asset.document_table(doc,name)
    if !found || doc.tables[table].rows==0 {return}
    columns:=doc.tables[table].columns[:]
    if len(columns)!=1 || columns[0].name!="" {return nil,.Invalid}
    asset.document_column_convert(doc,types,table,0,T) or_return
    data:=doc.tables[table].columns[0].data
    if len(data)!=doc.tables[table].rows*size_of(T) {return nil,.Invalid}
    return ([^]T)(raw_data(data))[:doc.tables[table].rows],.None
}
@(private="file")
filter_add :: proc(row:^Chooser_18,name:string,filter:Filter_18) -> asset.Error {
    for &place in row.filters {
        if place.name!={} {continue}
        place=filter
        base.text_set(place.name[:],name)
        return .None
    }
    return refused("a chooser row tests more than 6 parameters; split it in two rows")
}
@(private="file")
BLENDS :: "it has fixed blends of motion matching; clear its samples and the blend of its clips, and play those clips with a space of a chooser row"
// Tells what the engine that wrote the file has to change first, which no later one can.
@(private="file")
refused :: proc(why:string) -> asset.Error {
    fmt.eprintfln("mirai migrate: %s (with the engine of version 17), then migrate",why)
    return .Version
}
