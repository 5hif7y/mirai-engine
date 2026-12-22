package migrate

import "core:testing"
import "mirai:asset"
import "mirai:std/base"

@(private="file")
Target :: enum u8 {Database,Clip}
@(private="file")
Filter :: struct {name:[32]u8 `mirai:"text"`,min,max:f32,min_open,max_open:bool}
@(private="file")
Row :: struct {
    fallback:bool,modes:u32,tags,exclude_tags:u64,min_speed,max_speed,min_angle,max_angle:f32,
    target:Target,clip:[64]u8 `mirai:"text"`,speed,fade:f32,interrupt:enum u8 {On_Change,Keep_Current,Force},priority:i16,filters:[4]Filter,
}
@(private="file")
Clip :: struct {clip:[64]u8 `mirai:"text"`,modes:u32,blend:[7][64]u8 `mirai:"text"`,min_rate:f32}
@(private="file")
Hidden :: bit_set[enum u8 {Locomotion,Layers,Aim,Look,Grounding,IK};u8]
@(private="file")
Action :: struct {name,clip,layer:[64]u8 `mirai:"text"`,weight:f32,wrap:enum u8 {Once,Loop,Hold},suppress_layers:Hidden}
@(private="file")
Layer :: struct {name,clip,space:[64]u8 `mirai:"text"`}
@(private="file")
Sample :: struct {source:u32}
@(private="file")
Set :: struct {rows:[]Row,clips:[]Clip,actions:[]Action,layers:[]Layer,samples:[]Sample,look:[]f32}

@(private="file")
migrated :: proc(t:^testing.T,file:^asset.Asset,types:^asset.Types,set:Set) -> asset.Error {
    doc:asset.Document
    asset.document_init(&doc,CHARACTER_KIND,{1,2})
    doc.kind_version,doc.owner=17,{3,4}
    asset.document_put(&doc,types,"chooser",set.rows) or_return
    asset.document_put(&doc,types,"clips",set.clips) or_return
    asset.document_put(&doc,types,"actions",set.actions) or_return
    asset.document_put(&doc,types,"layers",set.layers) or_return
    asset.document_put(&doc,types,"samples",set.samples) or_return
    look:=make([]struct {weight:f32},len(set.look))
    asset.document_put(&doc,types,"look",look) or_return
    bytes:=asset.document_bytes(&doc) or_return
    blob:=asset.blob_open(bytes) or_return
    after:=character_18(&blob) or_return
    asset.asset_open(file,after) or_return
    testing.expect(t,file.blob.header.kind_version==18 && file.blob.header.id==doc.id && file.blob.header.owner==doc.owner)
    return .None
}

@(test)
character_18_names_the_tests_of_a_row_and_what_an_action_keeps_and_refuses_what_has_no_word :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    text :: proc(s:string) -> (out:[64]u8) {base.text_set(out[:],s);return}
    name :: proc(s:string) -> (out:[32]u8) {base.text_set(out[:],s);return}
    types:asset.Types
    asset.types_init(&types)
    rows:=[?]Row{
        {modes=3,tags=1<<40|1,exclude_tags=2,min_speed=1,target=.Clip,clip=text("walk"),speed=1,
         filters={0={name=name("armed"),min=1,max_open=true}}},
        {max_speed=2,min_angle=2.5,max_angle=-2.5,fade=.2},
        {fallback=true,fade=-1},
    }
    clips:=[?]Clip{{clip=text("walk"),modes=1,min_rate=.8}}
    layers:=[?]Layer{{name=text("Arm")},{name=text("Breath"),clip=text("breath")},{name=text("Gun"),space=text("aim")}}
    actions:=[?]Action{
        {name=text("climb"),clip=text("climb"),weight=1,wrap=.Hold,suppress_layers={.Layers,.Aim}},
        {name=text("slide"),clip=text("slide"),weight=.5},
        {name=text("wave"),clip=text("wave"),layer=text("Arm"),weight=1},
    }
    set:=Set{rows=rows[:],clips=clips[:],actions=actions[:],layers=layers[:],look={1}}
    file:asset.Asset
    if !testing.expect_value(t,migrated(t,&file,&types,set),asset.Error.None) {return}
    Row_18 :: struct {
        fallback:bool,modes:u32,target:enum u8 {Database,Clip,Space},clip:[64]u8 `mirai:"text"`,
        space:[32]u8 `mirai:"text"`,speed,fade:f32,filters:[6]Filter,
    }
    got,read:=asset.asset_rows(&file,&types,"chooser","",Row_18)
    if !testing.expect(t,read==.None && len(got)==3) {return}
    testing.expect_value(t,got[0].filters,[6]Filter{
        {name=name("armed"),min=1,max_open=true},{name=name("speed"),min=1,max_open=true},
        {name=name("tag_0"),min=1,max_open=true},{name=name("tag_40"),min=1,max_open=true},
        {name=name("tag_1"),min_open=true},{},
    })
    testing.expect_value(t,got[1].filters,[6]Filter{
        0={name=name("speed"),max=2,min_open=true},1={name=name("angle"),min=2.5,max=-2.5}})
    testing.expect(t,got[0].modes==3 && got[0].target==.Clip && got[0].clip==rows[0].clip &&
        got[0].space=={} && got[2].fallback && got[2].filters=={} && got[2].fade==-1)
    Action_18 :: struct {name:[64]u8 `mirai:"text"`,weight:f32,wrap:enum u8 {Once,Loop,Hold},keep_layers:Hidden}
    after,known:=asset.asset_rows(&file,&types,"actions","",Action_18)
    if !testing.expect(t,known==.None && len(after)==3) {return}
    for want,i in ([3]Hidden{{.Look},{.Layers,.Aim,.Look},{}}) {
        testing.expect(t,after[i].keep_layers==want && after[i].name==actions[i].name &&
            after[i].weight==actions[i].weight && u8(after[i].wrap)==u8(actions[i].wrap))
    }
    // Without anything of its own over the body, there is nothing to keep.
    bare:=set;bare.layers,bare.look=layers[:1],nil
    testing.expect_value(t,migrated(t,&file,&types,bare),asset.Error.None)
    after,_=asset.asset_rows(&file,&types,"actions","",Action_18)
    testing.expect(t,len(after)==3 && after[1].keep_layers=={})

    blended:=clips;blended[0].blend[0]=text("run")
    crowded:=rows;crowded[0].tags=0b11101
    ranked:=rows;ranked[1].priority=1
    forced:=rows;forced[1].interrupt=.Force
    legs:=actions;legs[0].suppress_layers={.Grounding}
    layered:=actions;layered[2].suppress_layers={.Look}
    for refused,i in ([7]Set{
        {clips=clips[:],samples={{0}}},{clips=blended[:]},{rows=crowded[:]},{rows=ranked[:]},{rows=forced[:]},{actions=legs[:]},
        {actions=layered[:],layers=layers[:]},
    }) {
        testing.expectf(t,migrated(t,&file,&types,refused)==.Version,"set %d",i)
    }
}
