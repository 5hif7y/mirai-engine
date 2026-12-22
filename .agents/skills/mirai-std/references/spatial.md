# `std/spatial`: grid, spatial hash and octree

The dynamic tree and the BVH of physics are in
[physics](../../mirai-physics/references/physics.md#stdspatial).

## Common contract

Boxes with a `user:u64` in fixed capacities. Queries are iterators that do not allocate or change
anything, so several threads can ask at once, and each item comes out once. An invalid index is
ignored.

## `Grid`: uniform grid and spatial hash

With `bounds` it is a grid, and what is outside goes to its border cells; with `buckets`, a hash
without limits. A ray gives the items cell by cell, from near to far.

## `Octree`: loose octree

The level of an item depends on its size, not on where it is.

## Which to use

- Many of similar size that move every tick: grid, or hash without a limit.
- Very different sizes that change little: octree; its queries cost more.
- Pairs, sweeps and snapshots: the dynamic AABB tree.
