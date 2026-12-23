package mirai_physics

import "core:testing"
import "mirai:std/geom"

// Cubes of 1 m on a grid, bonded where they touch, every third by a sliver; those of the lowest row are anchors.
@(private="file")
load_test_create :: proc(w:^World,cells:[][3]int,desc:Breakable_Desc,sliver:f32=1) -> Breakable_Handle {
    desc:=desc
    centers:=make([]Vec3,len(cells),context.temp_allocator)
    anchors:=make([]bool,len(cells),context.temp_allocator)
    bonds:=make([dynamic]geom.Fracture_Connection,context.temp_allocator)
    for cell,at in cells {
        centers[at]={f32(cell.x),f32(cell.y)+.5,f32(cell.z)}
        anchors[at]=cell.y==0
        for next,to in cells[at+1:] {
            apart:=next-cell
            if apart.x*apart.x+apart.y*apart.y+apart.z*apart.z==1 {append(&bonds,geom.Fracture_Connection{u32(at),u32(at+1+to),sliver if len(bonds)%3==2 else 1})}
        }
    }
    desc.piece_anchors=anchors
    h,error:=test_bonded_cubes(w,desc,centers,bonds[:])
    assert(error==.None)
    return h
}

Load_Shape :: enum {Wall,Wall_With_Door,Arch,Walls_And_Roof,Cantilever,Tower}

@(private="file")
load_test_cells :: proc(shape:Load_Shape) -> [][3]int {
    cells:=make([dynamic][3]int,context.temp_allocator)
    switch shape {
    case .Wall,.Wall_With_Door:
        for y in 0..<5 {for x in 0..<9 {if shape==.Wall || y>2 || x<4 || x>5 {append(&cells,[3]int{x,y,0})}}}
    case .Arch:
        for y in 0..<5 {for x in 0..<7 {if y==4 || x==0 || x==6 {append(&cells,[3]int{x,y,0})}}}
    case .Walls_And_Roof:
        for y in 0..<5 {for z in 0..<5 {for x in 0..<5 {if y==4 || x==0 || x==4 || z==0 || z==4 {append(&cells,[3]int{x,y,z})}}}}
    case .Tower:
        for y in 0..<14 {for z in 0..<4 {for x in 0..<8 {if x==0 || x==7 || z==0 || z==3 {append(&cells,[3]int{x,y,z})}}}}
    case .Cantilever:
        for y in 0..<4 {append(&cells,[3]int{0,y,0})}
        for x in 1..<6 {append(&cells,[3]int{x,3,0})}
    }
    return cells[:]
}

@(private="file")
load_test_loose :: proc(w:^World,h:Breakable_Handle) -> (loose:int) {
    pieces:[512]Piece_Info
    for piece in pieces[:breakable_pieces(w,h,pieces[:])] {loose+=int(piece.group!=0)}
    return
}

// Whatever its shape, a breakable carries whole what it was made to: asked at the strictest margin, no bond
// breaks. That holds of a Voronoi cut too, with its slivers and its tiny faces.
@(test)
a_breakable_that_stands_whole_holds_its_weight :: proc(t:^testing.T) {
    desc:=BREAKABLE_DESC_DEFAULT;desc.load_margin=1
    for shape in 0..=len(Load_Shape) {
        w:World;testing.expect(t,test_destruct_world(&w,512,512));defer world_destroy(&w)
        h:Breakable_Handle
        if shape<len(Load_Shape) {
            h=load_test_create(&w,load_test_cells(Load_Shape(shape)),desc,sliver=1e-30)
        } else {
            h,_=test_destructible(&w,{6,4,.5},{0,2,0},120,true,desc)
        }
        // It weighs from the first step on: made without gravity, it takes its loads when there is some.
        world_set_gravity(&w,{});test_steps(&w,2);world_set_gravity(&w,{0,-9.81,0})
        for _ in 0..<3 {
            _,changed,_:=break_apply(&w,{breakable=h,piece=-1,kind=.Load})
            testing.expectf(t,!changed,"shape %v breaks by itself",shape)
        }
        test_steps(&w,30)
        testing.expect(t,breakable_revision(&w,h)==0 && breakable_state_version(&w,h)==0)
        d,_:=breakable_read(&w,h)
        most:f32
        for bond:=d.bond_list;bond>=0;bond=w.bonds[bond].next {
            testing.expect(t,finite(w.bonds[bond].load))
            most=max(most,w.bonds[bond].load/min(w.pieces[w.bonds[bond].a].volume,w.pieces[w.bonds[bond].b].volume))
        }
        testing.expectf(t,most>LOAD_FLOOR,"shape %v: no bond carries more than the least",shape)
    }
}

