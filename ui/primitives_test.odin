package ui

import "core:fmt"
import "core:testing"
import "mirai:std/base"
import "mirai:std/serial"

@(private="file")
read_primitives :: proc(t:^testing.T,s:^Test_Kinds,source:string,values:rawptr,$T:typeid) -> bool {
    r:=Reading{raw=source}
    data,_,ok:=tree_source_read(&r)
    if !testing.expectf(t,ok,"%s in %q",r.problem,source) {return false}
    return load_primitives(t,s,data,values,T)
}

@(private="file")
load_primitives :: proc(t:^testing.T,s:^Test_Kinds,data:Tree_Data,values:rawptr,$T:typeid) -> bool {
    textures:=make([]u32,len(data.images),context.temp_allocator)
    if !testing.expect(t,tree_load(&s.tree,data,{textures=textures})) {return false}
    serial.schema_init(&s.schema)
    type,added:=serial.schema_add(&s.schema,T)
    if !testing.expect(t,added) {return false}
    host:=test_host(&s.host,&s.schema,type,values)
    host.edit=test_edit
    ok:=tree_instance_init(&s.instance,&s.tree,host)
    f:=s.instance.failure
    return testing.expectf(t,ok,"node %d %v %s",f.node,f.binding,serial.text_field(f.reason[:]))
}

@(private="file")
destroy_primitives :: proc(s:^Test_Kinds) {
    tree_instance_destroy(&s.instance)
    tree_destroy(&s.tree)
    serial.schema_destroy(&s.schema)
}

@(test)
multiline_source_fields_reveal_wrap_scroll_and_respect_read_only :: proc(t:^testing.T) {
    for locked in ([2]bool{false,true}) {
        Notes :: struct {nick:[512]u8}
        values:Notes
        base.text_set(values.nick[:],"a\nb\nc\nd\ne\nf")
        s:Test_Kinds
        defer destroy_primitives(&s)
        raw:=fmt.tprintf(`{{"version":1,"id":"00000000000000010000000000000001","nodes":[
            {{"kind":"Field","name":"note","bind_value":"Test.nick","width":80,"height":50,
             "multiline":true,"read_only":%v}}]}}`,locked)
        if !read_primitives(t,&s,raw,&values,Notes) {return}
        ctx:Context
        if !testing.expect(t,test_context_init(&ctx,TEST_FONT)) {return}
        defer context_destroy(&ctx)
        input:=test_input()
        test_frame(&ctx,&input,test_kinds_build,&s)
        input.pointer={10,10}
        test_press(&input);test_release(&input)
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect(t,ctx.edit.multiline && ctx.edit.read_only==locked)
        input.modifiers={.Primary}
        test_key(&input,.A)
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect(t,ctx.edit.scroll_y>0 && ctx.edit.wrap>0)
        high:=ctx.edit.scroll_y
        input.modifiers={}
        input.wheel.y=1
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect(t,ctx.edit.scroll_y<high)
        test_type(&input,"abc")
        test_frame(&ctx,&input,test_kinds_build,&s)
        input.modifiers={.Shift}
        test_key(&input,.Enter)
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect_value(t,text_edit_value(&ctx.edit),base.text_get(values.nick[:]) if locked else "abc\n")
        input.modifiers={}
        for _ in 0..<30 {
            test_type(&input,"0123456789")
            test_frame(&ctx,&input,test_kinds_build,&s)
        }
        test_key(&input,.Enter)
        test_frame(&ctx,&input,test_kinds_build,&s)
        changes:=0
        for &e in s.events[:s.event_count] {
            if e.kind==.Changed {
                changes+=1
                testing.expect(t,tree_commit_event(&s.instance,&e,&s.host.host))
            }
        }
        testing.expect_value(t,changes,int(!locked))
        note:=base.text_get(values.nick[:])
        if locked {testing.expect_value(t,note,"a\nb\nc\nd\ne\nf")} else {
            testing.expect(t,len(note)==304 && note[:4]=="abc\n" && note[294:]=="0123456789")
        }
    }
}

