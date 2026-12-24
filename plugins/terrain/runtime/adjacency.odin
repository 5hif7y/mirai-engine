package terrain

import "core:math"
import "core:math/linalg"
import "mirai:core"
import "mirai:std/base"
import mm "mirai:std/math"

// Terrains side by side meet by themselves: two Heightfields, or two Volumes,
// of the same cell and cells per chunk, placed with the same turn and scale,
// whose samples fall on one lattice and whose sides touch, a whole number of
// chunks along each other, share that side. Its samples are those of the
// terrain of the lower Id; the normals, the rules of the layers and the edges
// of the colliders read across it; and a brush over it writes both. Nothing
// names the neighbor: where the terrains stand says it.
//
// The levels of the borders along a side of a Heightfield are chosen over
// both; a node of a Volume builds a side it shares at every sample, as a chunk
// does, so whatever shows on each side has the same vertices there.
//
// The outermost samples of a Volume close it: they are air, and its edits
// leave them so (volume_writes). On a side another Volume goes on from, edits
// write them too (Brush.open), and a build closes only what no Volume covers
// (chunk_volume_window). A Volume that joins a Heightfield (Terrain.ground)
// ends on that ground, and meets no other.

// The sides of a terrain, by index: -X, +X, -Z, +Z, and of a Volume -Y, +Y.
SIDES :: 6
Side_Set :: bit_set[0..<SIDES;u8]

@(private)
side_axis :: #force_inline proc "contextless" (side:int) -> int {
    switch side>>1 {
    case 0: return 0
    case 1: return 2
    }
    return 1
}

// The side of a terrain at the low or the high end of an axis.
@(private)
axis_side :: #force_inline proc "contextless" (axis:int,high:bool) -> int {
    return 2*(axis==0?0:3-axis)+int(high)
}

// The terrain beside a side of another, as found in the last evaluation of
// levels: sample p of this terrain's source is sample p-offset of the other's.
Owner_Side :: struct {
    owner:int,            // in Terrain_Resident.owners; -1: none
    source:base.Asset_Id,
    offset:[3]int,        // y of a Heightfield: 0
    shift:int,            // of a Heightfield: chunk c along the side is chunk c-shift of the other
    dy:f32,               // of a Heightfield: what a height of the other adds to be one of this terrain
    owns:bool,            // the other has the lower Id: the samples of the side are its
}
OWNER_SIDE_NONE :: Owner_Side{owner=-1}

// What a build reads across a side: the source beside it, as Owner_Side.
Edge_Read :: struct {
    s:^Source,
    offset:[3]int,
    dy:f32,
    owns:bool,
    open:Side_Set, // of a Volume: the sides of s another terrain goes on from
    id:base.Asset_Id, // of s
}

// The terrains beside each owner. A side of a Heightfield takes the first
// terrain that meets it whole. One of a Volume takes, of those that meet it,
// the one that starts lowest, whatever the order of the owners, as what
// collides is built from it; and only one that takes this one back, so both
// build the side they share alike.
@(private)
owners_sides :: proc(resident:^Terrain_Resident,data:^Terrain_Data,terrains:^core.Table(Terrain,$A),worlds:^core.Table(core.World_Transform,.Read),ids:^core.Table(core.Id,.Read)) {
    for &owner in resident.owners {for &side in owner.sides {side=OWNER_SIDE_NONE}}
    for &a,i in resident.owners {
        ea:=data_find(data,a.source)
        wa,placed_a:=core.get(worlds,a.entity)
        if ea==nil || !placed_a || a.far || !side_shared(terrains,a.entity,&ea.source) {continue}
        sa:=&ea.source
        for &b,j in resident.owners {
            if j==i {continue}
            eb:=data_find(data,b.source)
            wb,placed_b:=core.get(worlds,b.entity)
            if eb==nil || !placed_b || b.far || !side_shared(terrains,b.entity,&eb.source) {continue}
            side,d,dy,meets:=side_of(sa,wa.transform,&eb.source,wb.transform)
            if !meets {continue}
            held:=&a.sides[side]
            if held.owner>=0 && (sa.kind==.Heightfield || !offset_before(d,held.offset)) {continue}
            held^={owner=j,source=b.source,offset=d,dy=dy,owns=owner_id(ids,b.entity)<owner_id(ids,a.entity)}
            if sa.kind==.Heightfield {held.shift=d[side<2?2:0]/int(sa.chunk_cells)}
        }
    }
    for &a,i in resident.owners {
        entry:=data_find(data,a.source)
        if entry==nil || entry.source.kind!=.Volume {continue}
        for &side,k in a.sides {if side.owner>=0 && resident.owners[side.owner].sides[k~1].owner!=i {side=OWNER_SIDE_NONE}}
    }
}

