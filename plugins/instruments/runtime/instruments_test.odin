package instruments

import "core:math"
import "core:mem"
import "core:testing"
import "mirai:ui"

Painter :: #type proc(ctx:^ui.Context,node:ui.Draw_Node)
STYLE :: ui.Draw_Node{
    rect={10,20,200,100},stroke_width=4,radius={6,5,-4,3},
    fill={20,21,22,255},stroke={80,90,100,255},track={100,70,40,240},
    mark={200,160,90,200},knob={238,99,50,255},
    text={font=ui.FONT_MONO,size=14,color={255,245,235,255},letter_spacing=0.1},
}
SMALL :: ui.Context_Desc{
    no_font=true,max_vertices=32768,max_widgets=16,max_elements=32,max_shapes=512,
}

rgba :: proc(c:ui.Color) -> [4]f32 {
    return [4]f32{f32(c.r),f32(c.g),f32(c.b),f32(c.a)}/255
}

paint :: proc(ctx:^ui.Context,draw:Painter,bytes:[]u8,node:=STYLE) -> ui.Frame {
    n:=node
    n.data=bytes
    ui.frame_begin(ctx,{size={300,300}})
    {
        context.allocator=mem.panic_allocator()
        context.temp_allocator=mem.panic_allocator()
        draw(ctx,n)
    }
    return ui.frame_end(ctx)
}

colored :: proc(f:ui.Frame,c:ui.Color,kind:=ui.Quad_Kind.Solid) -> int {
    count:=0
    for v in f.vertices {
        if ui.quad_kind(v.quad)==kind && v.color==rgba(c) {count+=1}
    }
    return count
}

@(test)
dial_sweep_divisions_warning_and_pointer :: proc(t:^testing.T) {
    ctx:ui.Context
    if !testing.expect(t,ui.context_init(&ctx,SMALL)) {return}
    defer ui.context_destroy(&ctx)
    for mode in Gauge_Mode {
        g:=Gauge{value=15,min=10,max=30,start_deg=450,end_deg=270,ticks=4,warning=0.75,mode=mode}
        f:=paint(&ctx,draw_gauge,mem.ptr_to_bytes(&g))
        if !testing.expect_value(t,len(f.shapes),4+int(mode==.Both)) {continue}
        track:=f.shapes[1]
        testing.expect_value(t,track.stroke,rgba(STYLE.track))
        testing.expect_value(t,track.radii.xy,[2]f32{0.25,1})
        testing.expect_value(t,track.params.x,STYLE.stroke_width)
        testing.expect_value(t,track.params.z,f32(-0.5))
        if mode!=.Needle {
            testing.expect_value(t,f.shapes[2].stroke,rgba(STYLE.mark))
            testing.expect_value(t,f.shapes[2].params.z,f32(-0.125))
        }
        band:=f.shapes[2+int(mode!=.Needle)]
        testing.expect_value(t,band.stroke,rgba(STYLE.knob))
        testing.expect_value(t,band.radii.x,f32(0.875))
        testing.expect_value(t,band.params.z,f32(-0.125))
        testing.expect_value(t,colored(f,STYLE.knob)>0,mode!=.Arc)
        testing.expect_value(t,colored(f,STYLE.stroke),5*12)
    }
}

@(test)
progress_segments_and_lamp_palette :: proc(t:^testing.T) {
    ctx:ui.Context
    if !testing.expect(t,ui.context_init(&ctx,SMALL)) {return}
    defer ui.context_destroy(&ctx)
    for count in ([?]i32{0,1,4}) {
        p:=ProgressRing{value=0.375,segments=count}
        f:=paint(&ctx,draw_progress_ring,mem.ptr_to_bytes(&p))
        if !testing.expect_value(t,len(f.shapes),7 if count==4 else 3) {continue}
        testing.expect_value(t,f.shapes[1].stroke,rgba(STYLE.track))
        testing.expect_value(t,f.shapes[2].stroke,rgba(STYLE.mark))
        if count==4 {
            testing.expect(t,f.shapes[2].params.z<0.25)
            testing.expect_value(t,f.shapes[4].params.z,f.shapes[2].params.z*0.5)
        } else {testing.expect_value(t,f.shapes[2].params.z,f32(0.375))}
    }
    for state in Light_State {
        lamp:=StatusLight{state}
        f:=paint(&ctx,draw_status_light,mem.ptr_to_bytes(&lamp))
        if !testing.expect_value(t,len(f.shapes),1) {continue}
        palette:=[Light_State]ui.Color{
            .Off=STYLE.track,.OK=STYLE.mark,.Warn=STYLE.knob,.Alert=STYLE.fill,
        }
        testing.expect_value(t,f.shapes[0].fill,rgba(palette[state]))
        testing.expect_value(t,f.shapes[0].stroke,rgba(STYLE.stroke))
        testing.expect_value(t,f.shapes[0].radii,STYLE.radius)
        testing.expect_value(t,f.shapes[0].params.x,STYLE.stroke_width)
    }
}

