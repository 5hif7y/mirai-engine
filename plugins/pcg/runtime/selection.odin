package pcg

import "base:intrinsics"
import "base:runtime"
import "mirai:core"
import "mirai:std/base"

// Which cells spent the tick's budget. A snapshot holds their immutable
// results, including for earlier steps that ask what stood here last tick.
@(storage)
Pcg_Selection :: struct {
    graphs:[dynamic]Graph_Selection,
    cells:[dynamic]Cell_Selection,
    epoch:u64 `mirai:"transient"`,
}
Graph_Selection :: struct {state:Graph_State,count:int}
Cell_Selection :: struct {state:Cell_State,content:u64,result:^Result}
Result :: struct {
    holders:i32,
    allocator:runtime.Allocator,
    placed:[dynamic]Placed,
    occupied:Occupancy,
    occupied_hash:u64,
}

@(private)
release :: proc(result:^Result) {
    if result!=nil && intrinsics.atomic_sub(&result.holders,1)==1 {
        delete(result.placed)
        free(result,result.allocator)
    }
}

pcg_selection_free :: proc(s:^Pcg_Selection) {
    for c in s.cells {release(c.result)}
    delete(s.cells);delete(s.graphs)
    s^={}
}

pcg_selection_copy :: proc(dst,src:^Pcg_Selection) -> bool {
    if dst==src {return true}
    if reserve(&dst.graphs,len(src.graphs))!=nil || reserve(&dst.cells,len(src.cells))!=nil {return false}
    for c in dst.cells {release(c.result)}
    clear(&dst.graphs);clear(&dst.cells)
    append(&dst.graphs,..src.graphs[:]);append(&dst.cells,..src.cells[:])
    for c in dst.cells {if c.result!=nil {intrinsics.atomic_add(&c.result.holders,1)}}
    dst.epoch=max(dst.epoch,src.epoch)+1
    return true
}

pcg_selection_swap :: proc(a,b:^Pcg_Selection) {
    a^,b^=b^,a^
    a.epoch=max(a.epoch,b.epoch)+1
    b.epoch=a.epoch
}

@(private)
cell_bind :: proc(cell:^Generated_Cell,key:u64,result:^Result) {
    cell.content=key
    if result==nil {cell.placed,cell.occupied,cell.occupied_hash=nil,{},0;return}
    cell.placed,cell.occupied,cell.occupied_hash=result.placed,result.occupied,result.occupied_hash
}

// Swap and restore invalidate only the view. The next tick sees the selection
// at its beginning, even in systems that run before pcg_update.
@(step="fixed late",loops="game editor",stage="begin",stale="Pcg_Selection")
pcg_bind :: proc(g:^Pcg_Generated,selection:core.Ref(Pcg_Selection),allocator:runtime.Allocator) {
    s:=selection.ptr
    if g==nil || s==nil || g.epoch==s.epoch {return}
    context.allocator=allocator
    for &graph in g.graphs[min(len(g.graphs),len(s.graphs)):] {graph_cells_free(&graph)}
    if resize(&g.graphs,len(s.graphs))!=nil {return}
    at:=0
    for &graph,i in g.graphs {
        graph.state=s.graphs[i].state
        if resize(&graph.cells,s.graphs[i].count)!=nil {return}
        for &cell in graph.cells {
            c:=s.cells[at];at+=1
            cell.state=c.state
            if c.result!=nil && g.cache[c.content]!=c.result {
                release(g.cache[c.content])
                intrinsics.atomic_add(&c.result.holders,1)
                g.cache[c.content]=c.result
            }
            cell_bind(&cell,c.content,c.result)
        }
    }
    g.epoch=s.epoch
}

@(private)
selection_keep :: proc(s:^Pcg_Selection,g:^Pcg_Generated) -> bool {
    n:=0
    for graph in g.graphs {n+=len(graph.cells)}
    if reserve(&s.graphs,len(g.graphs))!=nil || reserve(&s.cells,n)!=nil {return false}
    for c in s.cells {release(c.result)}
    clear(&s.graphs);clear(&s.cells)
    for graph in g.graphs {
        append(&s.graphs,Graph_Selection{graph.state,len(graph.cells)})
        for &cell in graph.cells {
            result:=g.cache[cell.content]
            if result!=nil {intrinsics.atomic_add(&result.holders,1)}
            append(&s.cells,Cell_Selection{cell.state,cell.content,result})
        }
    }
    for key,result in g.cache {
        if intrinsics.atomic_load(&result.holders)==1 {delete_key(&g.cache,key);release(result)}
    }
    return true
}

@(private)
build_key :: proc(key:u64,b:^Build) -> u64 {
    mix :: proc(h:u64,v:[]$T) -> u64 {return base.hash64(([^]byte)(raw_data(v))[:len(v)*size_of(T)],base.hash_mix(h,u64(len(v))))}
    t:=b.input.ground
    h:=base.hash_mix(base.hash_mix(key,b.suppressed),transmute(u64)b.input.coord)
    h=base.hash_mix(h,u64(t.samples)<<32|u64(transmute(u32)t.cell_size))
    return mix(mix(mix(mix(mix(base.hash_mix(h,u64(t.absent)),t.heights),t.weights),t.layers),t.kept),t.keys)
}
