package ui

import "core:math"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "mirai:std/base"

// Registered actions use lowercase enum member names, retaining underscores.
@(private)
prompt_action :: proc (name:string) -> u64 {
    hash:=base.HASH_SEED
    for c in name {
        bytes,n:=utf8.encode_rune(unicode.to_lower(c))
        hash=base.name_hash(string(bytes[:n]),hash)
    }
    return hash
}

// What each kind of node of a tree builds when it holds no other nodes, how
// a node takes part in navigation and how it is dragged and dropped. The
// controls are those of the package, with the style the node resolves to as
// their look.

@(private)
style_has_box :: proc "contextless" (style:^Node_Style) -> bool {
    return style.fill[3]!=0 || style.fill2[3]!=0 || style.stroke[3]!=0
}

// A Text: what its style fills, strokes or shades goes behind it as on a Box, a
// box of the size of the node with its padding around the text.
@(private)
tree_build_text :: proc(ctx:^Context,node:^Node,style:^Node_Style,node_id:Id,content:string,reveal:f32) {
    selectable:=.Selectable in node.flags
    width,height:=node.layout.width,node.layout.height
    if !style_has_box(style) && !style.shadow {
        text(ctx,content,style.text,width,height,node_id,reveal,selectable)
        return
    }
    box:=tree_box(node,style,node_id)
    box.float={}
    padding:=node.layout.padding
    if width.kind==.Fixed {width=fixed(max(width.value-padding[0]-padding[2],0))} else if width.kind!=.Fit {width=GROW}
    if height.kind==.Fixed {height=fixed(max(height.value-padding[1]-padding[3],0))} else if height.kind!=.Fit {height=GROW}
    widget_add(ctx,node_id,{.Passive})
    box_begin(ctx,box)
    text(ctx,content,style.text,width,height,id_derive(ctx,node_id,"label") if selectable else 0,reveal,selectable)
    box_end(ctx,box)
}