@(test)
tapes_scroll_across_north_and_draw_styled_labels :: proc(t:^testing.T) {
    ctx:ui.Context
    desc:=SMALL
    desc.no_font=false
    desc.font_sizes=[]i32{14}
    if !testing.expect(t,ui.context_init(&ctx,desc)) {return}
    defer ui.context_destroy(&ctx)
    for letter,i in ([?]string{"N","E","S","W"}) {
        tape:=Compass{heading_deg=f32(i*90)}
        f:=paint(&ctx,draw_compass,mem.ptr_to_bytes(&tape))
        if !testing.expect_value(t,colored(f,STYLE.text.color,.Glyph),6) {continue}
        glyph:ui.Vertex
        for v in f.vertices {
            if ui.quad_kind(v.quad)==.Glyph {glyph=v;break}
        }
        // The atlas UV distinguishes letters and the selected font.
        ui.frame_begin(&ctx,{size={300,300}})
        s:=STYLE.text
        width:=ui.text_width(&ctx.font,letter,s.size,int(s.font),s.letter_spacing)
        ui.draw_text_decorated(&ctx,letter,110-width*0.5,68,s)
        expected:=ui.frame_end(&ctx)
        if testing.expect_value(t,len(expected.vertices),6) {
            testing.expect_value(t,glyph.uv,expected.vertices[0].uv)
            testing.expect_value(t,glyph.position,expected.vertices[0].position)
        }
    }
    for heading in ([?]f32{350,-10,710}) {
        tape:=Compass{span_deg=100,heading_deg=heading,count=4}
        tape.markers[0]={0,.Dot}
        tape.markers[1]={15,.Triangle}
        tape.markers[2]={-30,.Bar}
        tape.markers[3]={180,.Dot}
        f:=paint(&ctx,draw_compass,mem.ptr_to_bytes(&tape))
        if !testing.expect_value(t,len(f.shapes),2) {continue}
        testing.expect_value(t,f.shapes[0].radii,STYLE.radius)
        testing.expect_value(t,f.shapes[1].bounds,[4]f32{124,94,12,12})
        testing.expect_value(t,f.shapes[1].fill,rgba(STYLE.mark))
        testing.expect_value(t,colored(f,STYLE.knob),3)
        testing.expect(t,colored(f,STYLE.track)>0)
        testing.expect_value(t,colored(f,STYLE.text.color,.Glyph),6)
    }
    for vertical in ([?]bool{true,false}) {
        scale:=Scale{value=-1,step=2,divisions=4,major_every=2,vertical=vertical}
        f:=paint(&ctx,draw_scale,mem.ptr_to_bytes(&scale))
        testing.expect(t,colored(f,STYLE.text.color,.Glyph)>0)
        testing.expect(t,colored(f,STYLE.mark)>0 && colored(f,STYLE.stroke)>0)
        // The first visible tick is -4, one eighth of the way along the ruler.
        if testing.expect(t,len(f.vertices)>7) {
            v:=f.vertices[7].position
            if vertical {testing.expect_value(t,v.x,f32(74))}
            else {testing.expect_value(t,v.y,f32(52))}
            testing.expect(t,abs(v.y-107.5)<=2 if vertical else abs(v.x-35)<=2)
        }
    }
}

@(test)
radar_rings_sweep_contact_position_and_persistence :: proc(t:^testing.T) {
    ctx:ui.Context
    if !testing.expect(t,ui.context_init(&ctx,SMALL)) {return}
    defer ui.context_destroy(&ctx)
    for age in ([?]f32{-1,0,1,2,3}) {
        radar:=Radar{rings=3,sweep_deg=450,persistence=2}
        testing.expect(t,push_contact(&radar,{angle_deg=-270,range=0.5,intensity=0.8,age=age}))
        f:=paint(&ctx,draw_radar,mem.ptr_to_bytes(&radar))
        if !testing.expect_value(t,len(f.shapes),4+int(age<2)) {continue}
        for i in 1..=3 {
            ring:=f.shapes[i]
            testing.expect_value(t,ring.bounds.z,32*f32(i)+4)
            testing.expect_value(t,ring.stroke,rgba(STYLE.stroke if i==3 else STYLE.track))
        }
        testing.expect(t,colored(f,STYLE.knob)>0)
        if age<2 {
            dot:=f.shapes[4]
            testing.expect_value(t,dot.bounds,[4]f32{125,64,12,12})
            testing.expect_value(t,dot.fill,rgba(ui.color_alpha(STYLE.mark,80 if age==1 else 160)))
        }
    }
}