// What loses its support comes down in waves, some ticks apart and a finite number; without a margin it hangs.
// The same state gives the same collapse after a restore, and in a passive world that is told the events.
@(test)
what_loses_its_support_comes_down_in_waves_alike_everywhere :: proc(t:^testing.T) {
    Case :: struct {shape:Load_Shape,margin:f32,point:Vec3,radius:f32,falls:bool,most:int,gravity_scale:f32}
    for c in ([?]Case{
        {.Tower,8,{7,2,1.5},4.4,true,280,1},           // most of the base of one side, at the margin of a building
        {.Tower,8,{7,2,1.5},4.4,false,60,0},           // the same where nothing weighs
        {.Wall,1,{1,1.5,0},2,true,40,1},               // the left end of its base
        {.Wall,0,{1,1.5,0},2,false,14,1},               // the same, whatever its weight
        {.Arch,1,{6,1.5,0},1.2,true,14,1},              // a leg: the span hangs from the other
        {.Walls_And_Roof,1,{4,1.5,2},2.6,true,100,1},  // a wall
        {.Walls_And_Roof,8,{0,3.5,0},.6,false,3,1},      // a corner of the top: it stands
    }) {
        w,copy_of,told,resumed:World
        testing.expect(t,test_destruct_world(&w,512,512) && test_destruct_world(&copy_of,512,512) && test_destruct_world(&told,512,512) && test_destruct_world(&resumed,512,512))
        defer {world_destroy(&w);world_destroy(&copy_of);world_destroy(&told);world_destroy(&resumed)}
        desc:=BREAKABLE_DESC_DEFAULT
        desc.load_margin,desc.impact_damage,desc.brittleness,desc.debris_share=c.margin,false,0,0
        desc.gravity_scale=c.gravity_scale
        h:=load_test_create(&w,load_test_cells(c.shape),desc)
        load_test_create(&copy_of,load_test_cells(c.shape),desc)
        later:=load_test_create(&resumed,load_test_cells(c.shape),desc)
        desc.passive=true
        other:=load_test_create(&told,load_test_cells(c.shape),desc)
        event,_,_:=break_apply(&w,{breakable=h,piece=-1,kind=.Damage,strain=1000,region={point=c.point,radius=c.radius}})
        event.breakable=other
        break_apply(&told,event)
        first:=load_test_loose(&w,h)
        _,copied:=world_state_copy(&copy_of,&w)
        testing.expect(t,copied)
        waves,last:=0,0
        for tick in 1..=240 {
            world_step(&w,1.0/60);world_step(&copy_of,1.0/60);world_step(&told,1.0/60)
            for seen in world_events(&w).breaks {
                if seen.kind!=.Load {continue}
                testing.expect(t,tick-last>=LOAD_WAVE_TICKS || waves==0)
                waves+=1;last=tick
                same:=seen;same.breakable=other
                _,changed,_:=break_apply(&told,same)
                testing.expect(t,changed)
            }
            if !testing.expect_value(t,world_hash(&copy_of),world_hash(&w)) {return}
            // A state written while a wave waits goes on with it at its tick.
            if tick==2 {
                state:=make([]u8,breakable_state_size(&w,h),context.temp_allocator)
                breakable_state_write(&w,h,state)
                testing.expect(t,breakable_state_apply(&resumed,later,state))
            } else if tick>2 {
                world_step(&resumed,1.0/60)
                if !testing.expect_value(t,breakable_check(&resumed,later),breakable_check(&w,h)) {return}
            }
        }
        loose:=load_test_loose(&w,h)
        testing.expectf(t,(waves>0)==c.falls && (loose>first)==c.falls && loose<=c.most,"%v at margin %v: %d pieces came off at once and %d in all, in %d waves",c.shape,c.margin,first,loose,waves)
        testing.expect_value(t,breakable_check(&told,other),breakable_check(&w,h))
        testing.expect(t,last<200)
    }
}

// A building weighs by the gravity of its place, which may be none where the world has some.
@(test)
a_breakable_weighs_by_the_gravity_of_its_place :: proc(t:^testing.T) {
    for place in ([2]Vec3{{},{0,-9.81,0}}) {
        w:World;testing.expect(t,test_destruct_world(&w));defer world_destroy(&w)
        world_set_gravity(&w,{0,-9.81,0} if place=={} else {})
        desc:=BREAKABLE_DESC_DEFAULT;desc.load_margin,desc.impact_damage,desc.brittleness=1,false,0
        h:=load_test_create(&w,load_test_cells(.Arch),desc)
        place:=place
        step :: proc(w:^World,place:^Vec3) {
            world_set_body_gravity(w,w.gravity,proc(user:rawptr,_:Vec3) -> Vec3 {return (^Vec3)(user)^},place,true)
            world_step(w,1.0/60)
        }
        step(&w,&place)
        break_apply(&w,{breakable=h,piece=-1,kind=.Damage,strain=1000,region={point={6,1.5,0},radius=1.2}})
        waves:=0
        for _ in 0..<20 {step(&w,&place);for seen in world_events(&w).breaks {waves+=int(seen.kind==.Load)}}
        testing.expectf(t,(waves>0)==(place!={}),"gravity %v: %d waves",place,waves)
    }
}
