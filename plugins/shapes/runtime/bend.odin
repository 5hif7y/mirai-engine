package shapes

import "core:math"
import "core:math/linalg"
import "mirai:std/geom"
import mm "mirai:std/math"

// A Bend lays the mesh of its entity along a cubic Hermite segment. Each
// point of the mesh goes to where the curve is at the share of the mesh along
// forward it is at, out from the curve by how far it is from the forward axis
// of the mesh: along the right of the curve as much as it is along the right
// of the mesh (forward × mesh_up), along the up of the curve as much as along
// mesh_up. The right of the curve is its direction × up and its up is right ×
// direction; roll turns both around the curve, scale stretches them and
// offset moves the curve along them. Normals and tangents follow the
// derivative of that map, so a mesh that stretches, rolls or turns still
// lights as its surface faces.
//
// What is drawn is bent on the GPU (bend_gpu.odin): the entity draws a
// deformable copy of its own mesh that the Geometry stage shapes_bend writes
// from the mesh at rest, only when the Bend or the mesh changes, so every
// Bend of one mesh shares its asset and the raster, the shadows, the rays and
// the motion vectors see the bent surface. What collides is bent here, on the
// CPU, into a child that only collides (step.odin), and only when the entity
// has a Collider of kind External.

Bend_Axis :: enum u8 {X,Y,Z,Negative_X,Negative_Y,Negative_Z}

@(component,description="Bends the mesh of this entity along a curve from start to end, with the tangents of both ends, and rolls, scales and moves it across the curve from the start values to the end ones. It is bent on the GPU; when the entity has a Collider of kind External, a child collides with the bent mesh.")
Bend :: struct {
    start:[3]f32 `mirai:"unit=m"`,         // in the space of the entity
    start_tangent:[3]f32 `mirai:"unit=m"`, // how fast the curve leaves start, over the whole segment
    end:[3]f32 `mirai:"unit=m"`,
    end_tangent:[3]f32 `mirai:"unit=m"`,
    up:[3]f32,                             // what the up of the curve turns to, in the space of the entity; 0: +Y
    start_roll:f32 `mirai:"unit=rad"`,     // around the curve
    end_roll:f32 `mirai:"unit=rad"`,
    start_scale:[2]f32 `mirai:"min=0"`,    // across the curve: along its right and along its up
    end_scale:[2]f32 `mirai:"min=0"`,
    start_offset:[2]f32 `mirai:"unit=m"`,  // of the curve: along its right and along its up
    end_offset:[2]f32 `mirai:"unit=m"`,
    forward:Bend_Axis,                     // of the mesh: what runs along the curve
    mesh_up:Bend_Axis,                     // of the mesh: what goes along the up of the curve; across forward
    smooth:bool,                           // roll, scale and offset ease out of start and into end instead of changing evenly
    range:[2]f32 `mirai:"unit=m"`,         // of the mesh along forward: where the curve starts and where it ends; equal: the bounds of the mesh
}

// A straight metre along -Z, the front of the mesh at the end.
BEND_DEFAULT :: Bend{
    end={0,0,-1},start_tangent={0,0,-1},end_tangent={0,0,-1},up={0,1,0},
    start_scale={1,1},end_scale={1,1},forward=.Negative_Z,mesh_up=.Y,
}

// Past this share of the curve a range wider than the mesh stops reaching.
@(private) BEND_REACH :: 4

// The curve of a Bend over a mesh: the axes of the mesh, where along forward
// the curve starts and how long it is (span 0: the whole mesh at start), and
// the shares of the curve past which it goes straight on along its tangent.
@(private)
Bend_Curve :: struct {
    bend:Bend,
    up:[3]f32,
    forward,right,mesh_up:[3]f32,
    low,span:f32,
    first,last:f32,
}

// The curve at a share of it: where it is, and its right and up rolled and scaled.
@(private)
Bend_Slice :: struct {origin,right,up:[3]f32}

@(private)
axis_of :: proc "contextless" (a:Bend_Axis) -> (v:[3]f32) {
    v[int(a)%3]=int(a)<3?1:-1
    return
}

