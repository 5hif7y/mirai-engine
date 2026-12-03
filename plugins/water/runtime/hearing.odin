package water

import "mirai:core"
import "mirai:std/base"
import audio "mirai:engine/audio"
import phys "plugins:physics/runtime"

// A listener under the surface of a fluid, out of a dry box, hears through
// the water as the Water_Acoustics of its entity say (WATER_ACOUSTICS_DEFAULT
// without one): the highs die and a small room of water rings, faded in once
// it goes under and out once it comes up, each over its own time. It goes
// under surface_band below the surface and comes out surface_band above it,
// so a head at the surface does not chatter. Each listener of a split screen
// hears through its own. A project that has a snapshot named UNDER_SNAPSHOT in
// its Audio_Settings shapes the mix under water with it instead of that
// lowpass and room (audio.medium_own), by the same fade and the share of
// listeners under.

UNDER_SNAPSHOT :: "underwater"

@(component,description="How a listener under the water of the Fluid of this entity hears: what it hears through the water and how fast it goes in and out. A Fluid without it sounds as the default.")
Water_Acoustics :: struct {
    lowpass:f32 `mirai:"min=0,unit=Hz"`,     // what a listener under it hears up to, unless the settings have UNDER_SNAPSHOT; 0: no filter
    reverb:audio.Reverb,                     // the room of water that rings around it, unless the settings have UNDER_SNAPSHOT
    enter:f32 `mirai:"min=0,unit=s"`,        // the water fades in over this once it goes under; 0: at once
    exit:f32 `mirai:"min=0,unit=s"`,         // and out over this once it comes up
    surface_band:f32 `mirai:"min=0,unit=m"`, // it goes under this far below the surface and comes out this far above it
}

WATER_ACOUSTICS_DEFAULT :: Water_Acoustics{lowpass=800,reverb={room_size=0.35,damping=0.85,wet=0.7,width=0.6},enter=0.15,exit=0.5,surface_band=0.1}

// Whether each listener, by its slot, is under the water and how far its
// medium has faded in.
@(storage)
Water_Hearing :: struct {
    listeners:[audio.AUDIO_LISTENERS_MAX]Listener_Water,
}

Listener_Water :: struct {
    acoustics:Water_Acoustics, // of the water it is in or was in last
    weight:f32,                // 0 in the air to 1 under
    under:bool,
}

// The listener at height y one frame of dt later, where the fluid at it is
// sample (found: one is), whose water sounds as acoustics: whether it is
// under, past the band of the surface, and its medium on its fade.
listener_hear :: proc(l:^Listener_Water,sample:phys.Fluid_Sample,found:bool,acoustics:Water_Acoustics,y,dt:f32) -> audio.Medium {
    wet:=found && sample.density>0
    if found {l.acoustics=acoustics}
    band:=l.acoustics.surface_band
    // Out of the water, sample.height is the surface under the listener.
    if l.under {
        l.under=wet || (found && y>=sample.height && y-sample.height<band)
    } else {
        l.under=wet && sample.height-y>=band
    }
    step:=max(dt,0)
    if l.under {
        l.weight=min(l.weight+step/l.acoustics.enter,1) if l.acoustics.enter>0 else 1
    } else {
        l.weight=max(l.weight-step/l.acoustics.exit,0) if l.acoustics.exit>0 else 0
    }
    if !(l.weight>0) {return {}}
    medium:=audio.Medium{lowpass=l.acoustics.lowpass,reverb=l.acoustics.reverb,weight=l.weight}
    base.text_set(medium.snapshot[:],UNDER_SNAPSHOT)
    return medium
}

@(step="late",stage="end",after="camera_view")
water_hearing :: proc(
    medium:^audio.Audio_Medium,held:^Water_Hearing,physics:core.Ref(phys.Physics_State),acoustics:^core.Table(Water_Acoustics,.Read),
    worlds:^core.Table(core.World_Transform,.Read),listeners:^core.Table(audio.Audio_Listener,.Read),view:core.Ref(core.View),frame:core.Frame_Time,
) {
    positions,count:=audio.listener_positions(worlds,listeners,view)
    next:audio.Audio_Medium
    state:Water_Hearing
    for position,i in positions[:count] {
        state.listeners[i]=held.listeners[i]
        sample,fluid,found:=phys.fluid_at(physics,position)
        sound:=WATER_ACOUSTICS_DEFAULT
        if own,has:=core.get(acoustics,fluid);has {sound=own}
        next.listeners[i]=listener_hear(&state.listeners[i],sample,found,sound,position.y,frame.dt)
    }
    if held^!=state {held^=state}
    if medium^!=next {medium^=next}
}