@(private="file")
offset_before :: proc "contextless" (a,b:[3]int) -> bool {
    for axis in 0..<3 {if a[axis]!=b[axis] {return a[axis]<b[axis]}}
    return false
}

// Whether a terrain goes on past its sides in those beside it: not a Volume that joins a ground.
@(private="file")
side_shared :: proc(terrains:^core.Table(Terrain,$A),e:core.Entity,s:^Source) -> bool {
    marker,known:=core.get(terrains,e)
    return known && (s.kind==.Heightfield || marker.ground==0)
}

// An edit, with its terrain chosen, and the same brush on each terrain it
// reaches past the sides of those it writes, over a corner of several too: so
// the samples they share stay one. Each brush says which sides of its Volume
// go on (Brush.open).
EDIT_SPREAD :: 8 // the Volumes around a corner
edit_spread :: proc(asked:Edit_Request,data:^Terrain_Data,terrains:^core.Table(Terrain,$A),worlds:^core.Table(core.World_Transform,$B)) -> (spread:[EDIT_SPREAD]Edit_Request,count:int) {
    spread[0],count=asked,1
    spread[0].brush.open={}
    if asked.owner==core.NONE {
        owner,found:=dig_owner(asked.brush,data,terrains,worlds)
        if !found {return}
        spread[0].owner=owner
    }
    for k:=0;k<count;k+=1 {
        a:=spread[k].owner
        marker,known:=core.get(terrains,a)
        wa,placed:=core.get(worlds,a)
        entry:=known?data_find(data,marker.source):nil
        if entry==nil || !placed || !side_shared(terrains,a,&entry.source) {continue}
        beside: for other,row in terrains.values[:core.count(terrains)] {
            e:=core.entity_at(terrains,row)
            near:=data_find(data,other.source)
            wb,placed_b:=core.get(worlds,e)
            if e==a || near==nil || !placed_b || !side_shared(terrains,e,&near.source) {continue}
            side,_,_,meets:=side_of(&entry.source,wa.transform,&near.source,wb.transform)
            if !meets || !brush_reaches(asked.brush,&near.source,wb.transform) {continue}
            if entry.source.kind==.Volume {spread[k].brush.open+={side}}
            for request in spread[:count] {if request.owner==e {continue beside}}
            if count==EDIT_SPREAD {continue}
            spread[count]={owner=e,brush=asked.brush}
            spread[count].brush.open={}
            count+=1
        }
    }
    return
}

// Whether a brush in the world reaches the box of a terrain: over x and z of
// a Heightfield, and of a Volume as far as the distances it changes.
brush_reaches :: proc(b:Brush,s:^Source,place:mm.Transform) -> bool {
    volume:=s.kind==.Volume
    reach:=max(b.radius,linalg.length(b.extent),linalg.length(b.delta)+b.radius)
    if volume {reach+=b.blend+s.cell*SDF_BAND_CELLS*abs(place.scale.x)}
    low,high:=source_box(s,{},grid_size(s,.Field)-1)
    box:=mm.aabb_transform(mm.Aabb{min=low,max=high},mm.transform_matrix(place))
    for axis in 0..<3 {
        if axis==1 && !volume {continue}
        if b.center[axis]+reach<box.min[axis] || b.center[axis]-reach>box.max[axis] {return false}
    }
    return true
}

