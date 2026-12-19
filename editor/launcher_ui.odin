package editor

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "mirai:ui"

// Shared tokens and layout primitives for the launcher views
// (Projects, New Project, Explore, Friends, Teams, Account, Settings).

// Semantic field and control widths; no launcher text input spans full width.
LAUNCHER_SEARCH_WIDTH   :: f32(200)
LAUNCHER_SEARCH_COMPACT :: f32(156)
LAUNCHER_FIELD_SHORT    :: f32(288)
LAUNCHER_FIELD_PATH     :: f32(328)
LAUNCHER_ICON_BUTTON    :: f32(32)
LAUNCHER_HEADER_HEIGHT  :: f32(40)
LAUNCHER_ROW_HEIGHT     :: f32(52)

// Square icon-only action button with tooltip and accessible label.
@(private)
launcher_icon_button :: proc(ctx:^ui.Context,id:ui.Id,icon:ui.Icon,label:string,variant:="ghost",
                             size:f32=LAUNCHER_ICON_BUTTON,danger:=false,active:=false,disabled:=false,tip:="") -> ui.Interaction {
    color:=ui.tone(ctx,ctx.hot==id?"danger":"text_muted") if danger else {}
    return ui.icon_button(ctx,id,icon,size,variant,tip if tip!="" else label,color,active,disabled)
}

// Standard overflow ("...") icon button opening popup anchored to itself.
@(private)
launcher_overflow_button :: proc(ctx:^ui.Context,id,popup:ui.Id,label:="More options",
                                 size:f32=LAUNCHER_ICON_BUTTON,disabled:=false) -> bool {
    if !launcher_icon_button(ctx,id,ui.icon_user(u8(User_Icon.More)),label,size=size,
                             active=ui.popup_is_open(ctx,popup),disabled=disabled).clicked {return false}
    rect,_:=ui.widget_rect(ctx,id)
    ui.popup_open(ctx,popup,rect)
    return true
}

// Constrained-width text input with semibold label; defaults to LAUNCHER_FIELD_SHORT.
@(private)
launcher_field :: proc(ctx:^ui.Context,name:string,buffer:[]u8,length:^int,label:string,
                       hint:="",password:=false,width:=LAUNCHER_FIELD_SHORT) {
    if ui.box(ctx,{width=ui.grow(0,width),height=ui.FIT,direction=.Column,gap=6,padding={0,4,0,4}}) {
        ui.label(ctx,label,ui.metric(ctx,"font"),ui.tone(ctx,"text"),font=ui.FONT_SEMIBOLD)
        ui.text_field(ctx,ui.id(ctx,name),buffer,length,{placeholder=hint,live=true,height=34,
                      password=password,text={size=ui.metric(ctx,"font")}})
    }
}

// Constrained-width vertical column for launcher forms and confirmation strips.
@(private,deferred_in=launcher_form_end)
launcher_form :: proc(ctx:^ui.Context,max_width:f32=LAUNCHER_FIELD_PATH,gap:f32=8) -> bool {
    ui.box_begin(ctx,{width=ui.grow(0,max_width),height=ui.FIT,direction=.Column,gap=gap})
    return true
}
@(private) launcher_form_end :: proc(ctx:^ui.Context,max_width:f32=LAUNCHER_FIELD_PATH,gap:f32=8) {ui.box_end(ctx,{})}

// Page header bar (40px): optional back button, 24px title, trailing spacer.
@(private,deferred_in=launcher_header_end)
launcher_header :: proc(ctx:^ui.Context,title:string,back:^bool=nil,back_id:ui.Id=0,back_tip:="") -> bool {
    ui.box_begin(ctx,{width=ui.GROW,height=ui.fixed(LAUNCHER_HEADER_HEIGHT),gap=8,align_y=.Center})
    if back!=nil && launcher_icon_button(ctx,back_id,ui.icon_user(u8(User_Icon.Back)),back_tip,size=30).clicked {back^=false}
    ui.label(ctx,title,24,ui.tone(ctx,"text"),font=ui.FONT_SEMIBOLD)
    ui.spacer(ctx)
    return true
}
@(private) launcher_header_end :: proc(ctx:^ui.Context,title:string,back:^bool=nil,back_id:ui.Id=0,back_tip:="") {ui.box_end(ctx,{})}

@(private)
launcher_section_head :: proc(ctx:^ui.Context,title:string,count:=-1) {
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(28),gap=8,align_y=.Center}) {
        ui.label(ctx,title,ui.metric(ctx,"font_heading"),ui.tone(ctx,"text"),0,font=ui.FONT_SEMIBOLD,fade=true)
        if count>=0 {ui.label(ctx,fmt.tprintf("%d",count),ui.metric(ctx,"font_small"),ui.tone(ctx,"text_faint"))}
    }
}

// Centered empty-state container; place optional action controls inside the block.
@(private,deferred_in=launcher_empty_end)
launcher_empty_box :: proc(ctx:^ui.Context,icon:ui.Icon,title:string,height:f32=190,icon_size:f32=32,muted:=true) -> bool {
    ui.box_begin(ctx,{width=ui.GROW,height=ui.fixed(height),direction=.Column,gap=14,align_x=.Center,align_y=.Center})
    ui.icon(ctx,icon,ui.tone(ctx,"text_faint"),icon_size)
    ui.label(ctx,title,ui.metric(ctx,"font_heading"),ui.tone(ctx,muted?"text_muted":"text"),font=ui.FONT_SEMIBOLD)
    return true
}
@(private) launcher_empty_end :: proc(ctx:^ui.Context,icon:ui.Icon,title:string,height:f32=190,icon_size:f32=32,muted:=true) {ui.box_end(ctx,{})}
@(private) launcher_empty :: proc(ctx:^ui.Context,icon:ui.Icon,title:string) {if launcher_empty_box(ctx,icon,title) {}}

