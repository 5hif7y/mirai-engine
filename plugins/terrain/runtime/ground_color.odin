package terrain

import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"
import "mirai:core"
import render "mirai:engine/render"
import "mirai:std/base"

// What stands on a terrain reads the color of its ground from the renderer
// (render.ground_chunk_set, mirai_ground_color in the material programs): each
// chunk shown, with the instance that draws it, the square of the world it
// covers and a revision of what it shows, its build with its maps and the
// values its entity gives its materials. One of a Heightfield is the ground of
// its square at every height, and one of a Volume only of its own: the floor
// and the ceiling of a cave in chunks over each other keep each its color. A
// node of the tree, a chunk of a Volume that falls short of its square and a
// terrain turned or scaled unevenly keep none: what reads the color there
// takes its fallback. So does a Volume off the grid of the chunks the renderer
// keeps, that of the nearest Heightfield, or without one of the nearest
// Volume. The renderer keeps so many chunks at once: the nearest to the view
// take the place of the farthest. The chunks are given again when the rows of
// the chunks, the values of an entity, the place of a terrain or the instances
// of the renderer change, or the view moves on by GROUND_VIEW_STEP; a frame
// without those does nothing.

GROUND_VIEW_STEP :: f32(8) // metres

@(storage,life="host")
Terrain_Ground_Color :: struct {
    shown:[render.GROUND_CHUNKS_MAX]render.Ground_Place, // of each chunk the renderer keeps
    count:int,
    world:core.World_Id,
    given:[4]u64,
}

@(step="render",loops="game editor",after="render_sync")
terrain_ground_color :: proc(
    g:^Terrain_Ground_Color,data:core.Ref(Terrain_Data),terrains:^core.Table(Terrain,.Read),chunks:^core.Table(Terrain_Chunk,.Read),worlds:^core.Table(core.World_Transform,.Read),
    looks:^core.Table(render.Material_Values,.Read),meshes:^core.Table(render.Mesh_Renderer,.Read),generated:^core.Table(render.Generated_Mesh,.Read),synced:core.Ref(render.Render_Sync),renderer:^render.Renderer,view:core.View,visual:core.Ref(Terrain_Visual),
) {
    if renderer==nil || synced.ptr==nil || data.ptr==nil {return}
    sync:=synced.ptr
    stood:=[3]i32{i32(math.floor(view.position.x/GROUND_VIEW_STEP)),i32(math.floor(view.position.y/GROUND_VIEW_STEP)),i32(math.floor(view.position.z/GROUND_VIEW_STEP))}
    given:=[4]u64{core.version(chunks)+core.layout(chunks),core.version(looks)+core.layout(looks)+core.version(generated)+core.layout(generated),render.instance_revision(renderer)+u64(render.instance_count(renderer)),base.hash64(mem.ptr_to_bytes(&stood))}
    for row in 0..<core.count(terrains) {
        if world,placed:=core.get(worlds,core.entity_at(terrains,row));placed {given[3]+=base.hash64(mem.ptr_to_bytes(&world.transform))}
    }
    if sync.world!=g.world {g.world,g.count,g.given=sync.world,0,{}}
    if visual.ptr!=nil {given[0]=base.hash_mix(given[0],visual.revision)}
    if given==g.given {return}
    g.given=given
    // From the middle of the chunk at a place to the view: along x and z alone for one of every height.
    away :: proc(place:render.Ground_Place,size:f32,view:core.View) -> f32 {
        d:=place.low+[3]f32{size,place.height,size}/2-view.position
        if place.height==0 {d.y=0}
        return linalg.length(d)
    }
    wanted:=make([dynamic]Ground_Wanted,context.temp_allocator)
    count:=core.count(chunks)
    play:=visual.ptr!=nil && len(visual.draws)>0
    if play {count=len(visual.draws)}
    for row in 0..<count {
        e:core.Entity
        chunk:Terrain_Chunk
        origin:[3]f32
        look:render.Material_Values
        mesh:render.Mesh_Renderer
        index:int
        if play {
            draw:=&visual.draws[row]
            e,chunk,origin,look,mesh=draw.chunk.owner,draw.chunk,draw.mesh.origin,draw.mesh.values,draw.mesh.renderer
            index=len(sync.drawn.entities)+draw.index
        } else {
            chunk,e=core.at(chunks,row),core.entity_at(chunks,row)
            look=render.appearance_of(looks,generated,e)
            drawn:bool
            mesh,drawn=render.mesh_of(meshes,generated,e,origin=&origin)
            if !drawn {continue}
            index=render.instance_of(sync,e)
        }
        marker,found:=core.get(terrains,chunk.owner)
        entry:=found?data_find(data.ptr,marker.source):nil
        world,placed:=core.get(worlds,e)
        if chunk.depth!=0 || entry==nil || !placed || index<0 {continue}
        if abs(world.rotation.w)<0.99999 || world.scale.x!=world.scale.z {continue}
        place,covers:=ground_place_of(&entry.source,chunk.coord,render.mesh_transform(world.transform,origin).position,world.scale)
        if !covers {continue}
        revision:=base.hash64(mem.ptr_to_bytes(&look),base.hash64(mem.ptr_to_bytes(&mesh.material),u64(chunk.revision)))
        size:=f32(entry.source.chunk_cells)*entry.source.cell*world.scale.x
        append(&wanted,Ground_Wanted{{place=place,instance=u32(index),size=size,revision=revision},away(place,size,view)})
    }
    slice.sort_by(wanted[:],proc(a,b:Ground_Wanted) -> bool {return a.away<b.away})
    base.truncate(&wanted,ground_grid_keep(wanted[:]))
    for i:=g.count-1;i>=0;i-=1 {
        kept:=false
        for chunk in wanted {kept||=chunk.place==g.shown[i]}
        if !kept {ground_color_drop(g,renderer,i)}
    }
    for chunk in wanted {
        held:=false
        for place in g.shown[:g.count] {held||=place==chunk.place}
        taken:=render.ground_chunk_set(renderer,g.world,chunk.chunk)
        if !taken && !held {
            // No slot is left: it takes that of the farthest chunk kept, when that one is clearly farther.
            farthest:=-1
            for place,i in g.shown[:g.count] {if farthest<0 || away(place,chunk.size,view)>away(g.shown[farthest],chunk.size,view) {farthest=i}}
            if farthest<0 || away(g.shown[farthest],chunk.size,view)<chunk.away+chunk.size/4 {break}
            ground_color_drop(g,renderer,farthest)
            taken=render.ground_chunk_set(renderer,g.world,chunk.chunk)
        }
        if taken && !held && g.count<len(g.shown) {g.shown[g.count]=chunk.place;g.count+=1}
    }
}