@(test)
display_selection_uses_the_laid_out_spans_and_copies_plain_text :: proc(t:^testing.T) {
    for c in ([2]struct{kind,label:string}{
        {"Text","Hello world π"},
        {"Rich_Text","Hello <link=info><b>wo</b><i>rl</i><code>d</code></link> π"},
    }) {
        s:Test_Kinds
        defer destroy_primitives(&s)
        raw:=fmt.tprintf(`{{"version":1,"id":"00000000000000010000000000000001","nodes":[
            {{"kind":"%s","name":"label","text":"%s","selectable":true,"width":240}}]}}`,c.kind,c.label)
        if !read_primitives(t,&s,raw,nil,Test_Player) {return}
        ctx:Context
        if !testing.expect(t,test_context_init(&ctx,TEST_FONT)) {return}
        defer context_destroy(&ctx)
        clip:[64]u8
        ctx.clipboard_user=&clip
        ctx.clipboard_set=proc(user:rawptr,value:string) {base.text_set((^[64]u8)(user)[:],value)}
        input:=test_input()
        test_frame(&ctx,&input,test_kinds_build,&s)
        r:=test_rect(t,&ctx,tree_element_id(&ctx,"label"))
        input.pointer={r.x+1,r.y+3}
        test_press(&input)
        test_frame(&ctx,&input,test_kinds_build,&s)
        input.pointer.x=r.x+text_width(&ctx.font,"Hello",16)
        test_frame(&ctx,&input,test_kinds_build,&s)
        test_release(&input)
        input.modifiers={.Primary}
        test_key(&input,.C)
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect_value(t,base.text_get(clip[:]),"Hello")
        input.pointer.x=r.x+text_width(&ctx.font,"Hello w",16)
        test_press(&input,2);test_release(&input)
        test_key(&input,.C)
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect_value(t,base.text_get(clip[:]),"world")
        test_key(&input,.A);test_key(&input,.C)
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect_value(t,base.text_get(clip[:]),"Hello world π")
        if c.kind=="Rich_Text" {
            spans:=ctx.layout.spans[:ctx.layout.span_count]
            if !testing.expect_value(t,len(spans),5) {return}
            testing.expect(t,spans[1].widget!=0 && spans[1].widget==spans[2].widget && spans[2].widget==spans[3].widget)
            testing.expect(t,spans[1].font==FONT_SEMIBOLD && spans[3].font==FONT_MONO)
        }
    }
}

@(test)
split_panes_clamp_the_two_axes_and_write_the_local_ratio :: proc(t:^testing.T) {
    for dir,axis in ([2]string{"row","column"}) {
        raw:=fmt.tprintf(`{{"version":1,"id":"00000000000000010000000000000001","state":{{"ratio":0.25}},"nodes":[
            {{"kind":"Split_Pane","name":"split","direction":"%s","bind_value":"$ratio",
             "width":206,"height":206,"min_pane":40,"children":[{{"kind":"Box"}},{{"kind":"Box"}}]}}]}}`,dir)
        s:Test_Kinds
        defer destroy_primitives(&s)
        if !read_primitives(t,&s,raw,nil,Test_Player) {return}
        ctx:Context
        if !testing.expect(t,test_context_init(&ctx,TEST_SMALL)) {return}
        defer context_destroy(&ctx)
        input:=test_input()
        test_frame(&ctx,&input,test_kinds_build,&s)
        handle:=id_derive(&ctx,tree_element_id(&ctx,"split"),"divider")
        rect:=test_rect(t,&ctx,handle)
        test_point(&input,rect)
        testing.expect_value(t,input.pointer[axis],f32(53))
        test_press(&input)
        test_frame(&ctx,&input,test_kinds_build,&s)
        for end,i in ([2]f32{-100,500}) {
            input.pointer[axis]=end
            test_frame(&ctx,&input,test_kinds_build,&s)
            testing.expect_value(t,ctx.cursor,.Resize_Horizontal if axis==0 else .Resize_Vertical)
            ratio:=bound_number(nil,s.instance.bounds[0].value)
            testing.expect(t,test_near(f32(ratio),0.2 if i==0 else 0.8))
            center:=rect_center(test_rect(t,&ctx,handle))
            testing.expect_value(t,center[axis],f32(43 if i==0 else 163))
        }
    }
}

