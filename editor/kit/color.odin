package kit

import "mirai:ui"

// The square of saturation and value, the bar of hues, the code and the
// channels of a color, all showing the same color. width: of the column it
// is built in.
color_picker :: proc(ctx:^ui.Context,id:ui.Id,p:^ui.Color_Picker,width:f32=216) -> (result:ui.Color_Picker_Result) {
    ui.id_push(ctx,id)
    defer ui.id_pop(ctx)
    before:=p.hsv
    result=ui.color_picker(ctx,p,ui.fixed(150))
    channels:=ui.rgb_color(ui.color_picker_rgb(p))
    column:=(width-2*4)/3
    // The picked color stands over the first channel; its code, over the other two.
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(ui.metric(ctx,"row")),gap=4,align_y=.Center}) {
        swatch:=ui.paint_add(ctx,{kind=.Swatch,fill=channels,stroke=ui.tone(ctx,"border")})
        ui.element_leaf(ctx,{layout={width=ui.fixed(column),height=ui.fixed(ui.metric(ctx,"row"))},custom=swatch})
        buffer:=ui.text_reserve(ctx,8)
        if len(buffer)!=8 {return}
        ui.text_commit(ctx,string(buffer))
        digits:="0123456789ABCDEF"
        buffer[0]='#'
        for channel,i in channels.rgb {buffer[1+i*2]=digits[channel>>4];buffer[2+i*2]=digits[channel&15]}
        length:=7
        r:=ui.text_field(ctx,ui.id(ctx,"hex"),buffer,&length,{filter=.Hex})
        if r.began {result.began=true}
        if r.committed || r.cancelled {result.ended=true}
        if r.changed {
            if rgb,ok:=ui.hex_color(string(buffer[:length]));ok {ui.color_picker_set(p,{f32(rgb.r)/255,f32(rgb.g)/255,f32(rgb.b)/255})}
        }
    }
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(ui.metric(ctx,"row")),gap=4,align_y=.Center}) {
        values:=[3]f64{f64(channels.r),f64(channels.g),f64(channels.b)}
        channels_edit:=vector_field(ctx,ui.id(ctx,"channels"),values[:],{number={integer=true,typed_only=true,min=0,max=255,has_min=true,has_max=true},channels=true})
        for edit in channels_edit.axes {
            result.began|=edit.began
            result.ended|=edit.ended
        }
        if channels_edit.changed {ui.color_picker_set(p,{f32(values[0])/255,f32(values[1])/255,f32(values[2])/255})}
    }
    result.changed=p.hsv!=before
    return
}