@(test)
signals_keep_newest_entries_in_time_order :: proc(t:^testing.T) {
    ctx:ui.Context
    if !testing.expect(t,ui.context_init(&ctx,SMALL)) {return}
    defer ui.context_destroy(&ctx)
    radar:Radar
    w:=Waveform{min=3,max=258,fill=true}
    {
        context.allocator=mem.panic_allocator()
        for i in 0..<259 {
            push_sample(&w,f32(i))
            push_contact(&radar,{angle_deg=f32(i),intensity=1})
        }
    }
    testing.expect_value(t,w.count,i32(len(w.samples)))
    testing.expect_value(t,radar.count,i32(len(radar.contacts)))
    for i in 0..<len(w.samples) {
        testing.expect_value(t,w.samples[(int(w.first)+i)%len(w.samples)],f32(i+3))
    }
    for i in 0..<len(radar.contacts) {
        c:=radar.contacts[(int(radar.first)+i)%len(radar.contacts)]
        testing.expect_value(t,c.angle_deg,f32(i+195))
    }
    for fill in ([?]bool{true,false}) {
        w.fill=fill
        f:=paint(&ctx,draw_waveform,mem.ptr_to_bytes(&w))
        testing.expect(t,!f.overflow && colored(f,STYLE.mark)>0)
        testing.expect_value(t,colored(f,STYLE.track),255*6 if fill else 0)
        if fill && testing.expect(t,len(f.vertices)>1535) {
            testing.expect_value(t,f.vertices[6].position.xy,[2]f32{10,120})
            testing.expect_value(t,f.vertices[1531].position.xy,[2]f32{210,20})
        }
    }
}

valid_frame :: proc(f:ui.Frame) -> bool {
    if f.overflow || len(f.commands)==0 {return false}
    total:=0
    for cmd in f.commands {
        if int(cmd.first)!=total || cmd.count%3!=0 {return false}
        total+=int(cmd.count)
    }
    if total!=len(f.vertices) {return false}
    for v in f.vertices {
        for x in v.position {if !finite(x) {return false}}
        for x in v.uv {if !finite(x) {return false}}
        for x in v.color {if !finite(x) {return false}}
    }
    for s in f.shapes {
        for x in s.bounds {if !finite(x) {return false}}
        for x in s.params {if !finite(x) {return false}}
        for x in s.radii {if !finite(x) {return false}}
    }
    return true
}

@(test)
malformed_data_never_escapes_draw_bounds :: proc(t:^testing.T) {
    ctx:ui.Context
    if !testing.expect(t,ui.context_init(&ctx,SMALL)) {return}
    defer ui.context_destroy(&ctx)
    nan,inf:=math.nan_f32(),math.inf_f32(1)
    testing.expect(t,!push_sample(nil,0) && !push_contact(nil,{}))
    testing.expect_value(t,fraction(0,-max(f32),max(f32)),f32(0.5))
    testing.expect_value(t,fraction(1,2,1),f32(0))
    testing.expect_value(t,fraction(1,1,1),f32(0))
    for x in ([?]f32{nan,inf,-inf,-max(f32),max(f32),0,1e-37}) {
        for count in ([?]i32{min(i32),max(i32)}) {
            g:=Gauge{value=x,min=2,max=1,start_deg=x,end_deg=-x,ticks=count,warning=x}
            p:=ProgressRing{value=x,min=x,max=1,start_deg=x,segments=count}
            c:=Compass{heading_deg=x,span_deg=x,count=count}
            c.markers[0].angle_deg=x
            s:=Scale{value=max(f32),step=x,divisions=count,major_every=count}
            r:=Radar{sweep_deg=x,rings=count,first=count,count=count,persistence=x}
            w:=Waveform{min=1,max=x,count=count,first=count,fill=true}
            lamp:=StatusLight{}
            testing.expect_value(t,push_contact(&r,{x,x,x,x}),finite(x))
            testing.expect_value(t,push_sample(&w,x),finite(x))
            r.contacts[0]={x,x,x,x}
            w.samples[0]=x
            cases:=[?]struct{draw:Painter,data:[]u8}{
                {draw_gauge,mem.ptr_to_bytes(&g)},{draw_progress_ring,mem.ptr_to_bytes(&p)},
                {draw_compass,mem.ptr_to_bytes(&c)},{draw_scale,mem.ptr_to_bytes(&s)},
                {draw_radar,mem.ptr_to_bytes(&r)},{draw_waveform,mem.ptr_to_bytes(&w)},
                {draw_status_light,mem.ptr_to_bytes(&lamp)},
            }
            for pair in cases {
                n:=STYLE
                n.radius.x,n.stroke_width,n.text.size=x,x,x
                testing.expect(t,valid_frame(paint(&ctx,pair.draw,pair.data,n)))
                bad_rects:=[?]ui.Rect{{},{0,0,-4,30},{1,2,1,-3},{nan,0,1,1},{0,1,inf,2}}
                for rect in bad_rects {
                    n.rect=rect
                    testing.expect_value(t,len(paint(&ctx,pair.draw,pair.data,n).commands),0)
                }
                wrong:=pair.data[:len(pair.data)-1]
                testing.expect_value(t,len(paint(&ctx,pair.draw,wrong).commands),0)
            }
        }
    }
}