@(test)
color_picker_writes_display_bytes_or_linear_floats_with_alpha :: proc(t:^testing.T) {
    Values :: struct {linear:[4]f32,bytes:[4]u8,swatch:Color}
    for name in ([3]string{"linear","bytes","swatch"}) {
        v:=Values{linear={1,0,0,0.5},bytes={255,0,0,128},swatch={255,0,0,128}}
        raw:=fmt.tprintf(`{{"version":1,"id":"00000000000000010000000000000001","nodes":[
            {{"kind":"Color_Picker","name":"color","bind_value":"Test.%s"}}]}}`,name)
        s:Test_Kinds
        defer destroy_primitives(&s)
        if !read_primitives(t,&s,raw,&v,Values) {return}
        ctx:Context
        if !testing.expect(t,test_context_init(&ctx,TEST_SMALL)) {return}
        defer context_destroy(&ctx)
        input:=test_input()
        test_frame(&ctx,&input,test_kinds_build,&s)
        root:=tree_element_id(&ctx,"color")
        for part in ([2]string{"sv","alpha"}) {
            area:=test_rect(t,&ctx,id_derive(&ctx,root,part))
            test_point(&input,area)
            if part=="alpha" {input.pointer.x=area.x+area.w-1}
            test_press(&input);test_release(&input)
            test_frame(&ctx,&input,test_kinds_build,&s)
            changed:=false
            for &e in s.events[:s.event_count] {
                if e.kind==.Changed {changed=tree_commit_event(&s.instance,&e,&s.host.host)}
            }
            testing.expectf(t,changed,"%s %s",name,part)
            if name=="linear" {
                testing.expect(t,test_near(v.linear.r,0.214,0.001) && test_near(v.linear.g,0.051,0.001))
                testing.expect_value(t,v.linear.a,f32(1 if part=="alpha" else 0.5))
            } else {
                testing.expect_value(t,v.bytes if name=="bytes" else v.swatch,Color{128,64,64,255 if part=="alpha" else 128})
            }
        }
    }
}

@(test)
vectors_flatten_once_and_reject_invalid_geometry :: proc(t:^testing.T) {
    for c in ([?]struct{path:string,fill,valid:bool}{
        {"M0 0H20v10h-10V20L0 20Z",true,true},
        {"m1,1 2 2 l2 -2 q2 3 4 0 C10 0 11 0 12 2z",true,true},
        {"M1 2 Q6 4 8 5c2 0 2 3 4-2 M12 10l1 2",false,true},
        {"M.5 1e1L2.5-2",false,true},
        {"M2 10A8 4 30 1 1 14 12a0 2 0 0 1 1 1",false,true},
        {"M1 2A3 3 0 2 1 5 5",false,false},{"M0 0a1 1 0 0 -1 1 2",false,false},
        {"M1 1",false,false},{"L2 3",false,false},{"M0 0 A1 1",false,false},
        {"M0 0 L9",false,false},{"M0 0 Q2 3",false,false},{"M1 2Z1 1",false,false},
        {"M0 0L1 2",true,false},{"M1 1 L2e999 2",false,false},{"M0 0h1,",false,false},
        {"M1 1vNaN",false,false},{"M1 2H1e- V2",false,false},{"M0 0L1,,2",false,false},
    }) {
        raw:=fmt.tprintf(`{{"version":1,"id":"00000000000000010000000000000001","nodes":[
            {{"kind":"Image","width":96,"height":48,"vector":{{
             "path":"%s","view":[0,0,24,24],"fill":%v,"stroke":1}}}}]}}`,c.path,c.fill)
        r:=Reading{raw=raw}
        data,_,read:=tree_source_read(&r)
        if !testing.expect(t,read,r.problem) {return}
        s:Test_Kinds
        ok:=tree_load(&s.tree,data,{textures=[]u32{0}})
        if !testing.expectf(t,ok==c.valid,"%s: %v",c.path,ok) || !ok {continue}
        defer tree_destroy(&s.tree)
        v:=s.tree.images[0].vector
        if !testing.expect(t,v!=nil) {return}
        testing.expect_value(t,len(v.indices)>0,c.fill)
        if c.path[0]=='m' {testing.expect(t,len(v.points)>10 && v.points[1]=={3,3})}
        if !testing.expect(t,tree_instance_init(&s.instance,&s.tree,nil)) {return}
        defer tree_instance_destroy(&s.instance)
        ctx:Context
        if !testing.expect(t,test_context_init(&ctx,TEST_SMALL)) {return}
        defer context_destroy(&ctx)
        input:=test_input()
        frame:=test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect(t,len(frame.vertices)>0)
        for vert in frame.vertices {
            testing.expect(t,tree_finite(vert.position.x,vert.position.y))
            testing.expect(t,vert.position.x>=20 && vert.position.x<=76)
        }
    }
}

