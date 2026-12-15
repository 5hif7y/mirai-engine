# Shapes

Plugin `shapes` (`Runtime`, `Editor`; depends on `physics`): editable polygon + CSG brush solids,
`volume.Spline` ribbons ([docs](../../../../docs/game/world/splines.md)), and curved mesh
[bends](#bends).

## Source and derived

- `Shape` is the sole saved source: local XY polygon with holes extruded along local Z by `depth`
  (centered), combined in sibling order with direct child `Shape_Brush` entities (requiring
  `core.Id`; unit box/sphere/cylinder scaled by positive local `Transform`, union/subtract/
  intersect). Leading cut/intersect before any additive geometry is skipped and reports
  `shapes.first_brush`. Caps anchor UVs in local XY; sides/bevels anchor along edges.
- **Bevel** (`bevel`, `bevel_profile`: `Round`, `Chamfer`, `Points`): insets caps and drops rims,
  clamping/halving to prevent inversion/overlap (dropped if impossible). Visual only — collision
  uses the unbeveled prism.
- Derived mesh and collider live on one unsaved child (`Shape_Part`, `core.Parent`, `Mesh_Renderer`,
  `physics.Collider`, no `core.Id`). `shapes_update` (`fixed frame`, game+editor, before
  `physics_prepare`) rebuilds dirty shapes in parallel (`std/jobs`). Dirtiness checks cached brush
  records (not world transforms); clean worlds do zero work/allocations.
- `Shapes_Cache` (`life="world_host"`, `shapes_release`) keys per-world generated meshes by source
  + ordered brushes (handles rollback). Failures report `shapes.<cause>` and keep the prior mesh.

## Static and dynamic

- Without `Rigid_Body`: static `Mesh` collider with coplanar interior edges disabled.
- With `Rigid_Body`: `Hull` convex pieces (`shape_pieces_build`,
  `Mesh_Generate_Options.hull_points`: exact partition for union-only solids, else approximate
  decomposition).
- A `physics.Collider` on the source entity forwards filter/surface to the child when `External`;
  any other kind collides in place of the shape (child draws only). Child copies `Material_Values`;
  `uv_scale` sets repeats/m.

## Splines

A `volume.Spline` with a `material` builds a derived `Shape_Part` ribbon (`spline_sample`,
`spline_lay`, u across, v along in m, no collider). Rebuilds only when `Spline`,
`Transform`/`Parent`, or overlapping `core.Ground_Queries.changed` changes. Both `Shape` and drawn
`Spline` on one entity draws `Shape` and reports `shapes.both`.

## Bends

- `Bend` + `Mesh_Renderer` maps a mesh along a cubic Hermite curve (`start`/`end` + tangents,
  `forward`/`mesh_up`, `range`, `roll`, `scale`, `offset`, `smooth`; straight tangent past `range`)
  onto a derived `Shape_Part` child while marking the source `Drawn_Elsewhere`.
- Normals follow the bend derivative, tangents rebuild, UV2 persists, negative-scale triangles
  rewind. Collides only with `External` `Collider` (`Mesh` static / `Hull` dynamic); non-External
  mesh-reading colliders report `shapes.bend_collider`. Rebuilds on component/material changes or
  mesh file header hash change; `bend_place` evaluates a point.

## Editing

All local-XY ops are atomic (keep old value on error). `shape_outline_set`, `shape_combine`, and
`shape_stamp` normalize winding (outline CCW, holes CW), drop duplicate/collinear points, and
refuse overflow with `Too_Many_Points`/`Too_Many_Loops` (no silent simplification). `shape_combine`
puts the largest polygon first (empty = shape removed). Vertex ops (`shape_vertex_move`,
`shape_vertex_insert`, `shape_vertex_remove`) refuse crossings (`Self_Intersecting`) and require
>= 3 points/loop.

### Strokes

- `Shape_Stroke` (`shape_stroke_begin`/`to`/`area`) sweeps a simple brush loop with sleeve-fit path
  simplification for frame-rate-independent results.
- `Shape_Edit` (`shape_edit_begin`/`piece`/`to`/`next`) applies a stroke to coplanar shapes against
  base snapshots (add joins first hit or creates a piece; cut splits/deletes hit pieces; capacity
  overflow freezes at last valid state). Runtime digging/craters belong to `Volume` terrain or
  `destruct`, not `Shape` brushes.

## Shapes tool

Shortcut **K** (`plugins/shapes/editor/`). Works on the last selected shape's XY plane (`z = 0`) or
world `z = 0`; W/E/R lend to gizmo.

- **1 Stamp**: `Stamp_Kind`, size, angle, Add/Cut (X), material; drag runs `Shape_Edit`.
- **2 Corners**: edits `Shape` polygon, `Spline` XZ points (min 2), or `Volume` `Outline` loop
  (min 3); drag moves, double-click inserts, Ctrl+click/Delete removes.
- **3 Brush**: places box/sphere/cylinder on `editor.pick_point` (X cycles op, Alt picks/selects
  contributing brush).
- One undo step per gesture; Escape cancels. RPCs (`mirai rpc describe shapes`): `shapes.stamp`
  (world points, 0 tolerance) and `shapes.corner` (1 undo step each); brushes use scene methods.
