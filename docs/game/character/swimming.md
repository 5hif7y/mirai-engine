# Swimming and the surface of the water

Water is a `phys.Fluid` in the `Volume` of its entity: an analytic volume with a surface that
physics answers for, the same one bodies float on and characters swim in. The `water` plugin draws
it (scene authoring: [world](../world.md)).

## A character that swims

Add `Swim` to the character prefab beside `Walk`. It starts from `locomotion.SWIM_DEFAULT` (`speed`,
`acceleration`, `depth`, `surface_offset`):

```json
{"method":"scene.write","params":{"root":"Player","entities":[{"components":{"Swim":{}}}]}}
```

- Walking or falling, it starts swimming where the water over the ground exceeds `Swim.depth`
  (over the feet when there is no ground) and walks again where it does not. No game code.
- On the surface it moves flat with its head `surface_offset` above the water. Jump climbs a ledge.
- Underwater, forward input follows the view. Add rise or dive along the body's up axis in
  `Move_Input.move`. Pitch affects only the forward part, even during turns. Swimming and flying
  limit the combined move to top speed. With `world_velocity`, the entire vector is in world m/s.
- Without `Walk` it never leaves swimming (a fish). A mode without its component is the problem
  `locomotion.mode_component`.
- `phys.Character.density` is the body's density in the fluid (a person floats; 0: no buoyancy).

## What it is in now

`^core.Table(phys.Character_State,.Read)` of the character: `submersion` (0 to 1 of the body
under the surface), `head_depth` (m of the top of the head under the surface, negative above it),
`depth` (m of fluid over the feet), `fluid` (flags `In_Fluid`, `Underwater`) and
`fluid_velocity`. It floats, so a zone or a height under the surface never catches it: a run that
ends in the water tests `submersion>0.2`.

## The surface at a point

```odin
// physics:core.Ref(phys.Physics_State); found is false with no simulation yet or no fluid there
sample,volume,found:=phys.fluid_at(physics,at)
under:=sample.density>0              // 0 above the surface and inside a dry box
// sample.height: world y of the surface; also sample.normal, sample.current;
// volume is the entity of the Fluid
```

`phys.fluid_at` includes the waves at the world's time, so a boat or a splash follows the drawn
sea. `phys.fluids_in(physics,box,out)` lists the volumes that touch a box and
`phys.fluid_bodies(physics,out)` the awake bodies in a fluid with their submerged volume, for
splashes and wakes (presentation only).

## Floating things

With `Rigid_Body.mass = 0`, physics derives mass from the scaled colliders. For neutral
buoyancy, set `Collider.density` to `Fluid.density` (1000 kg/m³ in fresh water, 1025 in
seawater). A lower positive density makes the body rise. Zero-density shapes displace no fluid.

A positive `Rigid_Body.mass` sets the total mass in kg. The same submerged volume still
displaces fluid, so a hollow hull can float. Compare mass with `Fluid.density * whole`
using the volume in m³ from `phys.fluid_bodies`. A sphere uses `Collider.size.x` times the
largest absolute world scale. At a world radius of 0.193 m it displaces about 30 kg of
fresh water when submerged. A 1.8 kg body that size rises rapidly.

`Rigid_Body.gravity_scale` scales weight and buoyancy together. A volume's `current`
carries what is in it.

## Pitfalls that fail silently

- No `Swim` on the prefab: the character wades and walks on the bottom.
- A dry box (a `Fluid` of density 0 in a `Box` volume) removes the fluid of lower `priority`
  inside it, the air of a base under the sea; its `fill` (0 to 1) lets that fluid back in from
  its floor up ([modules](../world/modules.md)). Two fluids that meet at the same priority are
  the problem `physics.fluid_overlap`.
