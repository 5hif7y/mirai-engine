package ai

import "core:testing"

near :: proc(a,b:f32,eps:f32=1e-4) -> bool {return abs(a-b)<=eps}
near_vec :: proc(a,b:$V/[$N]f32,eps:f32=1e-4) -> bool {
    for i in 0..<N {if abs(a[i]-b[i])>eps {return false}}
    return true
}

@(test)
open_set_pops_in_key_order_and_moves_improved_nodes :: proc(t:^testing.T) {
    open:Open_Set
    testing.expect(t,open_init(&open,8,8))
    defer open_destroy(&open)
    for key,node in ([]f32{5,3,8,1,9,2}) {testing.expect(t,open_push(&open,u32(node),key))}
    testing.expect(t,open_push(&open,2,0.5)) // lower: moves up
    testing.expect(t,open_push(&open,4,100)) // higher: ignored
    testing.expect(t,open_contains(&open,4) && !open_contains(&open,7))
    order:[8]u32
    count:=0
    for {
        node,_,ok:=open_pop(&open)
        if !ok {break}
        order[count]=node;count+=1
    }
    testing.expect_value(t,count,6)
    testing.expect(t,order[0]==2 && order[1]==3 && order[2]==5 && order[3]==1 && order[4]==0 && order[5]==4)
    testing.expect(t,!open_contains(&open,2))
}

@(test)
open_set_refuses_new_nodes_when_full_and_after_clear_starts_empty :: proc(t:^testing.T) {
    open:Open_Set
    testing.expect(t,open_init(&open,6,2))
    defer open_destroy(&open)
    testing.expect(t,open_push(&open,0,1) && open_push(&open,1,2))
    testing.expect(t,!open_push(&open,2,0))
    testing.expect(t,open_push(&open,1,0.5)) // an open node can still improve
    testing.expect(t,!open_push(&open,99,1))
    testing.expect_value(t,open.failed,u64(1))
    testing.expect_value(t,open.peak,2)
    open_clear(&open)
    testing.expect(t,open.count==0 && !open_contains(&open,0) && !open_contains(&open,1))
    testing.expect(t,open_push(&open,2,3))
    _,_,empty:=open_pop(&open)
    _,_,none:=open_pop(&open)
    testing.expect(t,empty && !none)
    bad:Open_Set
    testing.expect(t,!open_init(&bad,0,4) && !open_init(&bad,4,0))
    testing.expect(t,!open_push(&bad,0,1))
    _,_,nothing:=open_pop(&bad)
    testing.expect(t,!nothing)
}

edges_of :: proc(edges:[][]Edge,node:u64,list:^Edge_List) {
    for edge in edges[node] {edge_add(list,edge.to,edge.cost)}
}
no_estimate :: proc(edges:[][]Edge,node,goal:u64) -> f32 {return 0}

@(test)
graph_search_chooses_the_cheapest_path :: proc(t:^testing.T) {
    edges:=[][]Edge{{{to=1,cost=1},{to=2,cost=5}},{{to=3,cost=1}},{{to=3,cost=1}},{{to=4,cost=1}},{}}
    s:Search
    testing.expect(t,search_init(&s,{nodes=5}))
    defer search_destroy(&s)
    path:[8]u64
    testing.expect(t,search_run(&s,0,4,edges,edges_of,no_estimate)==.Found)
    count,status:=search_path(&s,path[:])
    testing.expect(t,status==.Found && count==4 && path[0]==0 && path[1]==1 && path[2]==3 && path[3]==4)
    testing.expect(t,near(search_cost(&s),3))
    testing.expect(t,search_run(&s,2,2,edges,edges_of,no_estimate)==.Found)
    count,status=search_path(&s,path[:])
    testing.expect(t,status==.Found && count==1 && path[0]==2)
    testing.expect(t,search_run(&s,4,0,edges,edges_of,no_estimate)==.No_Path)
    count,status=search_path(&s,path[:])
    testing.expect(t,status==.Invalid && count==0)
}

@(test)
graph_search_handles_generation_wrap_short_outputs_and_invalid_nodes :: proc(t:^testing.T) {
    edges:=[][]Edge{{{to=1,cost=1}},{{to=2,cost=1}},{}}
    s:Search
    testing.expect(t,!search_init(&s,{}))
    testing.expect(t,search_run(&s,0,1,edges,edges_of,no_estimate)==.Invalid)
    testing.expect(t,search_init(&s,{nodes=3}))
    defer search_destroy(&s)
    s.generation=max(u32)-1
    path:[3]u64
    for _ in 0..<4 {
        testing.expect(t,search_run(&s,0,2,edges,edges_of,no_estimate)==.Found)
        count,status:=search_path(&s,path[:2])
        testing.expect(t,status==.Output_Full && count==0)
        count,status=search_path(&s,path[:])
        testing.expect(t,status==.Found && count==3)
    }
    testing.expect(t,s.generation<4 && s.stats.searches==4)
    testing.expect(t,search_run(&s,0,7,edges,edges_of,no_estimate)==.Invalid)
    testing.expect(t,search_run(&s,0,1,edges,edges_of,no_estimate)==.Found)
    count,status:=search_path(&s,path[:2])
    testing.expect(t,status==.Found && count==2)
}

