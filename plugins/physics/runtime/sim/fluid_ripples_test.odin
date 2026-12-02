package mirai_physics

import "core:testing"
import cmath "core:math"

@(private="file")
rippled_sea :: proc(w:^World,cell:f32=0.5,damping:f32=0.3,follow:u64=0) -> Fluid_Handle {
    return fluid_create(w,{shape=.Plane,density=1000,waves={ripple_cell=cell,ripple_damping=damping,ripple_follow=follow}})
}

@(private="file")
floating :: proc(w:^World,half:Vec3,position:Vec3,density:f32) -> Body_Handle {
    desc:=BODY_DESC_DEFAULT
    desc.position=position
    body:=body_create(w,desc)
    shape:=SHAPE_DESC_DEFAULT
    shape.geometry=Box{half}
    shape.density=density
    shape_create(w,body,shape)
    return body
}

// The kernel of the appendix ([T] §8) is 1 at its middle and the same at the same distance; in water far
// deeper than its reach ([T] 52) it is that of deep water.
@(test)
the_kernel_of_the_ripples_is_that_of_the_appendix :: proc(t:^testing.T) {
    deep,far:Ripple_Kernel
    ripple_kernel_make(&deep,0)
    ripple_kernel_make(&far,1000)
    middle:=RIPPLE_REACH*RIPPLE_KERNEL+RIPPLE_REACH
    testing.expectf(t,abs(deep.taps[middle]-1)<1e-6,"G(0) %v",deep.taps[middle])
    testing.expectf(t,deep.taps[middle+1]==deep.taps[middle+RIPPLE_KERNEL] && deep.taps[middle-1]==deep.taps[middle+1],"G is the same at the same distance")
    for tap,i in deep.taps {testing.expectf(t,abs(tap-far.taps[i])<1e-3,"tap %d: deep %v, 1000 cells deep %v",i,tap,far.taps[i])}
    // Its values at one and six cells, from the sums of the appendix (scratchpad iw.py): 0.678 and -0.015.
    testing.expectf(t,abs(deep.taps[middle+1]-0.6783)<1e-3 && abs(deep.taps[middle+RIPPLE_REACH]+0.0150)<1e-3,"G(1) %v, G(6) %v",deep.taps[middle+1],deep.taps[middle+RIPPLE_REACH])
}

// A drop pushed on still water spreads as a ring and fades, whichever operator steps it, and stays finite.
@(test)
a_drop_on_the_water_spreads_as_a_ring_and_fades :: proc(t:^testing.T) {
    for operator in Ripple_Operator {
        w:World
        testing.expect(t,test_world(&w))
        defer world_destroy(&w)
        sea:=fluid_create(&w,{shape=.Plane,density=1000,waves={ripple_cell=0.5,ripple_damping=0.3,ripple_operator=operator}})
        world_step(&w,1.0/60)
        _,index:=fluid_read(&w,sea)
        g:=&w.fluid_ripples[index]
        if !testing.expect(t,g.placed,"the grid is placed with the first step") {return}
        N::RIPPLE_CELLS
        middle:=[2]f32{(f32(g.low.x)+N/2)*0.5,(f32(g.low.y)+N/2)*0.5}
        testing.expect(t,fluid_ripple_push(&w,sea,middle.x,middle.y,1.5,0.2),"the drop is pushed")
        ring :: proc(g:^Ripple_Grid) -> (radius:f32,energy:f64) {
            for j in 0..<i32(N) {
                for i in 0..<i32(N) {
                    h:=g.now[ripple_slot(g.low.x+i,g.low.y+j)]
                    energy+=f64(h)*f64(h)
                    // The radius of the energy: its mean distance from the drop.
                    radius+=f32(f64(h)*f64(h))*cmath.sqrt(f32((i-N/2)*(i-N/2)+(j-N/2)*(j-N/2)))
                }
            }
            radius/=max(f32(energy),1e-30)
            return
        }
        start_radius,start:=ring(g)
        radii:[3]f32
        energies:[3]f64
        for k in 0..<3 {
            for _ in 0..<30 {world_step(&w,1.0/60)}
            radii[k],energies[k]=ring(g)
        }
        // The mound first falls in at its middle, then the ring leaves.
        testing.expectf(t,radii[0]<radii[1] && radii[1]<radii[2] && radii[2]>1.2*start_radius,"%v: the ring goes out from %v: %v cells (energy %v)",operator,start_radius,radii,energies)
        testing.expectf(t,energies[2]<start,"%v: the drop fades: %v then %v",operator,start,energies)
        for _ in 0..<600 {world_step(&w,1.0/60)}
        _,late:=ring(g)
        testing.expectf(t,late==late && late<start,"%v: still finite and fading ten seconds on: %v",operator,late)
    }
}