bend_valid :: proc "contextless" (b:Bend) -> bool {
    if b.forward>max(Bend_Axis) || b.mesh_up>max(Bend_Axis) || int(b.forward)%3==int(b.mesh_up)%3 {return false}
    values:=[?]f32{
        b.start.x,b.start.y,b.start.z,b.start_tangent.x,b.start_tangent.y,b.start_tangent.z,
        b.end.x,b.end.y,b.end.z,b.end_tangent.x,b.end_tangent.y,b.end_tangent.z,b.up.x,b.up.y,b.up.z,
        b.start_roll,b.end_roll,b.start_scale.x,b.start_scale.y,b.end_scale.x,b.end_scale.y,
        b.start_offset.x,b.start_offset.y,b.end_offset.x,b.end_offset.y,b.range.x,b.range.y,
    }
    for v in values {if v-v!=0 || abs(v)>1e9 {return false}}
    // A mirror would turn the triangles of the shared mesh inside out, which the GPU copy keeps wound as at rest.
    return min(b.start_scale.x,b.start_scale.y,b.end_scale.x,b.end_scale.y)>=0
}

@(private)
hermite_point :: proc "contextless" (b:^Bend,a:f32) -> [3]f32 {
    a2:=a*a
    a3:=a2*a
    return (2*a3-3*a2+1)*b.start+(a3-2*a2+a)*b.start_tangent+(a3-a2)*b.end_tangent+(3*a2-2*a3)*b.end
}

@(private)
hermite_tangent :: proc "contextless" (b:^Bend,a:f32) -> [3]f32 {
    c:=6*b.start+3*b.start_tangent+3*b.end_tangent-6*b.end
    d:=-6*b.start-4*b.start_tangent-2*b.end_tangent+6*b.end
    return c*(a*a)+d*a+b.start_tangent
}

@(private)
bend_slice :: proc "contextless" (c:^Bend_Curve,a:f32) -> Bend_Slice {
    b:=&c.bend
    eased:=b.smooth?mm.smoothstep(0,1,a):a
    position,direction:[3]f32
    switch {
    case a<c.first:
        direction=hermite_tangent(b,c.first)
        position=hermite_point(b,c.first)+direction*(a-c.first)
    case a>c.last:
        direction=hermite_tangent(b,c.last)
        position=hermite_point(b,c.last)+direction*(a-c.last)
    case:
        direction=hermite_tangent(b,a)
        position=hermite_point(b,a)
    }
    direction=linalg.normalize0(direction)
    right:=linalg.normalize0(linalg.cross(direction,c.up))
    up:=linalg.normalize0(linalg.cross(right,direction))
    offset:=linalg.lerp(b.start_offset,b.end_offset,eased)
    position+=offset.x*right+offset.y*up
    roll:=math.lerp(b.start_roll,b.end_roll,eased)
    cos,sin:=math.cos(roll),math.sin(roll)
    scale:=linalg.lerp(b.start_scale,b.end_scale,eased)
    return {position,(cos*right-sin*up)*scale.x,(cos*up+sin*right)*scale.y}
}

// The curve of b over a mesh that spans from low to high along its forward.
@(private)
bend_curve :: proc "contextless" (b:Bend,low,high:f32) -> (c:Bend_Curve) {
    c.bend=b
    c.up=linalg.normalize0(b.up)
    if c.up=={} {c.up={0,1,0}}
    c.forward,c.mesh_up=axis_of(b.forward),axis_of(b.mesh_up)
    c.right=linalg.cross(c.forward,c.mesh_up)
    c.first,c.last=0,1
    if abs(b.range.y-b.range.x)>1e-8 {
        c.low,c.span=b.range.x,b.range.y-b.range.x
        c.first=max(-BEND_REACH,(low-c.low)/c.span)
        c.last=min((high-c.low)/c.span,BEND_REACH)
    } else if high-low>1e-8 {
        c.low,c.span=low,high-low
    } else {
        c.low=low
    }
    return
}

// Where the point p of a mesh with these bounds goes, in the space of the
// entity, with b valid.
bend_place :: proc "contextless" (b:Bend,bounds:mm.Aabb,p:[3]f32) -> [3]f32 {
    forward:=axis_of(b.forward)
    ends:=[2]f32{linalg.dot(bounds.min,forward),linalg.dot(bounds.max,forward)}
    c:=bend_curve(b,min(ends.x,ends.y),max(ends.x,ends.y))
    return bend_point(&c,p)
}

// Where the point p of the mesh goes, in the space of the entity.
@(private)
bend_point :: proc "contextless" (c:^Bend_Curve,p:[3]f32) -> [3]f32 {
    along,across,lift:=linalg.dot(p,c.forward),linalg.dot(p,c.right),linalg.dot(p,c.mesh_up)
    here:=bend_slice(c,c.span!=0?(along-c.low)/c.span:0)
    return here.origin+here.right*across+here.up*lift
}