@(private)
tree_build_leaf :: proc(ctx:^Context,b:^Tree_Build,node:^Node,index,next,slot:int,node_id:Id,values:rawptr,copy:int,item:i32,base_style,style:^Node_Style,variant:u64,image_ref:Node_Image,content:string,selected,disabled:bool,anim:^Anim_Value) {
    tree,instance:=b.tree,b.instance
    bound:=&instance.bounds[index]
    field:=local_at(bound.value,copy)
    ctx.order=node.order
    defer ctx.order=0
    if node.kind in TREE_FOCUSABLE && .Focus_First in node.flags && !b.desc.passive && !disabled {
        if _,held:=widget_rect(ctx,ctx.focus);ctx.focus==0 || !held || b.turned {
            ctx.focus,ctx.focus_ring=node_id,true
            b.turned=false
            b.animating=true // this frame built it without its focus: the next shows it
        }
    }
    if .Draggable in node.flags && node.kind!=.Button {tree_drag_source(ctx,b,node,index,node_id,item)}
    defer if .Draggable in node.flags {tree_drag_ghost(ctx,b,node,index,node_id,values,slot-int(instance.slots[index]),item)}
    changed :: proc(ctx:^Context,b:^Tree_Build,node:^Node,index:int,item:i32,style:^Node_Style,value:f64,on:=false,text:="") {
        event:=Tree_Event{name=node.name,node=i32(index),kind=.Changed,item=item,value=value,on=on}
        base.text_set(event.text[:],text)
        tree_emit(b,event)
        tree_sound(ctx,style,.Change)
    }
    control:=Game_Control{style=style,width=node.layout.width,height=node.layout.height,disabled=disabled}
    // What a Progress, a Slider or a Number shows: its value, or that of its animation.
    current:=expr_eval(instance,values,bound.value,copy).number if field.bound && node.kind!=.Image else 0
    shown:=f64(anim.value) if anim!=nil && .Value in anim.set else current
    reveal:=anim.reveal if anim!=nil && .Reveal in anim.set else 1
    #partial switch node.kind {
    case .Text:
        tree_build_text(ctx,node,style,node_id,content,reveal)
    case .Image:
        image(ctx,{id=node_id,vector=image_ref.vector,quad=image_ref.quad,tint=style.fill,width=node.layout.width,height=node.layout.height,border=image_ref.border,border_uv=image_ref.border_uv,fit=image_ref.fit,mode=image_ref.mode,size=image_ref.size,
            look=style,program=tree_program(tree,node.style)})
    case .Progress:
        segments:=node.segments if node.segments!=0 else style.segments
        low:=f64(node.range.x)
        span:=f64(node.range.y)-low
        // Quantize dirty checks in source units along the path the fill follows.
        if r:=bound_range(b.instance,field);r!=nil && r.step!=0 {
            if rect,laid:=widget_rect(ctx,node_id);laid {
                length:=rect.w
                #partial switch style.fill_mode {
                case .Down,.Up: length=rect.h
                case .Radial:
                    sweep:=abs(style.arc.y) if style.arc.y!=0 else 1
                    length=math.PI*min(rect.w,rect.h)*sweep
                }
                if pixels:=length*ctx.scale;pixels>=1 {
                    step:=f32(min(span/f64(pixels),f64(max(f32))))
                    // A segment can cross its threshold inside a single pixel.
                    if segments>1 && style.fill_mode!=.Radial {step=-1}
                    if step!=r.step {
                        // A value skipped at the previous resolution may now move the fill.
                        region:=&b.instance.regions[r.region]
                        for region.kind==.Array {region=&b.instance.regions[region.parent]}
                        region.stamp=0
                        r.step,r.start=step,node.range.x
                    }
                }
            }
        }
        progress(ctx,{id=node_id,value=f32(clamp((shown-low)/span,0,1)),width=node.layout.width,height=node.layout.height,
            fill=style.fill,track=style.track,stroke=style.stroke,corners=style_corners(style),quad=image_ref.quad,border=image_ref.border,border_uv=image_ref.border_uv,
            segments=segments,
            fill_mode=style.fill_mode,arc=style.arc,stroke_width=style.stroke_width,program=tree_program(tree,node.style),program_values=style.program_values})
    case .Button:
        tree_button(ctx,b,node,index,next,slot,node_id,values,copy,item,base_style,style,image_ref,content,selected,disabled)
    case .Checkbox:
        value:=current!=0 if field.bound else instance.slot[slot].held!=0
        if checkbox(ctx,node_id,&value,disabled,style,node.layout.width,node.layout.height) {
            if field.bound {
                bound_write(values,field,1 if value else 0)
                bound_mark_dirty(instance,field)
            } else {
                instance.slot[slot].held=1 if value else 0
            }
            b.animating=true
            changed(ctx,b,node,index,item,base_style,1 if value else 0,value)
        }
    case .Spacer:
        element_leaf(ctx,{layout={width=node.layout.width,height=node.layout.height}})
    case .Prompt:
        action:=node.action
        if bound.action.bound {
            name:=bound_name(values,local_at(bound.action,copy))
            if name=="" {return}
            action=prompt_action(name)
        }
        prompt(ctx,node_id,action,style.text,node.layout)
        if node.hold>0 && ctx.game.action!=nil {
            b.watches_hold=true
            _,_,held:=ctx.game.action(ctx.game.user,action)
            if held>0 {
                b.animating=true
                tree_hold_bar(ctx,node_id,held/node.hold,style)
            }
        }
    case .Slider,.Number:
        lo,hi,step:=f64(node.range[0]),f64(node.range[1]),f64(node.range[2])
        if !field.bound && hi>lo {current=lo}
        value:=f64(anim.value) if anim!=nil && .Value in anim.set else current
        moved:bool
        if node.kind==.Slider {
            moved=slider(ctx,node_id,&value,{min=lo,max=hi,step=step,width=node.layout.width,height=node.layout.height,look=style,disabled=disabled}).changed
        } else {
            height:=node.layout.height
            moved=number_field(ctx,node_id,&value,{width=node.layout.width,height=height.value if height.kind==.Fixed else 0,decimals=number_decimals(step),
                min=lo,max=hi,has_min=hi>lo,has_max=hi>lo,step=step,stepper=true,look=style,disabled=disabled}).changed
        }
        if field.kind==.Int || field.kind==.Uint {value=math.round(value)}
        if moved && value!=current && (!field.bound || choice_fits(field,value)) {
            bound_write(values,field,value)
            bound_mark_dirty(instance,field)
            b.animating=true
            changed(ctx,b,node,index,item,base_style,value)
        }
        if ctx.active==node_id || ctx.edit.id==node_id {b.animating=true}
    case .Color_Picker:
        if disabled || !field.bound {disabled_begin(ctx)}
        defer if disabled || !field.bound {disabled_end(ctx)}
        layout:=node.layout
        layout.direction=.Column
        if layout.gap==0 {layout.gap=6}
        widget_add(ctx,node_id,{.Passive})
        box_begin(ctx,{id=node_id,layout=layout})
        defer box_end(ctx,{})
        id_push(ctx,node_id)
        defer id_pop(ctx)
        color:=bound_rgba(values,field)
        picker:=Color_Picker{hsv={instance.slot[slot].held,0,0}}
        color_picker_set(&picker,color.rgb)
        result:=color_picker(ctx,&picker)
        instance.slot[slot].held=picker.hsv.x
        if result.changed {color.rgb=color_picker_rgb(&picker)}
        if field.count==4 {
            alpha:=f64(color.a)
            if slider(ctx,id(ctx,"alpha"),&alpha,{max=1,width=GROW,height=fixed(18),look=style}).changed {
                color.a=f32(alpha)
                result.changed=true
            }
        }
        if result.changed && field.bound {
            bound_write_rgba(values,field,color)
            bound_mark_dirty(instance,field)
            tree_emit(b,{kind=.Changed,node=i32(index),item=item,name=node.name,rgba=color})
            tree_sound(ctx,base_style,.Change)
            b.animating=true
        }
    case .Field:
        tree_field(ctx,b,node,index,node_id,values,copy,item,base_style,control)
    case .Selector,.Dropdown:
        options:=tree_options(b,index,values,content)
        spec:=string(tree.strings[node.text_offset:][:node.text_length])
        valued:=field.text && !bound.options.bound && strings.index_byte(spec,'=')>=0
        chosen:=tree_option_chosen(values,field,spec) if valued else int(current) if field.bound else int(instance.slot[slot].held)
        numbers:=instance.option_values[bound.options_first:][:bound.options_count]
        if len(numbers)>0 {
            chosen=-1
            for value,i in numbers {if value==current {chosen=i;break}}
        }
        next:=chosen
        // An omitted enum member can be shown without making it selectable.
        empty:=bound_name(values,field) if chosen<0 && field.kind==.Enum else ""
        if node.kind==.Selector {game_selector(ctx,node_id,options,&next,control,empty)} else {
            dropdown(ctx,node_id,options,&next,{look=style,layout=&node.layout,disabled=disabled,empty=empty})
            if popup_is_open(ctx,id_derive(ctx,node_id,"list")) {b.animating=true}
        }
        if next!=chosen {
            written,text:=f64(next),""
            if len(numbers)>0 {
                if next<0 || next>=len(numbers) {return}
                written=numbers[next]
            } else if valued {text=option_value(spec,next)}
            switch {
            case field.text:  bound_write_text(values,field,text);bound_mark_dirty(instance,field)
            case field.bound: bound_write(values,field,written);bound_mark_dirty(instance,field)
            case:                   instance.slot[slot].held=f32(next)
            }
            b.animating=true
            changed(ctx,b,node,index,item,base_style,written,text=text)
        }
    case .Radio:
        chosen:=field.bound && current==bound.radio || !field.bound && selected
        if game_radio(ctx,node_id,chosen,control) && !chosen {
            bound_write(values,field,instance.bounds[index].radio)
            bound_mark_dirty(instance,field)
            b.animating=true
            changed(ctx,b,node,index,item,base_style,instance.bounds[index].radio)
        }
    case .Rich_Text:
        if link:=rich_text(ctx,node_id,content,style.text,node.layout,tree.images[:tree.image_count],style.mark,reveal,.Selectable in node.flags);link!=0 {
            tree_emit(b,{name=node.name,node=i32(index),kind=.Link,item=item,from=link})
        }
    case .View:
        quad:Quad
        size:=[2]f32{node.layout.width.value,node.layout.height.value}
        if r,found:=widget_rect(ctx,node_id);found {size={r.w,r.h}}
        if field.bound && ctx.game.view!=nil {
            if camera:=bound_entity(values,field);camera!={} && size.x>0 && size.y>0 {quad=ctx.game.view(ctx.game.user,camera,size)}
        }
        image(ctx,{id=node_id,quad=quad,tint=style.fill,width=node.layout.width,height=node.layout.height})
    case .Action_Bar:
        tree_action_bar(ctx,instance,node_id,style.text,node.layout)
    case .Particles:
        quad:Quad
        size:=[2]f32{node.layout.width.value,node.layout.height.value}
        if r,found:=widget_rect(ctx,node_id);found {size={r.w,r.h}}
        if node.particle!={} && ctx.game.particles!=nil && size.x>0 && size.y>0 {quad=ctx.game.particles(ctx.game.user,node_id,node.particle,size)}
        image(ctx,{id=node_id,quad=quad,tint=style.fill if quad!={} else {},width=node.layout.width,height=node.layout.height})
    case .Draw:
        widget_add(ctx,node_id,{.Passive})
        element_leaf(ctx,{id=node_id,layout={width=node.layout.width,height=node.layout.height},
            custom=paint_add(ctx,{kind=.Draw,draw=tree_draw_node(node,style,field,values,item)})})
    }
    tree_drop_target(ctx,b,node,index,node_id,item)
}