// A standing wave of 8 cells, undamped, first crosses zero at a quarter of the period of [T] 31: exactly
// with the operator Exact; the kernel of the appendix, made for waves a few cells long, misses it.
@(test)
the_exact_ripples_keep_the_speed_of_deep_water :: proc(t:^testing.T) {
    quarter :: proc(t:^testing.T,operator:Ripple_Operator,kind:=Wave_Simd.Scalar) -> f32 {
        w:World
        testing.expect(t,test_world(&w))
        defer world_destroy(&w)
        sea:=fluid_create(&w,{shape=.Plane,density=1000,waves={ripple_cell=0.5,ripple_operator=operator,simd=kind}})
        world_step(&w,1.0/240)
        _,index:=fluid_read(&w,sea)
        g:=&w.fluid_ripples[index]
        N::RIPPLE_CELLS
        k:=2*f32(cmath.PI)/(8*0.5)
        for j in 0..<i32(N) {
            for i in 0..<i32(N) {
                h:=0.01*cmath.cos(k*f32(i-N/2)*0.5)
                g.now[ripple_slot(g.low.x+i,g.low.y+j)],g.before[ripple_slot(g.low.x+i,g.low.y+j)]=h,h
            }
        }
        middle:=ripple_slot(g.low.x+N/2,g.low.y+N/2)
        for step in 1..=480 {
            before:=g.now[middle]
            world_step(&w,1.0/240)
            // Equal heights at two steps: a crest half a step before the first.
            if g.now[middle]<=0 {return (f32(step)-0.5+before/(before-g.now[middle]))/240}
        }
        return -1
    }
    want:=0.25*2*f32(cmath.PI)/cmath.sqrt(SPECTRUM_GRAVITY*2*f32(cmath.PI)/4)
    exact,appendix:=quarter(t,.Exact),quarter(t,.Appendix)
    testing.expectf(t,abs(exact/want-1)<0.03,"Exact: a quarter period in %v s, [T] 31 %v s",exact,want)
    testing.expectf(t,abs(appendix/want-1)>0.03,"Appendix: a quarter period in %v s, [T] 31 %v s",appendix,want)
    // what runs the transforms keeps it: Float is the scalar's bits, Integer an approximation
    for kind in ([]Wave_Simd{.Float,.Integer}) {
        q:=quarter(t,.Exact,kind)
        testing.expectf(t,abs(q/want-1)<0.03,"Exact by %v: a quarter period in %v s, [T] 31 %v s",kind,q,want)
    }
}

// The shore of a prism stops its ripples: what is pushed in the pool stays inside it.
@(test)
the_ripples_of_a_pool_stay_inside_its_shore :: proc(t:^testing.T) {
    w:World
    testing.expect(t,test_world(&w))
    defer world_destroy(&w)
    loop:=[]Path_Point{{position={-4,0,-4}},{position={4,0,-4}},{position={4,0,4}},{position={-4,0,4}}}
    pool:=fluid_create(&w,{shape=.Prism,density=1000,depth=2,waves={ripple_cell=0.25,ripple_damping=0.1}},loop)
    if f,_:=fluid_read(&w,pool);!testing.expect(t,f!=nil,"the pool is made") {return}
    world_step(&w,1.0/60)
    testing.expect(t,fluid_ripple_push(&w,pool,0,0,1,0.1),"the drop is pushed")
    _,index:=fluid_read(&w,pool)
    g:=&w.fluid_ripples[index]
    inside:f32
    for _ in 0..<240 {
        world_step(&w,1.0/60)
        for j in 0..<i32(RIPPLE_CELLS) {
            for i in 0..<i32(RIPPLE_CELLS) {
                x,z:=(f32(g.low.x+i)+0.5)*0.25,(f32(g.low.y+j)+0.5)*0.25
                h:=abs(g.now[ripple_slot(g.low.x+i,g.low.y+j)])
                if abs(x)>4.25 || abs(z)>4.25 {testing.expectf(t,h==0,"%v, %v past the shore holds %v",x,z,h)} else {inside=max(inside,h)}
            }
        }
    }
    testing.expectf(t,inside>1e-4,"the pool keeps waves: %v",inside)
    height,_,ok:=fluid_surface(&w,pool,0.6,0)
    testing.expect(t,ok && height!=0,"its surface feels them")
    testing.expect(t,!fluid_ripple_push(&w,pool,0,0,0,1) && !fluid_ripple_push(&w,pool,0,0,1,cmath.inf_f32(1)),"a push out of range is refused")
}