// Bends what collides in place, with the normals of its bent faces.
bend_build :: proc(b:^Bend,mesh:^geom.Mesh_Buffer) -> Shape_Error {
    if !bend_valid(b^) {return .Invalid}
    if len(mesh.indices)<3 || len(mesh.positions)==0 {return .Empty}
    forward:=axis_of(b.forward)
    low,high:=max(f32),-max(f32)
    for p in mesh.positions {
        along:=linalg.dot(p,forward)
        low,high=min(low,along),max(high,along)
    }
    c:=bend_curve(b^,low,high)
    for &p in mesh.positions {p=bend_point(&c,p)}
    if resize(&mesh.normals,len(mesh.positions))!=nil {return .Out_Of_Memory}
    geom.mesh_compute_normals(mesh.positions[:],mesh.indices[:],mesh.normals[:])
    return .None
}

// The box the mesh of a box rest_min..rest_max stays in once bent by b
// (valid), in the space of the entity: the corners of its section along
// the curve, BEND_BOX_SLICES times, grown by half the most a corner moves
// from one slice to the next, which covers how far the curve bows between.
bend_bounds :: proc "contextless" (b:Bend,rest_min,rest_max:[3]f32) -> (low,high:[3]f32) {
    forward:=axis_of(b.forward)
    ends:=[2]f32{linalg.dot(rest_min,forward),linalg.dot(rest_max,forward)}
    c:=bend_curve(b,min(ends.x,ends.y),max(ends.x,ends.y))
    across:=[2]f32{linalg.dot(rest_min,c.right),linalg.dot(rest_max,c.right)}
    lift:=[2]f32{linalg.dot(rest_min,c.mesh_up),linalg.dot(rest_max,c.mesh_up)}
    first,last:=f32(0),f32(0)
    if c.span!=0 {first,last=(min(ends.x,ends.y)-c.low)/c.span,(max(ends.x,ends.y)-c.low)/c.span}
    low,high=max(f32),-max(f32)
    step:=f32(0)
    previous:[4][3]f32
    for i in 0..=BEND_BOX_SLICES {
        here:=bend_slice(&c,math.lerp(first,last,f32(i)/BEND_BOX_SLICES))
        for k in 0..<4 {
            p:=here.origin+here.right*across[k&1]+here.up*lift[k>>1]
            low,high=linalg.min(low,p),linalg.max(high,p)
            if i>0 {step=max(step,linalg.length(p-previous[k]))}
            previous[k]=p
        }
    }
    grow:=0.5*step+1e-4
    return low-grow,high+grow
}

@(private) BEND_BOX_SLICES :: 32

// shapes_bend.comp.slang Bend_Params: the curve of a Bend over a mesh, and
// the places of the vertices of its copy in the vertex pool.
Bend_Gpu_Params :: struct {
    rest,written,count:u32,
    smooth:u32,
    start:[3]f32,
    low:f32,           // m along forward where the curve starts
    start_tangent:[3]f32,
    span:f32,          // m along forward the curve takes; 0: the whole mesh at start
    end:[3]f32,
    first:f32,         // the shares of the curve past which it goes straight on
    end_tangent:[3]f32,
    last:f32,
    up:[3]f32,         // unit
    start_roll:f32,
    forward:[3]f32,    // of the mesh, unit
    end_roll:f32,
    right:[3]f32,
    _:f32,
    mesh_up:[3]f32,
    _:f32,
    scale:[4]f32,      // xy at start, zw at end
    offset:[4]f32,     // xy at start, zw at end
}
#assert(size_of(Bend_Gpu_Params)==176)

// What shapes_bend writes the copy of a mesh of box rest_min..rest_max with, b valid.
bend_gpu_params :: proc "contextless" (b:Bend,rest_min,rest_max:[3]f32) -> Bend_Gpu_Params {
    forward:=axis_of(b.forward)
    ends:=[2]f32{linalg.dot(rest_min,forward),linalg.dot(rest_max,forward)}
    c:=bend_curve(b,min(ends.x,ends.y),max(ends.x,ends.y))
    return {
        smooth=u32(b.smooth),
        start=b.start,low=c.low,start_tangent=b.start_tangent,span=c.span,
        end=b.end,first=c.first,end_tangent=b.end_tangent,last=c.last,
        up=c.up,start_roll=b.start_roll,forward=c.forward,end_roll=b.end_roll,right=c.right,mesh_up=c.mesh_up,
        scale={b.start_scale.x,b.start_scale.y,b.end_scale.x,b.end_scale.y},
        offset={b.start_offset.x,b.start_offset.y,b.end_offset.x,b.end_offset.y},
    }
}