// radius carries the chamfers of the style as negative legs (style_corners): the procedure
// hands it to draw_rounded_corners as it is to draw the shape of the style.
@(private)
tree_draw_node :: proc(node:^Node,style:^Node_Style,field:Bound,values:rawptr,item:i32) -> Draw_Node {
    data:[]u8
    if field.bound && values!=nil {data=([^]u8)(bound_address(values,field))[:field.size]}
    return {name=node.draw,fill=style.fill,stroke=style.stroke,track=style.track,knob=style.knob,
        mark=style.mark,text=style.text,radius=style_corners(style),stroke_width=style.stroke_width,
        data=data,item=item}
}

// The options of a Selector or a Dropdown: the elements of the array its
// items bind, whose enums its text maps to what they show, or its text
// separated by '|', as its key says it when the node is localized.
@(private)
tree_options :: proc(b:^Tree_Build,index:int,values:rawptr,content:string) -> Options {
    o:=&b.instance.bounds[index].options
    if !o.bound {
        if content=="" {return {names=bound_choices(b.instance.bounds[index].value)}}
        return {joined=content}
    }
    options:=Options{array=rawptr(uintptr(values)+uintptr(o.offset)),count=int(o.count),stride=int(o.stride)}
    if o.elem==.Enum {options.size,options.names,options.joined=int(o.stride),bound_choices(o^),content}
    return options
}

