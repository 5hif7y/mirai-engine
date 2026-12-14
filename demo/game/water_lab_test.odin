package game

import "core:testing"
import phys "plugins:physics/runtime"

@(test)
the_water_lab_takes_each_spectrum_at_its_scale :: proc(t:^testing.T) {
    for c in ([]struct{was,now:phys.Wave_Spectrum,want:f32}{
        {.JONSWAP,.Phillips,phys.FLUID_WAVES_DEFAULT.amplitude},
        {.Phillips,.Donelan,1},{.Donelan,.TMA,0.5},{.Phillips,.Phillips,0.5},
    }) {
        sea:=phys.FLUID_WAVES_DEFAULT
        sea.spectrum,sea.amplitude=c.now,0.5
        water_lab_spectrum(&sea,c.was)
        testing.expect_value(t,sea.spectrum,c.now)
        testing.expect_value(t,sea.amplitude,c.want)
    }
}
