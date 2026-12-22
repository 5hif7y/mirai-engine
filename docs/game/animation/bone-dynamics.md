# Bone dynamics

Add one `Bone_Dynamics` row with `animation.modifier.set`. Its `roots` select entire bone subtrees.
List any ornament or helper subtrees in `excluded`, or name `tips` to simulate only the paths from
the roots to those bones. Set `settings.root` and `settings.tip` for the change in stiffness,
damping, radius, gravity scale and wind scale through each branch. `dummy_bone_length` in meters
gives a leaf a tip to rotate toward.

Add a named `Dynamics_Collider` row for each obstacle. The character shares this list across all
its dynamics. Each shape follows its named bone with a local offset and rotation. A capsule
extends by `half_length` on both sides of its center along rotated local +Y. A plane keeps tips
on its rotated +Y side. An `Inside_Sphere` keeps tips inside its radius.

Wind zones move the tips in air. Where the physics plugin reports fluid, the tips respond to
buoyancy and drag toward the current. Higher `world_damping_location` and
`world_damping_rotation` values make the simulation follow more of the character's movement.
A displacement beyond `teleport_distance` resets the simulated pose.

To light the cards of hair, enable the `hair_fiber` plugin and give their material the `program`
`Hair_Fiber`: its fibers run down v, or along u with the parameter `along_u`. A `mask` material cuts
the cards.