// The text of the node itself, in the language of now, whatever it binds:
// the placeholder of a Field.
@(private)
tree_own_text :: proc(b:^Tree_Build,node:^Node,index:int) -> string {
    return b.instance.texts[index]
}

@(private)
tree_hold_bar :: proc(ctx:^Context,node_id:Id,fraction:f32,style:^Node_Style) {
    if r,found:=widget_rect(ctx,node_id);found {
        bar:=max(control_em(ctx,style)*0.2,1)
        color:=style.mark if style.mark[3]!=0 else style.text.color
        element_leaf(ctx,{layout={width=fixed(r.w*clamp(fraction,0,1)),height=fixed(bar)},
            float={to=.Surface,offset={r.x,r.y+r.h-bar},layer=ctx.layer+1},
            custom=paint_add(ctx,{kind=.Rect,fill=color})})
    }
}

// A Button: clicked by the pointer, by navigation or by its action; with a
// hold, only once the pointer or the action has held it that long, while a
// bar fills along its bottom. Assignments report Changed after Clicked.
@(private)
tree_button :: proc(ctx:^Context,b:^Tree_Build,node:^Node,index,next,slot:int,node_id:Id,values:rawptr,copy_at:int,item:i32,base_style,style:^Node_Style,image_ref:Node_Image,content:string,selected,disabled:bool) {
    instance:=b.instance
    state:=&instance.slot[slot]
    program:=tree_program(b.tree,node.style)
    it:=button_begin(ctx,node_id,{label=content,look=style,layout=&node.layout,image=image_ref,program=program,block=true,holds=next>index+1,disabled=disabled})
    if .Draggable in node.flags && !disabled {tree_drag_source(ctx,b,node,index,node_id,item,&it)}
    tree_build_children(ctx,b,index,next,slot,node_id,values,copy_at,item)
    button_end(ctx)
    takes:=node.action!=0 && !b.desc.passive && !disabled
    down,pressed:bool
    if takes && ctx.game.action!=nil {down,pressed,_=ctx.game.action(ctx.game.user,node.action)}
    // A press of a fixed tick lasts for the frames of that tick: one clicks, and the button waits
    // for a frame with the action neither down nor pressed.
    if !down && !pressed {state.armed=true}
    if !state.armed {down,pressed=false,false}
    clicked:=false
    if node.hold>0 {
        holding:=down || it.active
        if !holding {state.held,state.latched=0,false}
        if holding && !state.latched {
            state.held+=ctx.input.dt
            b.animating=true
            if state.held>=node.hold {clicked,state.latched=true,true}
        }
        if state.held>0 && !state.latched {
            tree_hold_bar(ctx,node_id,state.held/node.hold,style)
        }
    } else {
        clicked=it.clicked || pressed
        if pressed {state.armed=false}
    }
    if clicked {
        click:=Tree_Event{name=node.name,node=i32(index),kind=.Clicked,item=item}
        if target:=instance.bounds[index].target;target.bound {click.target=bound_entity(values,target)}
        tree_emit(b,click)
        tree_sound(ctx,base_style,.Press)
        state.clicked=true
        if node.back {b.route={source=node_id,back=true}}
        actions_apply(b,index,copy_at,item,node_id,values)
    }
    if !takes {return}
    if instance.bar_next_count>=TREE_BAR {ctx.stats.dropped_tree+=1;return}
    entry:=&instance.bar_next[instance.bar_next_count]
    entry.action=node.action
    kept:=content
    if len(kept)>len(entry.text) {
        // Cut where a character starts.
        cut:=len(entry.text)
        for cut>0 && kept[cut]&0xc0==0x80 {cut-=1}
        kept=kept[:cut]
        ctx.stats.dropped_tree+=1
    }
    entry.length=u16(copy(entry.text[:],kept))
    instance.bar_next_count+=1
}

// A Field: its bound text, typed as an ASCII keyboard types, with its own
// text as the placeholder while it is empty.
@(private)
tree_field :: proc(ctx:^Context,b:^Tree_Build,node:^Node,index:int,node_id:Id,values:rawptr,copy_at:int,item:i32,base_style:^Node_Style,control:Game_Control) {
    bound:=local_at(b.instance.bounds[index].value,copy_at)
    buffer:[]u8
    if bound.bound && bound.text && (values!=nil || bound.local!=nil) {buffer=([^]u8)(bound_address(values,bound))[:bound.size]}
    length:=len(base.text_get(buffer)) if len(buffer)>0 else 0
    // The text keeps a zero after it.
    room:=buffer[:max(len(buffer)-1,0)]
    length=min(length,len(room))
    field:=Game_Field{control=control,placeholder=tree_own_text(b,node,index),limit=int(node.limit),multiline=.Multiline in node.flags,read_only=.Read_Only in node.flags,password=.Password in node.flags}
    field.disabled||=len(room)==0
    result:=game_field(ctx,node_id,room,&length,field)
    if result.editing {b.animating=true}
    if result.changed && length<len(buffer) {buffer[length]=0}
    submitted:=!field.read_only && result.committed && .Enter in ctx.input.keys_pressed
    if result.changed || submitted {
        event:=Tree_Event{name=node.name,node=i32(index),kind=.Changed,item=item}
        event.long_text=copy(event.text[:len(event.text)-1],buffer[:length])<length
        if result.changed {
            bound_mark_dirty(b.instance,bound)
            b.animating=true
            tree_emit(b,event)
            tree_sound(ctx,base_style,.Change)
        }
        if submitted {
            event.kind=.Submitted
            tree_emit(b,event)
        }
    }
}

