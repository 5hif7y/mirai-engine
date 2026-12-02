package water_editor

import "mirai:editor"
import "mirai:ui"
import phys "plugins:physics/runtime"

// The seas of the Create menu, a recipe each: a sea of the spectrum of a wind over a plane, with that wind on it
// (docs/oceanography/README.md#testbed), and the lab that changes every method of the water while playing.
@(storage)
Water_Cards :: struct {provider:editor.Card_Provider}

water_cards_default :: proc() -> (cards:Water_Cards) {
    swell:=ui.icon_drawing(
        ui.icon_part(.Line,{{-6.5,-1},{-3.5,-3.5},{-0.5,-1},{2.5,-3.5},{5.5,-1}}),
        ui.icon_part(.Line,{{-6.5,3.5},{-3.5,1},{-0.5,3.5},{2.5,1},{5.5,3.5}}),
    )
    blue:=ui.Color{90,170,230,255}
    cards.provider.count=5
    cards.provider.cards[0]={recipe="ocean",group="Water",color=blue,component=phys.Fluid_Waves,drawing=swell}
    cards.provider.cards[1]={recipe="swell",group="Water",color=blue,drawing=swell}
    cards.provider.cards[2]={recipe="storm",group="Water",color=blue,drawing=swell}
    cards.provider.cards[3]={recipe="shallow_sea",group="Water",color=blue,drawing=swell}
    // A panel of switches.
    panel:=ui.icon_drawing(
        ui.icon_part(.Line,{{-6,-6},{6,-6},{6,6},{-6,6},{-6,-6}}),
        ui.icon_part(.Line,{{-3.5,-2.5},{3.5,-2.5}}),
        ui.icon_part(.Line,{{-3.5,2.5},{3.5,2.5}}),
    )
    cards.provider.cards[4]={recipe="water_lab",group="Water",color={200,214,240,255},drawing=panel}
    return
}
