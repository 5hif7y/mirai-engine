package behavior_editor

import "core:fmt"
import "mirai:editor"
import "mirai:editor/kit"
import "mirai:host"
import "mirai:std/ai"
import "mirai:std/base"
import "mirai:ui"
import behavior "plugins:behavior/runtime"

@(storage)
Behavior_Inspector :: struct {provider:editor.Inspector_Provider}

BEHAVIOR_INSPECTOR_DEFAULT :: Behavior_Inspector{provider={component=mind_details}}

@(private)
step_text :: proc(buffer:[]u8,name:string,plan:ai.Mind_Sequence) -> string {
    if plan.index>=plan.count || plan.count>ai.MIND_SEQUENCE {return name}
    return fmt.bprintf(buffer,"%d/%d  %s",int(plan.index)+1,plan.count,name)
}

@(private)
mind_details :: proc(c:editor.Inspector_Context) -> bool {
    s:=c.session
    if c.table==nil || c.table.type!=behavior.Mind_Agent || len(c.entities)!=1 ||
       s==nil || s.mode==.Edit || s.mode==.Watch || s.app==nil {return false}
    e:=c.entities[0]
    agent:=observed(c.world,e,behavior.Mind_Agent)
    state:=observed(c.world,e,behavior.Mind_State)
    if agent==nil || state==nil {return false}
    entry:=mind_entry(s,agent,state)
    if entry==nil {return false}
    watch:=host.app_world_storage(s.app,c.world.data,behavior.Mind_Explain)
    behavior.mind_explain_watch(watch,e)
    editor.inspector_fields(c)
    row :: proc(ctx:^ui.Context,label,text:string) {
        if kit.property(ctx,ui.text_store(ctx,label)) {
            ui.text(ctx,ui.text_store(ctx,text),{size=ui.metric(ctx,"font_small"),
                color=ui.tone(ctx,"text"),align_y=.Center,ellipsis=true},ui.GROW,ui.GROW)
        }
    }
    ctx:=s.gui.ctx
    active,step:=ai.mind_running(&state.state)
    if active!=ai.MIND_NONE {row(ctx,"Action",behavior.mind_action_name(entry,active))}
    buffer:[96]u8
    if step!=ai.MIND_NONE {
        row(ctx,"Step",step_text(buffer[:],behavior.mind_action_name(entry,step),state.state.sequence))
    }
    if watch==nil || watch.count==0 || watch.mind!=entry.name {return true}
    d:=&watch.decision
    for &p in d.proposals[:min(int(d.count),len(d.proposals))] {
        row(ctx,behavior.mind_action_name(entry,p.action),fmt.bprintf(buffer[:],"%.3f",p.score))
        for &f in p.factors[:min(int(p.count),len(p.factors))] {
            row(ctx,base.text_get(f.name[:]),fmt.bprintf(buffer[:],"%.2f to %.2f",f.input,f.score))
        }
    }
    label:[32]u8
    for back in 0..<watch.count {
        past,ok:=behavior.mind_explain_recent(watch,e,back)
        if !ok {break}
        name:=behavior.mind_action_name(entry,past.chosen)
        text:="Idle"
        if past.chosen!=ai.MIND_NONE {
            if past.interrupted {
                text=fmt.bprintf(buffer[:],"%s  %.2f > %.2f",name,past.score,past.threshold)
            } else {
                text=fmt.bprintf(buffer[:],"%s  %.2f",name,past.score)
            }
        }
        row(ctx,fmt.bprintf(label[:],"Tick %d",past.tick),text)
    }
    return true
}
