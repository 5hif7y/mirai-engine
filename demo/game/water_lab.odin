package game

import "mirai:core"
import "mirai:engine/gui"
import inp "mirai:engine/input"
import phys "plugins:physics/runtime"
import water "plugins:water/runtime"

// L opens the lab on the sea named by UI_Screen.entity. Its controls bind
// Fluid_Waves and Water_Settings directly. Only Atlas needs side effects.
WATER_LAB :: "Water lab"
WATER_LAB_ATLAS :: [4]f32{1,1,0.5,1} // k1 to k4 of the Atlas term, as the sample scene of its repository

// What the water lab keeps of the sea it shows: whether its Atlas term is on, which its checkbox shows, and
// the strengths that turning it on gives: those of the scene, or WATER_LAB_ATLAS where it has none.
@(storage)
Water_Lab_State :: struct {
    open:bool,
    sea:core.Entity,
    atlas:bool,
    strengths:[4]f32,
}

@(step="fixed",stage="react")
water_lab :: proc(
    screens:core.Owned(gui.UI_Screen),names:^core.Table(core.Name,.Read),
    waves:^core.Table(phys.Fluid_Waves,.Read),seas:core.Owned(water.Water),
    ui_events:core.Ref(gui.UI_Events),actions:inp.Input_Of(Action),interface:^gui.Gui,state:^Water_Lab_State,time:core.Time,
) {
    lab:=core.entity_named(names,WATER_LAB)
    screen,found:=core.get(screens,lab)
    if !found {return}
    // A lab placed apart from any sea (its recipe) shows the first one.
    if first,ok:=core.first(waves);ok && !core.has(waves,screen.entity) {
        row:=core.edit(screens,lab)
        if row==nil {return}
        screen.entity,row.entity=first,first
    }
    events:=ui_events
    if inp.pressed(actions,.Water_Lab) {state.open=!state.open}
    if gui.back(events,lab) {state.open=false}

    if sea:=core.edit(seas,screen.entity);sea!=nil {
        if state.sea!=screen.entity {
            state.sea,state.atlas,state.strengths=screen.entity,sea.atlas!={},sea.atlas!={}?sea.atlas:WATER_LAB_ATLAS
        }
        if on,ok:=gui.changed(events,lab,"atlas",time.resimulating?nil:interface);ok {
            sea.atlas=on?state.strengths:{}
        }
    }
}