@(private)
Ground_Wanted :: struct {using chunk:render.Ground_Chunk,away:f32}

// What the chunk of a source at coord, placed at a point of the world, covers:
// one of a Heightfield every height over its square, and one of a Volume the
// slab of its own. ok false for one of a Volume that does not fill its square.
@(private)
ground_place_of :: proc "contextless" (s:^Source,coord:[3]i32,at,scale:[3]f32) -> (place:render.Ground_Place,ok:bool) {
    if s.kind==.Heightfield {return {low={at.x,0,at.z}},true}
    cells:=int(s.chunk_cells)
    for axis in ([2]int{0,2}) {if (int(coord[axis])+1)*cells>int(s.samples[axis])-1 {return}}
    place={low=at,height=f32(cells)*s.cell*scale.y}
    return place,place.height>0
}

// Leaves at the start of the chunks wanted, the nearest first, those of the
// one grid the renderer keeps, and says how many: the Heightfields, which are
// of one, and the Volumes on it, or without a Heightfield on that of the
// nearest Volume; and of these, those of the slabs of the nearest.
@(private)
ground_grid_keep :: proc "contextless" (wanted:[]Ground_Wanted) -> (count:int) {
    if len(wanted)==0 {return}
    grid:=wanted[0]
    for chunk in wanted {if chunk.height==0 {grid=chunk;break}}
    slab:=render.Ground_Place{}
    on :: proc "contextless" (from,to,size:f32) -> bool {
        at:=(to-from)/size
        return abs(at-math.round(at))<0.005
    }
    for chunk in wanted {
        if chunk.height>0 {
            if chunk.size!=grid.size || !on(grid.low.x,chunk.low.x,grid.size) || !on(grid.low.z,chunk.low.z,grid.size) {continue}
            if slab.height==0 {slab=chunk.place}
            if chunk.height!=slab.height || !on(slab.low.y,chunk.low.y,slab.height) {continue}
        }
        wanted[count]=chunk
        count+=1
    }
    return
}

@(private)
ground_color_drop :: proc(g:^Terrain_Ground_Color,renderer:^render.Renderer,i:int) {
    render.ground_chunk_remove(renderer,g.world,g.shown[i])
    g.count-=1
    g.shown[i]=g.shown[g.count]
}