// The side of a terrain a that another of its kind, b, meets, and where the
// first sample of b is among those of a; ok false where they do not meet:
// another cell or chunk, another turn or scale, samples off the lattice,
// sides apart, or shifted along the side by a part of a chunk.
side_of :: proc "contextless" (sa:^Source,wa:mm.Transform,sb:^Source,wb:mm.Transform) -> (side:int,offset:[3]int,dy:f32,ok:bool) {
    if sa.kind!=sb.kind || sb.cell!=sa.cell || sb.chunk_cells!=sa.chunk_cells {return}
    if abs(abs(linalg.dot(quaternion_vector(wa.rotation),quaternion_vector(wb.rotation)))-1)>1e-5 || linalg.length(wa.scale-wb.scale)>1e-5*linalg.length(wa.scale) {return}
    corner:=mm.mat4_point(linalg.inverse(mm.transform_matrix(wa)),mm.mat4_point(mm.transform_matrix(wb),source_origin(sb)))-source_origin(sa)
    volume:=sa.kind==.Volume
    na,nb:=grid_size(sa,.Field),grid_size(sb,.Field)
    d:[3]int
    for axis in 0..<3 {
        if axis==1 && !volume {continue}
        at:=corner[axis]/sa.cell
        d[axis]=int(math.round(at))
        if !(abs(at-f32(d[axis]))<=1e-3) {return}
    }
    side=-1
    for candidate in 0..<(volume?SIDES:4) {
        axis:=side_axis(candidate)
        if candidate&1==1?d[axis]==na[axis]-1:d[axis]+nb[axis]-1==0 {side=candidate;break}
    }
    if side<0 {return}
    // Along the side: a whole number of chunks, and some cells in common.
    for axis in 0..<3 {
        if axis==side_axis(side) || axis==1 && !volume {continue}
        if d[axis]%int(sa.chunk_cells)!=0 || d[axis]>=na[axis]-1 || d[axis]+nb[axis]-1<=0 {return}
    }
    return side,d,volume?0:corner.y,true
}

@(private="file")
quaternion_vector :: #force_inline proc "contextless" (q:quaternion128) -> [4]f32 {return {q.x,q.y,q.z,q.w}}

// What orders two terrains that meet: their Id, or without one their entity.
@(private="file")
owner_id :: proc(ids:^core.Table(core.Id,.Read),e:core.Entity) -> u64 {
    if ids!=nil {if id,has:=core.get(ids,e);has {return u64(id.value)}}
    return u64(e)
}

// What the builds of an owner read across its sides, from the data as it is.
@(private)
owner_edges :: proc(resident:^Terrain_Resident,data:^Terrain_Data,owner:^Resident_Owner) -> (edges:[SIDES]Edge_Read) {
    for side,i in owner.sides {
        if side.owner<0 {continue}
        if entry:=data_find(data,side.source);entry!=nil {edges[i]={&entry.source,side.offset,side.dy,side.owns,owner_open(&resident.owners[side.owner]),entry.id}}
    }
    return
}

// The sides of an owner another terrain goes on from.
@(private="file")
owner_open :: proc "contextless" (owner:^Resident_Owner) -> (open:Side_Set) {
    for side,i in owner.sides {if side.owner>=0 {open+={i}}}
    return
}

// The height of a sample of the other side, as one of this terrain; false
// where it is past its source or its page is not in memory.
@(private)
edge_read :: #force_inline proc "contextless" (e:Edge_Read,x,z:int) -> (h:f32,ok:bool) {
    if e.s==nil {return}
    p:=[2]int{x,z}-e.offset.xz
    if p.x<0 || p.y<0 || p.x>=int(e.s.samples.x) || p.y>=int(e.s.samples.z) || !cell_held(e.s,min(p.x,int(e.s.samples.x)-2),min(p.y,int(e.s.samples.z)-2)) {return}
    return grid_get(&e.s.field,p.x,p.y)+e.dy,true
}