// The grid is state of the world: a world put back from a copy steps its ripples as it did.
@(test)
the_ripples_are_state_of_the_world :: proc(t:^testing.T) {
    w,kept:World
    testing.expect(t,test_world(&w))
    defer world_destroy(&w)
    defer world_destroy(&kept)
    sea:=rippled_sea(&w)
    floating(&w,{0.4,0.4,0.4},{0,1,0},500)
    for _ in 0..<30 {world_step(&w,1.0/60)}
    if !testing.expect(t,test_keep(&kept,&w)) {return}
    _,index:=fluid_read(&w,sea)
    for _ in 0..<30 {world_step(&w,1.0/60)}
    first:=w.fluid_ripples[index]
    testing.expect(t,test_restore(&w,&kept))
    for _ in 0..<30 {world_step(&w,1.0/60)}
    again:=w.fluid_ripples[index]
    testing.expect(t,first.now==again.now && first.before==again.before && first.low==again.low,"the same ripples again")
    any:bool
    for h in first.now {any||=h!=0}
    testing.expect(t,any,"the falling box made ripples")
}

// A box that falls in and bobs makes waves that a box floating still a few metres off feels: it moves, as it
// does not on water without ripples.
@(test)
a_body_that_bobs_makes_waves_another_feels :: proc(t:^testing.T) {
    moved :: proc(t:^testing.T,cell:f32) -> (most:f32) {
        w:World
        testing.expect(t,test_world(&w))
        defer world_destroy(&w)
        rippled_sea(&w,cell)
        floating(&w,{0.5,0.5,0.5},{0,1.2,0},500)
        still:=floating(&w,{0.2,0.2,0.2},{3,0,0},500)
        for _ in 0..<240 {
            world_step(&w,1.0/60)
            most=max(most,abs(body_linear_velocity(&w,still).y))
        }
        return
    }
    calm,rippled:=moved(t,0),moved(t,0.25)
    testing.expectf(t,rippled>2*calm && rippled>0.01,"the floating box moves %v m/s on the ripples, %v without",rippled,calm)
}

// A river carries its ripples: a drop pushed on one flowing at 1 m/s along +x drifts downstream with it, as
// one on still water does not.
@(test)
the_ripples_of_a_river_go_with_its_current :: proc(t:^testing.T) {
    drift :: proc(t:^testing.T,speed:f32) -> f32 {
        w:World
        testing.expect(t,test_world(&w))
        defer world_destroy(&w)
        path:=[]Path_Point{{position={-20,0,0},width=12,height=2,speed=speed},{position={20,0,0},width=12,height=2,speed=speed}}
        river:=fluid_create(&w,{shape=.Path,density=1000,waves={ripple_cell=0.25,ripple_damping=0.1}},path)
        if f,_:=fluid_read(&w,river);!testing.expect(t,f!=nil,"the river is made") {return 0}
        world_step(&w,1.0/60)
        testing.expect(t,fluid_ripple_push(&w,river,0,0,0.75,0.05),"the drop is pushed")
        _,index:=fluid_read(&w,river)
        g:=&w.fluid_ripples[index]
        for _ in 0..<120 {world_step(&w,1.0/60)}
        // The mean x of the energy of the waves.
        x,energy:f64
        for j in 0..<i32(RIPPLE_CELLS) {
            for i in 0..<i32(RIPPLE_CELLS) {
                h:=f64(g.now[ripple_slot(g.low.x+i,g.low.y+j)])
                energy+=h*h
                x+=h*h*(f64(g.low.x+i)+0.5)*0.25
            }
        }
        height,_,ok:=fluid_surface(&w,river,0.5,0)
        testing.expect(t,ok && height==height,"the surface of the river is finite")
        return f32(x/max(energy,1e-30))
    }
    still,flowing:=drift(t,0),drift(t,1)
    testing.expectf(t,abs(still)<0.2,"on still water the waves stay around the drop: %v m",still)
    testing.expectf(t,flowing>1.5 && flowing<2.5,"carried 2 s at 1 m/s: %v m",flowing)
}

