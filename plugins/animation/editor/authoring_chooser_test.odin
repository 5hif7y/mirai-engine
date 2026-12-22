package animation_editor

import "core:fmt"
import "core:strings"
import "core:testing"
import "mirai:editor/api"
import anim "plugins:animation/runtime"

@(test)
one_character_has_scoped_views_and_a_validated_ordered_chooser :: proc(t:^testing.T) {
    f:=new(Pose_Bake_Test)
    defer free(f)
    if !pose_bake_test_init(f,t,"chooser") {return}
    defer pose_bake_test_destroy(f)
    a:=&f.authoring
    library:=authoring_test_id_text(setup_test_character(f,t))
    test_locomotion_modes(&f.info)
    setup_defaults:=Setup_Params{want=SETUP_ALL}
    inspect:=Asset_Inspect_Params{limit=128}
    authoring_test_register(a,t,"setup",Setup_Params,setup,&setup_defaults)
    authoring_test_register(a,t,"animation.chooser.set",Chooser_Write_Params,
        authoring_chooser_set,chooser_write_defaults())
    authoring_test_register(a,t,"animation.asset.inspect",Asset_Inspect_Params,asset_inspect,&inspect)
    result:=authoring_test_execute(a,"setup",fmt.tprintf(
        `{{"entity":"0000000000000011","library":"%s","folder":"c","spans":[{{"name":"turn","kind":"Keep"}}],"libraries":[{{"animation":"%s","no_mirror":true}}]}}`,library,library))
    if !testing.expectf(t,result.code==0,"%s %s",result.message,result.data) {return}
    path:="c/figure.character"
    id:=authoring_test_id(a,path)
    revision:=authoring_test_revision(a,path)
    rows:=`[{"modes":["walking","Flying"],"filters":[
        {"name":"stance","min":2,"max":2},{"name":"height","min":1,"max":1.75},
        {"name":"drop","max":-1,"min_open":true},{"name":"distance","min":2,"max_open":true},
        {"name":"angle","min":2.36,"max":-2.36}],
        "target":"Clip","clip":"Wave","loop":false,"priority":4,"fade":0,
        "interrupt":"Force"},{"target":"Database","fallback":true}]`
    for dry in ([2]bool{true,false}) {
        result=authoring_test_execute(a,"animation.chooser.set",fmt.tprintf(
            `{{"path":"%s","rows":%s,"dry_run":%t}}`,path,rows,dry))
        if !testing.expectf(t,result.code==0,"%s %s",result.message,result.data) {return}
        testing.expect_value(t,authoring_test_id(a,path),id)
        testing.expect_value(t,authoring_test_revision(a,path)==revision,dry)
    }
    revision=authoring_test_revision(a,path)
    for bad in ([]string{
        `{"fallback":true,"modes":["walking"]}`,`{"fallback":true},{"fallback":true}`,
        `{"filters":[{"name":"height","min":2,"max":1}]}`,
        `{"filters":[{"name":"stance"}],"fallback":true}`,
        `{"filters":[{"name":"height","min_open":true,"max_open":true}]}`,
        `{"filters":[{"name":"a"},{"name":"b"},{"name":"c"},{"name":"d"},{"name":"e"},{"name":"f"},{"name":"g"}]}`,
        `{"fade":-0.5}`,`{"interrupt":"Unknown"}`,
        `{"modes":["hover"]}`,`{"modes":[""]}`,`{"target":"Clip","clip":"missing"}`,
        `{"target":"Clip","clip":"Idle","speed":0}`,`{"target":"Other"}`,
        `{"filters":[{"name":"angle","min_open":true,"max":4}]}`,`{"target":"Space","space":"missing"}`,`{"space":"moves"}`,
        `{"target":"Database","clip":"Walk"}`,`{"library":"ffffffffffffffffffffffffffffffff"}`,
    }) {
        result=authoring_test_execute(a,"animation.chooser.set",
            fmt.tprintf(`{{"path":"%s","rows":[%s]}}`,path,bad))
        testing.expectf(t,result.code==api.INVALID_PARAMS,"%s: %s %s",bad,result.message,result.data)
        testing.expect_value(t,authoring_test_revision(a,path),revision)
    }
    many:=[anim.CHOOSER_CAPACITY+1]string{}
    for &row in many {row="{}"}
    result=authoring_test_execute(a,"animation.chooser.set",fmt.tprintf(
        `{{"path":"%s","rows":[%s]}}`,path,strings.join(many[:],",",context.temp_allocator)))
    testing.expect_value(t,result.code,api.INVALID_PARAMS)
    testing.expect_value(t,authoring_test_revision(a,path),revision)
    loco:=" match match_clips_total match_clips match_spans match_libraries databases warp windows_total windows "
    choice:=" chooser_total chooser "
    actions:=" layers_total layers actions_total actions sections_total sections span_suppressions_total span_suppressions spaces cues_total cues "
    rig:=" counts table look "
    for section in ([]string{"Default","Locomotion","Chooser","Actions","Rig"}) {
        result=authoring_test_execute(a,"animation.asset.inspect",fmt.tprintf(
            `{{"asset":"%s","section":"%s","table":"Look"}}`,authoring_test_id_text(id),section))
        if !testing.expectf(t,result.code==0,"%s %s",result.message,result.data) {return}
        text:=api.json_compact(string(serial_bytes(a)))
        testing.expect_value(t,result_shape_mismatch(Asset_Inspect_Result,text),"")
        testing.expect(t,strings.has_suffix(api.json_member(text,"path"),`c/figure.character"`))
        testing.expect_value(t,api.json_member(text,"animation"),fmt.tprintf(`"%s"`,library))
        all:=section=="Default"
        matching:=all || section=="Locomotion"
        choosing:=all || section=="Chooser"
        acting:=all || section=="Actions"
        testing.expect_value(t,api.json_member(text,"asset"),fmt.tprintf(`"%s"`,authoring_test_id_text(id)))
        posing:=all || section=="Rig"
        members,ok:=api.json_members(text)
        testing.expect(t,ok)
        for member in members {
            key:=member.name
            token:=fmt.tprintf(" %s ",key)
            testing.expectf(t,key=="path" || key=="animation" || key=="asset" ||
                matching && strings.contains(loco,token) ||
                choosing && strings.contains(choice,token) ||
                acting && strings.contains(actions,token) ||
                posing && strings.contains(rig,token),"%s includes %s",section,key)
        }
        testing.expect_value(t,api.json_member(text,"match_clips")!="",matching)
        testing.expect_value(t,strings.contains(api.json_member(text,"match_spans"),`"turn"`),matching)
        testing.expect_value(t,strings.contains(api.json_member(text,"match_libraries"),library),matching)
        testing.expect_value(t,api.json_member(text,"warp")!="",matching)
        testing.expect_value(t,api.json_member(text,"chooser_total")=="2",choosing)
        testing.expect_value(t,api.json_member(text,"actions")!="",acting)
        testing.expect_value(t,api.json_member(text,"look")!="",posing)
        if choosing {
            chooser:=api.json_member(text,"chooser")
            testing.expectf(t,strings.contains(chooser,`"modes":["WALKING","FLYING"]`) &&
                strings.contains(chooser,`"filters":[{"name":"stance","min":2,"max":2},`) &&
                strings.contains(chooser,`{"name":"height","min":1,"max":1.75},`) &&
                strings.contains(chooser,`{"name":"drop","max":-1,"min_open":true},`) &&
                strings.contains(chooser,`{"name":"distance","min":2,"max_open":true},{"name":"angle","min":2.36,"max":-2.36}]`) &&
                strings.contains(chooser,`"interrupt":"Force"`) && strings.contains(chooser,`"fade":0`) &&
                strings.contains(chooser,`"fade":-1`) &&
                strings.contains(chooser,`"clip":"Wave"`) && strings.contains(chooser,`"speed":1`) &&
                strings.contains(chooser,`"target":"Database"`) && strings.contains(chooser,`"loop":false`),
                "%s",chooser)
        }
        if all {continue}
        for other in ([2]string{library,authoring_test_id_text(authoring_test_id(a,"figure.skeleton"))}) {
            result=authoring_test_execute(a,"animation.asset.inspect",fmt.tprintf(
                `{{"asset":"%s","section":"%s"}}`,other,section))
            testing.expect(t,result.code==api.INVALID_PARAMS && strings.contains(result.data,"Invalid_Section"))
        }
    }
    result=authoring_test_execute(a,"animation.asset.inspect",fmt.tprintf(
        `{{"asset":"%s","section":"Chooser","offset":1,"limit":1}}`,authoring_test_id_text(id)))
    if !testing.expectf(t,result.code==0,"%s %s",result.message,result.data) {return}
    page:=api.json_compact(string(serial_bytes(a)))
    value:=api.json_member(page,"chooser")
    testing.expect(t,api.json_member(page,"chooser_total")=="2" &&
        strings.contains(value,`"index":1`) && !strings.contains(value,`"index":0`) &&
        strings.contains(value,`"fallback":true`) && strings.contains(value,`"target":"Database"`) && strings.contains(value,`"loop":true`))
    result=authoring_test_execute(a,"animation.chooser.set",fmt.tprintf(
        `{{"path":"new.character","animation":"%s","rows":[{{"target":"Clip","clip":"Idle"}}]}}`,library))
    testing.expectf(t,result.code==0,"%s %s",result.message,result.data)
    result=authoring_test_execute(a,"animation.chooser.set",`{"path":"new.character","rows":[]}`)
    testing.expect_value(t,result.code,0)
}