// Whether sample p of a source lies on its side.
@(private)
edge_on :: #force_inline proc "contextless" (s:^Source,side:int,p:[3]int) -> bool {
    axis:=side_axis(side)
    return p[axis]==(side&1==0?0:int(s.samples[axis])-1)
}

// The height of sample x,z of a Heightfield with what lies beside it: a
// sample of an edge another terrain owns is its, and one past a side with a
// terrain is that terrain's; past a side without one, the nearest of its own.
@(private)
edge_height :: proc "contextless" (s:^Source,edges:^[SIDES]Edge_Read,x,z:int) -> f32 {
    nx,nz:=int(s.samples.x),int(s.samples.z)
    side:=-1
    switch {
    case x<0:   side=0
    case x>=nx: side=1
    case z<0:   side=2
    case z>=nz: side=3
    }
    if edges!=nil {
        if side>=0 {
            if h,ok:=edge_read(edges[side],x,z);ok {return h}
        } else {
            for e,i in edges {if e.owns && edge_on(s,i,{x,0,z}) {if h,ok:=edge_read(e,x,z);ok {return h}}}
        }
    }
    return grid_get(&s.field,clamp(x,0,nx-1),clamp(z,0,nz-1))
}

// The side of a source a sample past it lies beyond, -1 for one inside.
@(private)
edge_beyond :: #force_inline proc "contextless" (s:^Source,x,z:int) -> int {
    switch {
    case x<0:                  return 0
    case x>=int(s.samples.x):  return 1
    case z<0:                  return 2
    case z>=int(s.samples.z):  return 3
    }
    return -1
}

// Whether a source has a terrain beyond the side sample x,z lies past.
@(private)
edge_has :: #force_inline proc "contextless" (s:^Source,edges:^[SIDES]Edge_Read,x,z:int) -> bool {
    side:=edge_beyond(s,x,z)
    return edges!=nil && side>=0 && edges[side].s!=nil
}

// The owner of a sample of a side: the source beside it and where it is
// there, for what else it holds (weights, paint); ok false where this source
// owns it, or the page of the other is not in memory.
@(private)
edge_owner :: proc "contextless" (s:^Source,edges:^[SIDES]Edge_Read,p:[3]int) -> (other:^Source,q:[3]int,ok:bool) {
    if edges==nil {return}
    for e,i in edges {
        if e.s==nil || !e.owns || !edge_on(s,i,p) {continue}
        q=p-e.offset
        if !grid_inside(&e.s.field,q) {continue}
        if s.kind==.Volume?!source_region_held(e.s,q,q):!cell_held(e.s,min(q.x,int(e.s.samples.x)-2),min(q.z,int(e.s.samples.z)-2)) {continue}
        return e.s,q,true
    }
    return
}

// Of the samples low to high of a Volume, held on this side, what a build of
// them reads of the Volume beside a side, in the samples of that one: those
// within VOLUME_HALO past the side, and those of the side where it owns them.
// ok false where low to high does not reach the side.
@(private)
edge_region :: proc "contextless" (s:^Source,e:^Edge_Read,side:int,low,high:[3]int) -> (from,to:[3]int,ok:bool) {
    axis:=side_axis(side)
    face:=side&1==0?0:int(s.samples[axis])-1
    if e.s==nil || low[axis]>face || high[axis]<face {return}
    from,to=low,high
    if side&1==0 {from[axis],to[axis]=-VOLUME_HALO,e.owns?0:-1} else {from[axis],to[axis]=e.owns?face:face+1,face+VOLUME_HALO}
    for a in 0..<3 {
        from[a],to[a]=max(from[a]-e.offset[a],0),min(to[a]-e.offset[a],int(e.s.samples[a])-1)
        if from[a]>to[a] {return}
    }
    return from,to,true
}