// The buttons of the tree its action clicks, as the last build found them:
// the prompt of each action and the text of its button.
@(private)
tree_action_bar :: proc(ctx:^Context,instance:^Tree_Instance,node_id:Id,style:Text_Style,layout:Layout) {
    row:=layout
    if row.gap==0 {row.gap=max(style.size,12)}
    if row.direction==.Column && layout.direction!=.Column {row.direction=.Row}
    row.align_y=.Center
    widget_add(ctx,node_id,{.Passive})
    if element_open(ctx,{id=node_id,layout=row}) {
        for &entry,i in instance.bar[:instance.bar_count] {
            if box(ctx,{layout={direction=.Row,gap=max(style.size,12)*0.4,align_y=.Center}}) {
                prompt(ctx,id_derive(ctx,node_id,"prompt",i+1),entry.action,style,{height=fixed(max(style.size,12)*1.5)})
                label:=text_store(ctx,string(entry.text[:entry.length]))
                text(ctx,label,style)
            }
        }
    }
    element_close(ctx)
}

// ---------------------------------------------------------------- navigation

// Where the focus goes from the node, by its links.
@(private)
tree_focus_links :: proc(ctx:^Context,node:^Node,node_id:Id) {
    if node.nav=={} || ctx.link_count>=len(ctx.links) {return}
    link:=Focus_Link{from=node_id}
    for name,side in node.nav {if name!=0 {link.to[side]=tree_name_id(ctx,name)}}
    ctx.links[ctx.link_count]=link
    ctx.link_count+=1
}

@(private)
tree_focus_group :: proc(ctx:^Context,node:^Node,node_id:Id) {
    if .Wrap_X not_in node.flags && .Wrap_Y not_in node.flags || ctx.group_count>=len(ctx.groups) {return}
    ctx.groups[ctx.group_count]={node_id,.Wrap_X in node.flags,.Wrap_Y in node.flags}
    ctx.group_count+=1
}

// ---------------------------------------------------------------- drag and drop

DRAG_DISTANCE :: f32(6) // layout units the pointer moves with the button down before a drag starts

// A node that can be dragged, with its tag: the tree reports Dragged. The
// pointer drags it past DRAG_DISTANCE from where it was pressed on it. Where
// keys or a gamepad control focus, Accept on the Drop that holds it, or on
// it when none does, has the focus carry it until Accept comes again.
@(private)
tree_drag_source :: proc(ctx:^Context,b:^Tree_Build,node:^Node,index:int,node_id:Id,item:i32,button:^Interaction=nil) {
    if b.desc.passive {return}
    stop:=b.drop==0 || .Drop in node.flags
    it:Interaction
    if button!=nil {
        // The button owns the press until a drag takes it. Accept carries the item.
        it=button^
        button.clicked=it.released && it.hot && ctx.drag.id==0
    } else {
        it=interact(ctx,node_id,{.Focusable} if stop && ctx.navigation else {})
    }
    if ctx.drag.id!=0 || ctx.drag.dropped {return}
    carried:=ctx.activate!=0 && (ctx.activate==node_id || !stop && ctx.activate==b.drop)
    d:=ctx.pointer-ctx.press
    if !carried && (!it.active || d.x*d.x+d.y*d.y<DRAG_DISTANCE*DRAG_DISTANCE) {return}
    if button!=nil {
        button.clicked,button.active=false,false
        if ctx.active==node_id {ctx.active=0}
    }
    r,_:=widget_rect(ctx,node_id)
    ctx.drag={id=node_id,name=node.name,tag=node.tag,item=item,owner=ctx.owner,node=i32(index),offset={r.w,r.h}*0.5 if carried else ctx.press-{r.x,r.y},rect=r,carried=carried}
    tree_emit(b,{name=node.name,node=i32(index),kind=.Dragged,item=item})
}

// Where what is dragged is: the pointer that drags it, or the middle of what
// the focus that carries it is on.
@(private)
tree_drag_point :: proc(ctx:^Context) -> (point:[2]f32,found:bool) {
    if !ctx.drag.carried {return ctx.pointer,true}
    r:=widget_rect(ctx,ctx.focus) or_return
    return rect_center(r),true
}

