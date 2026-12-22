package game

import "mirai:core"
import "mirai:engine/gui"
import inp "mirai:engine/input"
import phys "plugins:physics/runtime"

// L opens the lab on the sea named by UI_Screen.entity. Its controls bind
// Fluid_Waves and Water_Settings directly.
WATER_LAB :: "Water lab"

@(storage)
Water_Lab_State :: struct {open:bool}

@(step="fixed",stage="react")
water_lab :: proc(
    screens:core.Owned(gui.UI_Screen),names:^core.Table(core.Name,.Read),waves:^core.Table(phys.Fluid_Waves,.Read),
    ui_events:core.Ref(gui.UI_Events),actions:inp.Input_Of(Action),state:^Water_Lab_State,
) {
    lab:=core.entity_named(names,WATER_LAB)
    screen,found:=core.get(screens,lab)
    if !found {return}
    // A lab placed apart from any sea (its recipe) shows the first one.
    if first,ok:=core.first(waves);ok && !core.has(waves,screen.entity) {
        row:=core.edit(screens,lab)
        if row==nil {return}
        row.entity=first
    }
    if inp.pressed(actions,.Water_Lab) {state.open=!state.open}
    if gui.back(ui_events,lab) {state.open=false}
}
