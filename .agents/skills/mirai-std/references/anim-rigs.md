# Skeletal chains and modifiers

Solvers over buffers of the caller. In the world:
[rigs](../../mirai-animation/references/animation-rigs.md).

## Chains

`skeleton_chain` gives the bones between a root and an end, which must hang from it.

## IK with several targets

`multi_ik` turns only the joints it is given, with limits per axis and a preference for their pose;
two locked axes make a hinge. A `pole` bends straight chains without fighting the limits. `reached`
asks for position and angle; without reaching, the pose is still valid.

## Bone dynamics

Tips with stiffness and drag that keep the length of the bone and collide with spheres, capsules and
planes. Wind and fluid are given by the caller. `dynamics_transport` says how much of the motion of
the rig they inherit.

## Twist distribution

`skeleton_twist` spreads the twist of a bone over a chain that does not contain it.

## Reach, spline and aiming (`rig_shapes.odin`)

`chain_reach` softens the end of the reach so knees do not snap. `spline_chain` goes straight past
the end of the curve. `aim_at` also rolls to keep the up.