// What runs the transforms of the ripples (Fluid_Waves.simd) for both operators: Float steps a world to
// the scalar's bits; Integer to its own, the same in another world and again after a restore, near the
// scalar's.
@(test)
every_kind_steps_the_ripples_as_it_should :: proc(t:^testing.T) {
    N::RIPPLE_CELLS
    run :: proc(t:^testing.T,operator:Ripple_Operator,kind:Wave_Simd) -> (heights:[N*N]f32,box:Vec3) {
        w:World
        testing.expect(t,test_world(&w))
        defer world_destroy(&w)
        sea:=fluid_create(&w,{shape=.Plane,density=1000,waves={ripple_cell=0.5,ripple_damping=0.3,ripple_operator=operator,simd=kind}})
        body:=floating(&w,{0.4,0.4,0.4},{0,1,0},500)
        for _ in 0..<60 {world_step(&w,1.0/60)}
        _,index:=fluid_read(&w,sea)
        g:=&w.fluid_ripples[index]
        for j in 0..<i32(N) {
            for i in 0..<i32(N) {heights[int(j)*N+int(i)]=g.now[ripple_slot(g.low.x+i,g.low.y+j)]}
        }
        b,_:=body_read(&w,body)
        return heights,b.position
    }
    for operator in Ripple_Operator {
        scalar,box:=run(t,operator,.Scalar)
        float,float_box:=run(t,operator,.Float)
        testing.expectf(t,scalar==float && box==float_box,"%v: Float steps to the scalar's bits",operator)
        integer,integer_box:=run(t,operator,.Integer)
        again,again_box:=run(t,operator,.Integer)
        testing.expectf(t,integer==again && integer_box==again_box,"%v: Integer steps to the same bits again",operator)
        err,ref:f64
        for h,i in scalar {d:=f64(integer[i]-h);err+=d*d;ref+=f64(h)*f64(h)}
        testing.expectf(t,ref>0 && err<0.01*ref,"%v: Integer near the scalar: %.2f%% of its energy off",operator,100*err/ref)
        testing.expectf(t,abs(integer_box.y-box.y)<0.01,"%v: the box at %v by Integer, %v by the scalar",operator,integer_box.y,box.y)
    }
}

// Integer is state of the world as the scalar is: put back from a copy, it steps the same ripples again.
@(test)
the_integer_ripples_are_state_of_the_world :: proc(t:^testing.T) {
    for operator in Ripple_Operator {
        w,kept:World
        testing.expect(t,test_world(&w))
        defer world_destroy(&w)
        defer world_destroy(&kept)
        sea:=fluid_create(&w,{shape=.Plane,density=1000,waves={ripple_cell=0.5,ripple_damping=0.3,ripple_operator=operator,simd=.Integer}})
        floating(&w,{0.4,0.4,0.4},{0,1,0},500)
        for _ in 0..<30 {world_step(&w,1.0/60)}
        if !testing.expect(t,test_keep(&kept,&w)) {return}
        _,index:=fluid_read(&w,sea)
        for _ in 0..<30 {world_step(&w,1.0/60)}
        first:=w.fluid_ripples[index]
        testing.expect(t,test_restore(&w,&kept))
        for _ in 0..<30 {world_step(&w,1.0/60)}
        again:=w.fluid_ripples[index]
        testing.expectf(t,first.now==again.now && first.before==again.before,"%v by Integer: the same ripples again",operator)
    }
}