// The samples of a side of a Volume the one beside it goes on from, by the
// two axes along it: those inside what they share, and at an end of both, its
// own where both go on there too. Each builds the rest closed, both alike.
@(private)
edge_cover :: proc "contextless" (s:^Source,e:^Edge_Read,side:int) -> (low,high:[3]int) {
    if e.s==nil {return 0,-1}
    for axis in 0..<3 {
        if axis==side_axis(side) {continue}
        n,first,last:=int(s.samples[axis]),e.offset[axis],e.offset[axis]+int(e.s.samples[axis])-1
        low[axis]=first==0 && axis_side(axis,false) in e.open?0:max(first,0)+1
        high[axis]=last==n-1 && axis_side(axis,true) in e.open?n-1:min(last,n-1)-1
    }
    return
}

// A key of what a piece of samples low to high reads across the sides it
// reaches: the versions of the chunks of the other side along it. A piece
// whose neighbor changes there is built again. edits: by how many times their
// samples changed instead, which a page that comes leaves as it was: what
// collides there is read by it.
@(private)
edge_key :: proc(resident:^Terrain_Resident,data:^Terrain_Data,owner:^Resident_Owner,s:^Source,low,high:[3]int,edits:=false) -> (key:u64) {
    cells:=int(s.chunk_cells)
    // The gradients of a Volume read a side from a chunk that stops short of it.
    reach:=s.kind==.Volume?VOLUME_HALO:0
    for side,i in owner.sides {
        axis:=side_axis(i)
        if side.owner<0 || (i&1==0?low[axis]-reach>0:high[axis]+reach<int(s.samples[axis])-1) {continue}
        entry:=data_find(data,side.source)
        if entry==nil {continue}
        o:=&entry.source
        key=base.hash_mix(key|1,u64(i)+u64(side.offset.x)*7+u64(side.offset.z)*131+u64(side.offset.y)*8191+u64(side.owns))
        if s.kind==.Volume {key=base.hash_mix(key,u64(transmute(u8)owner_open(&resident.owners[side.owner])))}
        // The chunks of the other along this piece, and one more each way for its normals.
        a:=low-side.offset-2
        b:=high-side.offset+2
        if b.x<0 || b.y<0 || b.z<0 {continue}
        n:=chunk_counts(o)
        for cz in max(a.z/cells,0)..=min(b.z/cells,n.z-1) {for cy in max(a.y/cells,0)..=min(b.y/cells,n.y-1) {for cx in max(a.x/cells,0)..=min(b.x/cells,n.x-1) {
            index:=chunk_index(o,{i32(cx),i32(cy),i32(cz)})
            if index>=0 && index<len(entry.versions) {key=base.hash_mix(key,u64(edits?data_edits(entry,index):entry.versions[index]))}
        }}}
    }
    return
}

// Chunk coordinates of the neighboring origin, in this terrain's grid.
@(private)
side_origin :: proc "contextless" (side:Owner_Side,i:int,here,there:[2]int) -> [2]int {
    switch i {
    case 0: return {-there.x,side.shift}
    case 1: return {here.x,side.shift}
    case 2: return {side.shift,-there.y}
    }
    return {side.shift,here.y}
}

// What the borders of the pieces of a source are built from, for its owner:
// its chunks and those of the terrains beside it.
@(private)
resident_border :: proc(resident:^Terrain_Resident,source:^Resident_Source) -> (b:Border_Levels) {
    q:=&source.quad
    b={counts=q.counts[0],deep=source.deep}
    owner:=resident_owner_find(resident,source.owner,source.id)
    if owner==nil {return}
    for side,i in owner.sides {
        if side.owner<0 || side.owner>=len(resident.owners) {continue}
        other:=&resident.owners[side.owner]
        beside:=resident_source_find(resident,other.source,other.entity)
        if beside==nil || len(beside.deep)==0 {continue}
        counts:=beside.quad.counts[0]
        shift:=side_origin(side,i,b.counts,counts)
        b.sides[i]={counts=counts,deep=beside.deep,shift=shift}
    }
    return
}