// What follows the pointer or the focus while the node is dragged, built where the node
// is built: the node its ghost names, as it is even where the tree hides it,
// or a copy of the node at 80% of its opacity.
@(private)
tree_drag_ghost :: proc(ctx:^Context,b:^Tree_Build,node:^Node,index:int,node_id:Id,values:rawptr,copy:int,item:i32) {
    if ctx.drag.id!=node_id || ctx.drag.owner!=ctx.owner || ctx.drag.dropped || b.ghost>=0 {return}
    b.animating=true
    tree:=b.tree
    built,at,at_copy,at_item:=index,values,copy,item
    if node.ghost!=0 {
        built=-1
        for &n,i in tree.nodes[:tree.node_count] {if n.name==node.ghost {built=i;break}}
        if built<0 {return}
        // Outside the node it reads from the root.
        if built<index || built>index+int(node.subtree) {at,at_copy,at_item=raw_data(b.instance.values),0,-1}
    }
    ghost:=id(ctx,"drag")
    point,placed:=tree_drag_point(ctx)
    if !placed {return}
    offset:=point-ctx.drag.offset
    box:=Box{id=ghost,float={to=.Surface,offset=offset,layer=LAYER_TOOLTIP+1}}
    if node.ghost==0 {box.layout={width=fixed(ctx.drag.rect.w),height=fixed(ctx.drag.rect.h)};box.layer={enabled=true,opacity=0.8}}
    box_begin(ctx,box)
    id_push(ctx,ghost)
    unfocusable:=ctx.unfocusable
    ctx.unfocusable+=1
    b.ghost=built
    tree_build_node(ctx,b,built,at,at_copy,at_item)
    b.ghost=-1
    ctx.unfocusable=unfocusable
    id_pop(ctx)
    box_end(ctx,{id=ghost,float={to=.Surface}})
}

// Whether what is dragged is over the node.
@(private)
tree_drag_at :: proc(ctx:^Context,node_id:Id) -> bool {
    r,found:=widget_rect(ctx,node_id)
    point,placed:=tree_drag_point(ctx)
    return found && placed && rect_contains(r,point)
}

// Whether something dragged that the node accepts is over it.
@(private)
tree_drag_over :: proc(ctx:^Context,node:^Node,node_id:Id) -> bool {
    if ctx.drag.id==0 || ctx.drag.dropped || ctx.drag.id==node_id || node.accepts!=0 && node.accepts!=ctx.drag.tag {return false}
    return tree_drag_at(ctx,node_id)
}

// A node that takes what is let go over it reports Dropped with what it was
// when it accepts its tag, and Drop_Refused when it does not.
@(private)
tree_drop_target :: proc(ctx:^Context,b:^Tree_Build,node:^Node,index:int,node_id:Id,item:i32) {
    if .Drop not_in node.flags || ctx.drag.id==0 || !ctx.drag.dropped || ctx.drag.id==node_id || !tree_drag_at(ctx,node_id) {return}
    taken:=node.accepts==0 || node.accepts==ctx.drag.tag
    tree_emit(b,{name=node.name,node=i32(index),kind=.Dropped if taken else .Drop_Refused,item=item,from=ctx.drag.name,from_item=ctx.drag.item,from_owner=ctx.drag.owner,from_node=ctx.drag.node,drop_mode=node.drop_mode})
    // The innermost target consumes the release so an ancestor Drop never doubles it.
    ctx.drag.id=0
}

// ---------------------------------------------------------------- rich text

RICH_SPANS :: 128 // spans of a rich text; the text past them is left out and counted in Stats.dropped_tree

@(private)
Rich_Span :: struct {
    text:string,
    style:Text_Style,
    decoration:Text_Decorations,
    prompt:u64, // an action: its prompts instead of text
    image:u64,  // the name of an image instead of text
    link:u64,   // the name a click on it reports
}