@(test)
search_reports_a_full_open_set_and_edge_overflow :: proc(t:^testing.T) {
    fan:[9]Edge
    for &edge,i in fan {edge={to=u64(i+1),cost=1}}
    edges:[10][]Edge
    edges[0]=fan[:]
    for c in ([]struct {open:int,status:Search_Status}{{3,.Open_Full},{0,.No_Path}}) {
        s:Search
        testing.expect(t,search_init(&s,{nodes=10,open=c.open,max_edges=4}))
        defer search_destroy(&s)
        testing.expect_value(t,search_run(&s,0,9,edges[:],edges_of,no_estimate),c.status)
        if c.open==3 {testing.expect(t,s.stats.open_full==1 && s.stats.peak_open<=3)}
        list:=Edge_List{items=s.edges}
        edges_of(edges[:],0,&list)
        testing.expect(t,list.count==4 && list.dropped==5)
    }
}

Line :: struct {shift:uint,accepted:int}
line_edges :: proc(line:^Line,node:u64,list:^Edge_List) {
    i:=node>>line.shift
    if i>0 {edge_add(list,(i-1)<<line.shift,1)}
    if i<19 {edge_add(list,(i+1)<<line.shift,1)}
}
line_blind :: proc(line:^Line,node,goal:u64) -> f32 {return 0}
line_distance :: proc(line:^Line,node,goal:u64) -> f32 {return f32(abs(int(goal)-int(node)))}
line_accept :: proc(line:^Line,slot:u32,edge:Edge) {line.accepted+=1}

@(test)
a_good_heuristic_expands_fewer_nodes_than_none :: proc(t:^testing.T) {
    s:Search
    testing.expect(t,search_init(&s,{nodes=20}))
    defer search_destroy(&s)
    line:Line
    path:[20]u64
    testing.expect(t,search_run(&s,5,15,&line,line_edges,line_blind)==.Found)
    count,status:=search_path(&s,path[:])
    blind:=s.stats.expanded
    testing.expect(t,status==.Found && count==11)
    testing.expect(t,search_run(&s,5,15,&line,line_edges,line_distance)==.Found)
    count,status=search_path(&s,path[:])
    testing.expect(t,status==.Found && count==11 && near(search_cost(&s),10))
    testing.expect(t,s.stats.expanded<blind && s.stats.expanded==10)
}

// Keys far apart, as the polygons of a tiled navmesh.
@(test)
a_keyed_search_finds_paths_over_sparse_keys_and_recovers_from_overflow :: proc(t:^testing.T) {
    line:=Line{shift=40}
    path:[20]u64
    for c in ([]struct {nodes:int,start,goal:u64}{{4,0,2},{32,3,12}}) {
        s:Search
        testing.expect(t,search_init(&s,{nodes=c.nodes,keyed=true}))
        defer search_destroy(&s)
        if c.nodes==4 {
            testing.expect(t,search_run(&s,0,10<<40,&line,line_edges,line_blind)==.Open_Full)
        }
        start,goal:=c.start<<40,c.goal<<40
        testing.expect(t,search_run(&s,start,goal,&line,line_edges,line_blind)==.Found)
        count,status:=search_path(&s,path[:])
        testing.expect(t,status==.Found && count==int(c.goal-c.start)+1)
        testing.expect(t,near(search_cost(&s),f32(c.goal-c.start)))
        for key,i in path[:count] {
            testing.expect_value(t,key,(c.start+u64(i))<<40)
            parent,ok:=search_parent(&s,key)
            testing.expect(t,ok==(i>0) && (!ok || parent==path[i-1]))
        }
    }
}

@(test)
a_search_in_steps_ends_where_a_whole_one_does :: proc(t:^testing.T) {
    s:Search
    testing.expect(t,search_init(&s,{nodes=20}))
    defer search_destroy(&s)
    space:Line
    status:=search_begin(&s,5,15,&space,line_blind)
    steps:=0
    for status==.Running {
        status=search_step(&s,&space,line_edges,line_blind,line_accept,3)
        steps+=1
    }
    testing.expect(t,status==.Found && near(search_cost(&s),10) && steps>1)
    testing.expect(t,space.accepted>=10)
    testing.expect_value(t,search_step(&s,&space,line_edges,line_blind,line_accept,3),Search_Status.Found)
}
