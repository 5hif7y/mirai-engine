package water

import "core:math"
import "core:math/linalg"
import "mirai:core"
import phys "plugins:physics/runtime"

// The wakes of what moves on the water: a field of heights and foam on the
// cells of a grid of the vfx plugin named WAKE_GRID, flat along y, that
// follows the view (Particle_Grid.follow_view): its region wraps in place
// around the camera and its cells start calm as they come into it. Each tick
// every body the physics finds at a surface (a Rigid_Body, a Character, a
// vehicle), moving across it, pushes a wake to the channel CHANNEL_WAKES
// (wake_of), with the bubbles and splashes of interaction.odin. The Vfx program
// Water_Wake (shaders/water_wake.slang) sinks the surface along the way of
// each one and lays foam there; the ripples run out as waves of a membrane
// and die, and the foam fades. A Particle_World_Texture of its layer 0 hands
// it to Water_Surface, which bends the light by its slope and whitens and
// roughens the water where foam is. Presentation alone: nothing of it enters
// the simulation, a snapshot or a rollback, and without the grid in the scene
// nothing reads the channel.

WAKE_GRID :: "water_wakes"
CHANNEL_WAKES :: "wakes"
WAKE_SPEED :: f32(0.3)        // m/s across the surface below which a body leaves no wake
WAKE_FULL :: f32(4)           // m/s across it at which its wake is at its deepest and foamiest
WAKE_DEPTH :: f32(0.06)       // m the surface sinks under a body of a radius of one metre at WAKE_FULL
WAKE_DEPTH_MOST :: f32(0.4)   // m the surface sinks under any body
WAKE_RADIUS :: [2]f32{0.15,4} // m: the narrowest and widest way a body sweeps

// The wake of a body at the surface of its fluid, moving across it; false
// for one still, or all over or all under the surface. Its position is on
// the surface under the body, its velocity what it moves across it, its size
// the radius of the way it sweeps; values.x how far it sinks the surface
// there (m) and values.y the foam it leaves, 0 to 1.
wake_of :: proc "contextless" (body:phys.Fluid_Body) -> (birth:core.Birth,ok:bool) {
    if !(body.whole>0) || !(body.volume>0) || !(body.reach>0) {return}
    across:=[3]f32{body.velocity.x,0,body.velocity.z}
    speed:=linalg.length(across)
    if !(speed>=WAKE_SPEED) {return}
    // 1 with its center on the surface, 0 once the surface is out of its reach.
    at_surface:=1-clamp(abs(body.center.y-body.surface)/body.reach,0,1)
    if !(at_surface>0) {return}
    radius:=clamp(0.6*math.cbrt(body.whole),WAKE_RADIUS.x,WAKE_RADIUS.y)
    strength:=min(speed/WAKE_FULL,1)*at_surface
    birth={
        channel=core.birth_channel(CHANNEL_WAKES),
        by=body.entity,
        position={body.center.x,body.surface,body.center.z},
        velocity=across,
        size=radius,
        count=1,
        values={min(WAKE_DEPTH*radius*strength,WAKE_DEPTH_MOST),strength,0,0},
    }
    return birth,true
}