// Reads the markup of a rich text into spans: <b>, <i>, <u>, <s>, <code>,
// <color=#rrggbb[aa]>, <size=n> and <link=name> with their closing tags,
// <prompt=action> and <img=name>. What is not one of them is text. <b> takes
// the semibold face of the font of the application (FONT_SEMIBOLD) when the
// text is in a lighter one of it, and draws a synthetic bold in any other
// font. lost: the spans did not hold all of it.
@(private)
rich_parse :: proc(content:string,base_style:Text_Style,out:[]Rich_Span) -> (count:int,lost:bool) {
    Level :: struct {style:Text_Style,decoration:Text_Decorations,link:u64}
    stack:[8]Level
    depth:=0
    at:=Level{style=base_style}
    rest:=content
    add :: proc(out:[]Rich_Span,count:^int,span:Rich_Span) -> bool {
        if count^>=len(out) {return false}
        out[count^]=span;count^+=1
        return true
    }
    push :: proc(stack:^[8]Level,depth:^int,at:Level) {
        if depth^<len(stack) {stack[depth^]=at;depth^+=1}
    }
    for rest!="" {
        open:=strings.index_byte(rest,'<')
        if open!=0 {
            run:=rest if open<0 else rest[:open]
            if !add(out,&count,{text=run,style=at.style,decoration=at.decoration,link=at.link}) {return count,true}
            if open<0 {break}
            rest=rest[open:]
            continue
        }
        close:=strings.index_byte(rest,'>')
        if close<0 {
            if !add(out,&count,{text=rest,style=at.style,decoration=at.decoration,link=at.link}) {return count,true}
            break
        }
        tag:=rest[1:close]
        known:=true
        switch {
        case tag=="code":
            push(&stack,&depth,at)
            at.style.font=FONT_MONO
        case tag=="b":
            push(&stack,&depth,at)
            if at.style.font<FONT_SEMIBOLD {at.style.font=FONT_SEMIBOLD} else {at.decoration+={.Bold}}
        case tag=="i" || tag=="u" || tag=="s":
            push(&stack,&depth,at)
            at.decoration+={.Italic if tag=="i" else .Underline if tag=="u" else .Strike}
        case strings.has_prefix(tag,"color=#"):
            hex:=tag[len("color=#"):]
            value,ok:=strconv.parse_u64_of_base(hex,16)
            if !ok || len(hex)!=6 && len(hex)!=8 {known=false;break}
            push(&stack,&depth,at)
            if len(hex)==6 {value=value<<8|0xff}
            at.style.color={u8(value>>24),u8(value>>16),u8(value>>8),u8(value)}
        case strings.has_prefix(tag,"size="):
            size,ok:=strconv.parse_f32(tag[len("size="):])
            if !ok || size<=0 || size>512 {known=false;break}
            push(&stack,&depth,at)
            at.style.size=size
        case strings.has_prefix(tag,"link=") && len(tag)>len("link="):
            push(&stack,&depth,at)
            at.link=base.name_hash(tag[len("link="):])
        case strings.has_prefix(tag,"prompt="):
            name:=tag[len("prompt="):]
            if !add(out,&count,{style=at.style,text=name,prompt=base.name_hash(name)}) {
                return count,true
            }
        case strings.has_prefix(tag,"img=") && len(tag)>len("img="):
            if !add(out,&count,{style=at.style,image=base.name_hash(tag[len("img="):]),link=at.link}) {return count,true}
        case tag=="/code" || tag=="/b" || tag=="/i" || tag=="/u" || tag=="/s" || tag=="/color" || tag=="/size" || tag=="/link":
            if depth>0 {depth-=1;at=stack[depth]}
        case:
            known=false
        }
        if !known {
            if !add(out,&count,{text=rest[:close+1],style=at.style,decoration=at.decoration,link=at.link}) {return count,true}
        }
        rest=rest[close+1:]
    }
    return count,false
}

// Static prompt names for authoring checks. Interpolated names depend on the instance.
rich_prompt_names :: proc(content:string,out:[]string) -> (count:int) {
    spans:[RICH_SPANS]Rich_Span
    n,_:=rich_parse(content,{},spans[:])
    for &span in spans[:n] {
        if count>=len(out) {break}
        if span.prompt==0 || strings.index_byte(span.text,'{')>=0 {continue}
        out[count]=span.text
        count+=1
    }
    return
}

// Text whose words take the styles, links, images and prompts its markup
// gives them: one text (text.odin) the layout breaks into lines at the width
// it gives the element. images: what <img=name> names, by Node_Image.name, as
// tall as a line of its text; link: the color of links (the text's when
// transparent), underlined while the pointer is over one; reveal: the part of
// its characters shown, 0 to 1. Returns the name of the link clicked; 0: none.
rich_text :: proc(ctx:^Context,id:Id,content:string,style:Text_Style,layout:Layout,images:[]Node_Image={},link:Color={},reveal:f32=1,selectable:=false) -> (clicked:u64) {
    spans:[RICH_SPANS]Rich_Span
    count,lost:=rich_parse(content,style,spans[:])
    if lost {ctx.stats.dropped_tree+=1}
    whole:=style
    whole.wrap=.Words
    if !text_begin(ctx,whole) {return}
    if selectable {text_selectable(ctx,id)}
    previous:u64
    widget:i32
    for &span in spans[:count] {
        look:=Text_Span{font=span.style.font,size=span.style.size,color=span.style.color,decoration=span.decoration}
        if span.style.font==style.font && span.style.size==style.size && span.style.color==style.color && span.decoration=={} {look={}}
        named:Id
        hot:=false
        if span.link!=0 {
            named=id_derive(ctx,id,"link",int(u32(span.link))+1)
            hot=ctx.hot==named
            if link[3]>0 {look.font,look.size,look.color=span.style.font,span.style.size,link}
            if hot {
                look.font,look.size=span.style.font,span.style.size
                if look.color=={} {look.color=span.style.color}
                look.decoration+={.Underline}
            }
        }
        if named!=0 && previous!=span.link {
            it:=interact(ctx,named)
            widget=text_widget(ctx,named)
            if selectable {
                if it.active {selection_input(ctx,id,it)}
                if it.released && it.hot && ctx.pointer==ctx.press && ctx.input.clicks<2 {clicked=span.link}
            } else if it.clicked {clicked=span.link}
        }
        previous=span.link
        switch {
        case span.prompt!=0:
            prompt_boxes(ctx,span.prompt,span.style.size*1.3)
        case span.image!=0:
            high:=span.style.size*TEXT_LINE
            width:=high
            paint:Paint
            for image in images {
                if image.name!=span.image {continue}
                frame:=image_frame(image,0)
                paint=image_paint({vector=frame.vector,quad=frame.quad,tint=WHITE,fit=.Contain,size=frame.size})
                if image.size.x>0 && image.size.y>0 {width=high*image.size.x/image.size.y}
                break
            }
            text_box(ctx,width,high,paint,named)
        case named!=0:
            text_span_widget(ctx,span.text,look,widget)
        case:
            text_span(ctx,span.text,look)
        }
    }
    rest:=layout
    rest.direction,rest.padding,rest.gap={},{},0
    text_end(ctx,rest,id,reveal)
    return
}