// Two-line card/row header: semibold title with optional muted or danger subtitle.
@(private)
launcher_identity :: proc(ctx:^ui.Context,title,subtitle:string,title_tone:="text",subtitle_tone:="text_muted",
                          title_size:f32=0,subtitle_size:f32=0,gap:f32=2) {
    if ui.box(ctx,{width=ui.GROW,height=ui.FIT,direction=.Column,gap=gap}) {
        ui.label(ctx,title,title_size if title_size>0 else ui.metric(ctx,"font_heading"),ui.tone(ctx,title_tone),0,font=ui.FONT_SEMIBOLD,fade=true)
        if subtitle!="" {ui.label(ctx,subtitle,subtitle_size if subtitle_size>0 else ui.metric(ctx,"font_small"),ui.tone(ctx,subtitle_tone),0,fade=true)}
    }
}

// The thumbnail atlas contains square images. Crop the center without stretching it.
@(private)
launcher_cover :: proc(ctx:^ui.Context,width,height:f32,image:ui.Quad,fallback:ui.Icon) {
    if image.kind==.Solid {
        if ui.box(ctx,{width=ui.fixed(width),height=ui.fixed(height),align_x=.Center,
           align_y=.Center,stroke=ui.tone(ctx,"border"),stroke_width=1,radius=8}) {
            ui.icon(ctx,fallback,ui.tone(ctx,"text_faint"),min(36,height*0.36))
        }
        return
    }
    quad:=image
    quad.uv.h*=height/width
    quad.uv.y+=(image.uv.h-quad.uv.h)*0.5
    if ui.box(ctx,{width=ui.fixed(width),height=ui.fixed(height),image=quad,
       fill=ui.WHITE,layer={enabled=true,opacity=1,radius=8}}) {}
}

@(private)
launcher_tile :: proc(ctx:^ui.Context,name:string,side:f32,missing:=false,image:ui.Quad={}) {
    if image.kind!=.Solid && !missing || name=="" || missing {
        launcher_cover(ctx,side,side,missing?ui.Quad{}:image,ui.icon_user(u8(User_Icon.Folder)))
        return
    }
    if ui.box(ctx,{width=ui.fixed(side),height=ui.fixed(side),align_x=.Center,align_y=.Center,
       stroke=ui.tone(ctx,"border"),stroke_width=1,radius=side/2}) {
        _,width:=utf8.decode_rune_in_string(name)
        ui.label(ctx,strings.to_upper(name[:width],context.temp_allocator),min(24,side*0.38),
                 ui.tone(ctx,"text_muted"),font=ui.FONT_SEMIBOLD)
    }
}

// Row with leading tile and two-line identity; trailing controls follow inside the block.
@(private,deferred_in=launcher_tile_row_end)
launcher_tile_row :: proc(ctx:^ui.Context,name,detail:string,tile_side:f32,box:ui.Box,
                          image:ui.Quad={},missing:=false,detail_tone:="") -> bool {
    b:=box; b.align_y=.Center
    if b.width=={} {b.width=ui.GROW}
    if b.gap==0 {b.gap=12}
    ui.box_begin(ctx,b)
    launcher_tile(ctx,name,tile_side,missing,image)
    launcher_identity(ctx,name,detail,missing?"text_muted":"text",detail_tone if detail_tone!="" else (missing?"danger_soft":"text_muted"))
    return true
}
@(private) launcher_tile_row_end :: proc(ctx:^ui.Context,name,detail:string,tile_side:f32,box:ui.Box,
                                         image:ui.Quad={},missing:=false,detail_tone:="") {ui.box_end(ctx,{})}

@(private) launcher_tile_visible :: proc(ctx:^ui.Context,id:ui.Id) -> bool {
    rect,known:=ui.widget_rect(ctx,id)
    return !known || rect.y+rect.h>=0 && rect.y<=ctx.size.y
}
@(private) launcher_divider :: proc(ctx:^ui.Context) {if ui.box(ctx,{width=ui.GROW,height=ui.fixed(1),fill=ui.tone(ctx,"divider")}) {}}
@(private) launcher_count_text :: proc(count:int) -> string {return count>0?fmt.tprintf("%d",count):""}

@(private)
launcher_checkbox_row :: proc(ctx:^ui.Context,id:ui.Id,value:^bool,label:string,disabled:=false) -> bool {
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(32),gap=10,align_y=.Center}) {
        changed:=ui.checkbox(ctx,id,value,disabled=disabled)
        ui.label(ctx,label,ui.metric(ctx,"font"))
        return changed
    }
    return false
}

@(private)
launcher_modal_actions :: proc(ctx:^ui.Context,cancel_id,confirm_id:ui.Id,confirm_label:string,
                               confirm_variant:="danger",disabled:=false) -> (cancelled,confirmed:bool) {
    h:=ui.metric(ctx,"control")
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(h),gap=8,align_x=.End,align_y=.Center}) {
        cancelled=ui.button(ctx,cancel_id,{label="Cancel",variant="field",width=90,height=h,center=true}).clicked
        confirmed=ui.button(ctx,confirm_id,{label=confirm_label,variant=confirm_variant,height=h,center=true,disabled=disabled}).clicked
    }
    return
}