@(test)
standard_widgets_link_with_parameters_and_slots_and_build_without_allocations :: proc(t:^testing.T) {
    Row :: struct {label:[16]u8,open:bool,depth,index:i32}
    Model :: struct {rows:[3]Row}
    read :: proc(t:^testing.T,source:string,lib:^Doc_Lib) -> (result:Doc_Lib,ok:bool) {
        r:=Reading{raw=source,assets={resolve=proc(user:rawptr,path,kinds:string) -> (base.Asset_Id,string) {
            return {1,2},""
        }}}
        widget,uses,loaded:=tree_source_read(&r,{user=lib,load=proc(user:rawptr,id:base.Asset_Id) -> (Doc_Lib,string) {
            return (^Doc_Lib)(user)^,""
        }})
        if !testing.expectf(t,loaded,"%s",r.problem) {return}
        linked,valid:=tree_link(widget,uses)
        if !testing.expect(t,valid) {return}
        return {id={1,2},data=widget,linked=linked},true
    }
    theme,ok:=read(t,string(#load("../plugins/ui_controls/assets/theme.ui")),nil)
    if !ok {return}
    theme.name="theme"
    for c in ([?]struct{name,source,args,children,button,shown:string,item:int}{
        {"tabs",string(#load("../plugins/ui_controls/assets/tabs.ui")),
         `"items":"Test.rows","tab_style":"custom"`,
         `{"kind":"Text","text":"A"},{"kind":"Text","text":"B"},{"kind":"Text","text":"C"}`,"tab","C",3},
        {"collapsible",string(#load("../plugins/ui_controls/assets/collapsible.ui")),
         `"title":"Options"`,`{"kind":"Text","text":"Expanded"}`,"expand","Expanded",0},
        {"table",string(#load("../plugins/ui_controls/assets/table.ui")),
         `"rows":"Test.rows","headers":"Test.rows"`,`{"kind":"Text","text":"{label}"}`,"heading","Third ↑",3},
        {"tree_view",string(#load("../plugins/ui_controls/assets/tree_view.ui")),
         `"rows":"Test.rows"`,`{"kind":"Text","text":"Child"}`,"toggle","Child",3},
    }) {
        lib,loaded:=read(t,c.source,&theme)
        if !loaded {continue}
        lib.name=c.name
        raw:=fmt.tprintf(`{{"version":1,"id":"00000000000000010000000000000001","use":["plugins/ui_controls/%s.ui"],
            "tokens":{{"accent":"#123456"}},"styles":{{"custom":{{"fill":"accent","size":16}}}},
            "nodes":[{{"kind":"%s","name":"widget","width":300,%s,"children":[%s]}}]}}`,
            c.name,c.name,c.args,c.children)
        outer,valid:=read(t,raw,&lib)
        if !valid {continue}
        linked:=outer.linked
        values:Model
        for label,i in ([3]string{"First","Second","Third"}) {
            base.text_set(values.rows[i].label[:],label)
            values.rows[i].depth,values.rows[i].index=i32(i),i32(i)
        }
        s:Test_Kinds
        defer destroy_primitives(&s)
        if !load_primitives(t,&s,linked,&values,Model) {continue}
        counter:Test_Counter
        desc:=TEST_FONT
        desc.allocator=test_counter(&counter,context.allocator)
        ctx:Context
        if !testing.expect(t,test_context_init(&ctx,desc)) {return}
        defer context_destroy(&ctx)
        input:=test_input()
        test_frame(&ctx,&input,test_kinds_build,&s)
        test_frame(&ctx,&input,test_kinds_build,&s)
        if c.name=="tabs" {
            testing.expect_value(t,s.tree.styles[s.tree.nodes[2].style].fill,Color{18,52,86,255})
            testing.expect(t,test_paint(&ctx,"A")!=nil && test_paint(&ctx,"C")==nil)
        }
        if c.name=="tree_view" {
            first:=test_text_rect(&ctx,"First")
            third:=test_text_rect(&ctx,"Third")
            testing.expect_value(t,third.x-first.x,f32(32))
        }
        if c.name=="collapsible" {
            testing.expect_value(t,s.tree.nodes[0].layout.height.kind,Size_Kind.Fit)
            testing.expect(t,test_paint(&ctx,"Expanded")==nil)
            testing.expect_value(t,s.tree.styles[s.tree.nodes[1].style].fill,Color{33,39,53,255})
        }
        if c.item>0 {id_push(&ctx,id(&ctx,"item",c.item))}
        button:=tree_element_id(&ctx,fmt.tprintf("widget/%s",c.button))
        if c.item>0 {id_pop(&ctx)}
        test_point(&input,test_rect(t,&ctx,button))
        test_press(&input);test_release(&input)
        test_frame(&ctx,&input,test_kinds_build,&s)
        for &event in s.events[:s.event_count] {
            if event.kind==.Changed {testing.expect(t,tree_commit_event(&s.instance,&event,&s.host.host))}
        }
        test_frame(&ctx,&input,test_kinds_build,&s)
        if c.name=="tree_view" {testing.expect(t,values.rows[2].open && !values.rows[0].open)}
        testing.expectf(t,test_paint(&ctx,c.shown)!=nil,"%s should show %s",c.name,c.shown)
        if c.name=="table" || c.name=="collapsible" {
            test_press(&input);test_release(&input)
            test_frame(&ctx,&input,test_kinds_build,&s)
            test_frame(&ctx,&input,test_kinds_build,&s)
            if c.name=="table" {testing.expect(t,test_paint(&ctx,"Third ↓")!=nil)}
            else {testing.expect(t,test_paint(&ctx,"Expanded")==nil)}
        }
        requests:=counter.requests
        {
            context.allocator=desc.allocator
            context.temp_allocator=desc.allocator
            for _ in 0..<3 {test_frame(&ctx,&input,test_kinds_build,&s)}
        }
        testing.expect_value(t,counter.requests,requests)
        testing.expect_value(t,dropped_total(&ctx.stats),u32(0))
        testing.expect_value(t,ctx.stats.layout_errors,u32(0))
    }
}

@(test)
primitive_source_rejects_wrong_kinds_invalid_views_and_missing_panes :: proc(t:^testing.T) {
    for node in ([?]string{
        `{"kind":"Field","selectable":true}`,`{"kind":"Text","multiline":true}`,
        `{"kind":"Rich_Text","read_only":true}`,`{"kind":"Field","read_only":1}`,
        `{"kind":"Image","vector":{"path":"M1 2L3 4","view":[0,24]}}`,
        `{"kind":"Image","vector":{"path":"M1 2L3 4","view":[10,10,10]}}`,
        `{"kind":"Image","vector":{"path":"M1 2L3 4","stroke":-1}}`,
        `{"kind":"Image","vector":{"path":"M1 2L3 4","fill":false}}`,
        `{"kind":"Text","vector":{"path":"M1 2L3 4"}}`,
        `{"kind":"Split_Pane","children":[{"kind":"Box"}]}`,
        `{"kind":"Split_Pane","children":[{"kind":"Box"},{"kind":"Box"},{"kind":"Box"}]}`,
        `{"kind":"Split_Pane","min_pane":-1,"children":[{"kind":"Box"},{"kind":"Box"}]}`,
    }) {
        r:=Reading{raw=fmt.tprintf(`{{"version":1,"id":"00000000000000010000000000000001","nodes":[%s]}}`,node)}
        _,_,ok:=tree_source_read(&r)
        testing.expectf(t,!ok && r.problem!="","expected a source error for %s",node)
    }
    testing.expect(t,binding_accepts(.Ratio,{kind=.Float,size=4},{},{}))
    testing.expect(t,!binding_accepts(.Ratio,{kind=.Int,size=4},{},{}))
}

@(test)
vector_smooth_controls_arcs_and_fill_edges_share_the_view :: proc(t:^testing.T) {
    parse :: proc(v:^Vector,path:string,fill:=false) -> bool {
        return vector_parse(v,{view={24,24},path={length=u32(len(path))},fill=fill,
                            stroke=0 if fill else 1},transmute([]u8)path,context.allocator)
    }
    for pair in ([?][2]string{
        {"M2 8C4 2 6 2 8 8s4 6 6 0S18 2 20 8","M2 8C4 2 6 2 8 8C10 14 12 14 14 8C16 2 18 2 20 8"},
        {"M2 8Q5 2 8 8t6 0T20 8","M2 8Q5 2 8 8Q11 14 14 8Q17 2 20 8"},
        {"M2 8T8 8S14 2 20 8","M2 8Q2 8 8 8C8 8 14 2 20 8"},
    }) {
        a,b:Vector
        defer vector_free(&a)
        defer vector_free(&b)
        if !testing.expect(t,parse(&a,pair[0]) && parse(&b,pair[1])) {return}
        if !testing.expect_value(t,len(a.points),len(b.points)) {return}
        for point,i in a.points {testing.expect_value(t,point,b.points[i])}
        testing.expect(t,len(a.points)<50)
    }
    ctx:Context
    if !testing.expect(t,test_context_init(&ctx,TEST_SMALL)) {return}
    defer context_destroy(&ctx)
    for path in ([2]string{"M4 12A8 8 0 0120 12a8 8 0 0 1-16 0Z",
                           "M4 12A8 8 0 0 0 20 12a8 8 0 0 0-16 0Z"}) {
        v:Vector
        defer vector_free(&v)
        if !testing.expect(t,parse(&v,path,true)) {return}
        testing.expect(t,!v.clipped && len(v.indices)/3<30 && len(v.points)>16)
        testing.expect(t,v.outward[0].x<0)
        frame_begin(&ctx,test_input())
        ctx.draw.clip_depth=CLIP_DEPTH
        draw_vector(&ctx,&v,{0,0,48,48},{255,255,255,255},{})
        ctx.draw.clip_depth=0
        frame:=frame_end(&ctx)
        testing.expect_value(t,ctx.stats.dropped_clips,u32(0))
        testing.expect_value(t,len(frame.vertices),len(v.indices)+6*len(v.points))
        transparent:=0
        for vertex in frame.vertices {if vertex.color.a==0 {transparent+=1}}
        testing.expect_value(t,transparent,3*len(v.points))
    }
    for path in ([3]string{"M-2 2L12 2L12 12Z","M2 2H22V22H2ZM6 6V18H18V6Z","M2 2H22V22H2Z"}) {
        v:Vector
        defer vector_free(&v)
        if !testing.expect(t,parse(&v,path,true)) {return}
        testing.expect_value(t,v.clipped,path[1]=='-')
        if len(v.contours)>1 {testing.expect(t,v.outward[4].x>0 && v.outward[4].y>0)}
        frame_begin(&ctx,test_input())
        draw_vector(&ctx,&v,{0,0,24,24},{255,255,255,255},{})
        frame:=frame_end(&ctx)
        for vertex in frame.vertices {testing.expect(t,vertex.position.x>=0)}
        if len(v.points)==4 {
            fringe:=frame.vertices[len(v.indices):]
            testing.expect_value(t,fringe[0].position.x-fringe[5].position.x,f32(1))
        }
    }
}

@(test)
a_nested_switcher_at_its_root_passes_back_to_the_outer_page :: proc(t:^testing.T) {
    source :: `{"version":1,"id":"00000000000000010000000000000001",
        "state":{"page":"Home","tab":"Audio"},
        "nodes":[{"kind":"Switcher","bind_value":"$page","width":200,"height":100,"children":[
            {"kind":"Button","name":"Home","width":80,"height":26,"set":{"$page":"Options"}},
            {"kind":"Switcher","name":"Options","bind_value":"$tab","children":[
                {"kind":"Button","name":"Audio","width":80,"height":26,"back":true}]}]}]}`
    s:Test_Kinds
    defer destroy_primitives(&s)
    value:bool
    if !read_primitives(t,&s,source,&value,bool) {return}
    ctx:Context
    if !testing.expect(t,test_context_init(&ctx,TEST_FONT)) {return}
    defer context_destroy(&ctx)
    ctx.navigation=true
    input:=test_input()
    test_frame(&ctx,&input,test_kinds_build,&s)
    for action in 0..<3 {
        ctx.focus,ctx.focus_ring=tree_element_id(&ctx,"Home"),true
        input.pad={.Accept}
        test_frame(&ctx,&input,test_kinds_build,&s)
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect_value(t,bound_bytes(nil,s.instance.bounds[0].value),"Options")
        ctx.focus,ctx.focus_ring=tree_element_id(&ctx,"Audio"),true
        switch action {
        case 0: input.pad={.Accept}
        case 1: input.pad={.Cancel}
        case 2: test_key(&input,.Escape)
        }
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect_value(t,ctx.escape_used,action!=0)
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect_value(t,bound_bytes(nil,s.instance.bounds[0].value),"Home")
        testing.expect_value(t,bound_bytes(nil,s.instance.bounds[2].value),"Audio")
        testing.expect_value(t,ctx.focus,tree_element_id(&ctx,"Home"))
    }
}

@(test)
set_ternaries_resolve_both_members_of_the_target_enum :: proc(t:^testing.T) {
    Page :: enum u8 {Pause,Playing=7}
    Shell :: struct {page:Page}
    shell:Shell
    s:Test_Kinds
    defer destroy_primitives(&s)
    source :: `{"version":1,"id":"00000000000000010000000000000001","state":{"ready":true},
        "nodes":[{"kind":"Button","set":{"Test.page":"$ready ? Playing : Pause",
                                         "$ready":"!$ready"}}]}`
    if !read_primitives(t,&s,source,&shell,Shell) {return}
    for want in ([2]Page{.Playing,.Pause}) {
        tree_values_refresh(&s.instance,&s.host.host,0)
        b:=Tree_Build{tree=&s.tree,instance=&s.instance,desc={events=s.events[:]}}
        actions_apply(&b,0,0,-1,0,raw_data(s.instance.values))
        if !testing.expect_value(t,b.count,1) {return}
        testing.expect(t,tree_commit_event(&s.instance,&s.events[0],&s.host.host))
        testing.expect_value(t,shell.page,want)
    }
}

@(test)
drawing_after_close_starts_at_the_initial_point :: proc(t:^testing.T) {
    for segment in ([?]string{"L10 12","l6 7","H10","h6","V12","v7",
        "C7 9 8 9 10 12","c3 4 4 4 6 7","S8 9 10 12","s4 4 6 7",
        "Q7 9 10 12","q3 4 6 7","T10 12","t6 7","A6 6 0 0 1 10 12","a6 6 0 0 1 6 7"}) {
        paths:[2]Vector
        defer for &v in paths {vector_free(&v)}
        for prefix,i in ([2]string{"M4 5H8V9L4 5z","M4 5H8V9L4 5ZM4 5"}) {
            path:=fmt.tprintf("%s%s",prefix,segment)
            ok:=vector_parse(&paths[i],{view={24,24},path={length=u32(len(path))},stroke=1},
                             transmute([]u8)path,context.allocator)
            if !testing.expect(t,ok,path) {return}
        }
        a,b:=&paths[0],&paths[1]
        if !testing.expect_value(t,len(a.contours),2) {return}
        testing.expect(t,a.contours[0].closed && !a.contours[1].closed)
        testing.expect_value(t,a.points[a.contours[1].first],[2]f32{4,5})
        if !testing.expect_value(t,len(a.points),len(b.points)) {return}
        for point,i in a.points {testing.expect_value(t,point,b.points[i])}
    }
}