// An offscreen focus or reveal request can name any descendant of the
// repeated node. A nested List has its own item scope.
@(private)
tree_list_target :: proc(ctx:^Context,b:^Tree_Build,index:int,keys:[]Item_Key,
                         count:int,target:Id) -> (element:int,found:bool) {
    nodes:=b.tree.nodes[index+1:][:int(b.tree.nodes[index].subtree)]
    for item,e in keys[:count] {
        key:=keys[item.slot].key if b.instance.items[index].key.bound else u64(e+1)
        id_push(ctx,id(ctx,"item",int(u32(key))))
        for at:=0;at<len(nodes) && !found; {
            found=tree_node_id(ctx,&nodes[at],index+1+at)==target
            at+=int(nodes[at].subtree)+1 if nodes[at].kind==.List else 1
        }
        id_pop(ctx)
        if found {return e,true}
    }
    return
}

// The two clipped panes share the space left by the divider using layout's grow weights.
@(private)
tree_split :: proc(ctx:^Context,b:^Tree_Build,node:^Node,index,next,slot:int,node_id:Id,
                   values:rawptr,copy:int,item:i32,bar:Scroll_Bar) {
    if index+1>=next {return}
    second:=index+2+int(b.tree.nodes[index+1].subtree)
    if second>=next {return}
    column:=node.layout.direction==.Column
    axis:=int(column)
    size:=bar.width if bar.width>0 else SCROLL_BAR
    padding:=node.layout.padding
    r,laid:=widget_rect(ctx,node_id)
    if !laid {
        if node.layout.width.kind==.Fixed {r.w=node.layout.width.value}
        if node.layout.height.kind==.Fixed {r.h=node.layout.height.value}
    }
    start:=r.y if column else r.x
    room:=(r.h if column else r.w)-padding[axis]-padding[axis+2]-size-2*node.layout.gap
    minimum:=min(node.range.x/room,0.5) if room>0 else 0
    state:=&b.instance.slot[slot]
    field:=local_at(b.instance.bounds[index].value,copy)
    ratio:=f32(bound_number(values,field)) if field.bound else state.held if state.latched else 0.5
    if !tree_finite(ratio) {ratio=0.5}
    divider:=id_derive(ctx,node_id,"divider")
    it:=interact(ctx,divider)
    if it.hot || it.active {ctx.cursor=.Resize_Vertical if column else .Resize_Horizontal}
    if it.active && room>0 {
        at:=ctx.pointer[axis]-start-padding[axis]-node.layout.gap-size/2
        value:=clamp(at/room,minimum,1-minimum)
        if value!=ratio {
            ratio=value
            if field.bound {
                bound_write(values,field,f64(value))
                bound_mark_dirty(b.instance,field)
            } else {state.held,state.latched=value,true}
            tree_emit(b,{kind=.Changed,node=i32(index),name=node.name,item=item,value=f64(value)})
            b.animating=true
        }
    }
    ratio=clamp(ratio,minimum,1-minimum)
    for child,i in ([2]int{index+1,second}) {
        if i==1 {
            tint:=bar.knob if bar.knob.a!=0 else Color{120,130,150,255}
            if (it.hot || it.active) && bar.held.a!=0 {tint=bar.held}
            line:=Layout{width=fixed(size),height=GROW}
            if column {line.width,line.height=line.height,line.width}
            element_leaf(ctx,{id=divider,layout=line,custom=paint_add(ctx,{kind=.Rect,fill=tint})})
        }
        weight:=ratio if i==0 else 1-ratio
        pane:=Box{id=id_derive(ctx,node_id,"pane",i+1),clip_x=true,clip_y=true,
                  width=Size{kind=.Grow,value=max(weight,0.00001)},height=GROW}
        if column {pane.width,pane.height=pane.height,pane.width}
        box_begin(ctx,pane)
        tree_build_node(ctx,b,child,values,copy,item)
        box_end(ctx,pane)
    }
}
