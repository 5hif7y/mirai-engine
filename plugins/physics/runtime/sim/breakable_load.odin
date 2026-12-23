package mirai_physics

import "core:math"
import "core:slice"

// What holds an anchored breakable up. Its bonds take the weight of its pieces to the anchors as wires share
// a current, each by its area, so the closed shapes, an arch or four walls under a roof, share it too. A bond
// feels what it carries more the farther aside of it that weight stands, against its own size. The sum is
// taken once of the breakable whole, the first time it weighs, and again only after a break: a bond holds
// LOAD_MARGIN times what it carried whole, so what stands whole never falls by itself, whatever its shape.
// Weight is in m3 of pieces, which share one density: only its ratios count.

@(private) LOAD_MARGIN :: f32(6)
@(private) LOAD_BONDS :: 4096        // bonds a step goes through at most to run collapses, or those of one breakable
@(private) LOAD_WAVE_TICKS :: 4      // between two waves of a collapse, so that it is seen to run
@(private) LOAD_FLOOR :: f32(8)      // times the lighter of its two pieces a bond is taken to carry whole at least
@(private) LOAD_PRECISION :: 1e-6    // of the square of what the solution is off by: 0.1%
@(private) LOAD_ROUNDS :: 256        // of the solution at most; the whole and what is left stop at the same

@(private)
Load_Node :: struct {
    potential,residual,step,image,area:f64,
    weight:f64,       // m3 that rest on the piece, itself included
    moment:[3]f64,    // of that weight, in the frame of the breakable
    held:bool,        // bonds take it to an anchor
}

@(private)
Load_Wire :: struct {a,b:i32,area:f64}

// Goes through what each bond between the pieces an anchor holds carries. whole: keeps it in the bond as what
// it is made for. Else breaks those that carry more than margin times that; returns how many, and the
// middle of them in the frame of the breakable. Nothing in one without anchors, or that does not weigh.
@(private)
loads_carry :: proc(w:^World,index:i32,whole:bool,margin:=LOAD_MARGIN) -> (broken:int,middle:Vec3) #no_bounds_check {
    d:=&w.breakables[index]
    s:=&w.breaking
    down:=d.gravity_scale*body_gravity(w,d.body)
    if down=={} || d.flags&{.Collapses,.Anchored}!={.Collapses,.Anchored} {return}
    if whole {d.flags+={.Loaded}}
    down=normalize(q_rotate(conj(body_transform(w,d.body).q),down))
    links_build(w,d)
    other :: #force_inline proc "contextless" (c:^Bond,slot:i32) -> i32 {return c.b if c.a==slot else c.a}
    held,count:=s.source,0
    for slot:=d.piece_list;slot>=0;slot=w.pieces[slot].next {
        s.loads[slot]={}
        if .Anchor not_in w.pieces[slot].flags || shape_body(w,w.pieces[slot].shape)!=d.body {continue}
        s.loads[slot].held=true
        held[count]=slot
        count+=1
    }
    anchors:=count
    for at:=0;at<count;at+=1 {
        for link in piece_links(s,held[at]) {
            to:=other(&w.bonds[link],held[at])
            if s.loads[to].held {continue}
            s.loads[to].held=true
            held[count]=to
            count+=1
        }
    }
    // The potentials that push the weight of every piece to the anchors, at zero: conjugate gradients.
    free:=held[anchors:count]
    error:f64
    for slot in free {
        n:=&s.loads[slot]
        for link in piece_links(s,slot) {n.area+=f64(w.bonds[link].area)}
        n.weight=f64(w.pieces[slot].volume)
        center:=w.pieces[slot].center
        n.moment=n.weight*[3]f64{f64(center.x),f64(center.y),f64(center.z)}
        n.residual=n.weight
        n.step=n.residual/n.area
        error+=n.residual*n.step
    }
    // A round goes through them several times, and the bonds of a broken breakable are mostly broken.
    wires:=s.wires[:0]
    for slot:=d.bond_list;slot>=0;slot=w.bonds[slot].next {
        c:=&w.bonds[slot]
        if .Broken in c.flags || !s.loads[c.a].held {continue}
        wires=s.wires[:len(wires)+1]
        wires[len(wires)-1]={c.a,c.b,f64(c.area)}
    }
    for target,rounds:=error*LOAD_PRECISION,0;error>target && rounds<LOAD_ROUNDS;rounds+=1 {
        for slot in free {s.loads[slot].image=s.loads[slot].area*s.loads[slot].step}
        for wire in wires {
            a,b:=&s.loads[wire.a],&s.loads[wire.b]
            a.image-=wire.area*b.step
            b.image-=wire.area*a.step
        }
        along:f64
        for slot in free {along+=s.loads[slot].step*s.loads[slot].image}
        if !(along>0) {break}
        length:=error/along
        next:f64
        for slot in free {
            n:=&s.loads[slot]
            n.potential+=length*n.step
            n.residual-=length*n.image
            next+=n.residual*n.residual/n.area
        }
        for slot in free {
            n:=&s.loads[slot]
            n.step=n.residual/n.area+next/error*n.step
        }
        error=next
    }
    // From the piece farthest from the anchors on, each hands what rests on it to the lower ones.
    slice.sort_by_with_data(free,proc(a,b:i32,data:rawptr) -> bool {
        loads:=([^]Load_Node)(data)
        return loads[a].potential>loads[b].potential || loads[a].potential==loads[b].potential && a<b
    },raw_data(s.loads))
    for slot in free {
        n:=&s.loads[slot]
        at:=n.moment/n.weight
        for link in piece_links(s,slot) {
            c:=&w.bonds[link]
            to:=&s.loads[other(c,slot)]
            flow:=f64(c.area)*(n.potential-to.potential)
            if !(flow>0) {continue}
            to.weight+=flow
            to.moment+=at*flow
            aside:=length(cross(Vec3{f32(at.x),f32(at.y),f32(at.z)}-c.center,down))
            carried:=f32(flow)*(1+aside/math.sqrt(c.area))
            if whole {
                c.load=max(c.load,carried)
            } else if carried>margin*c.load {
                c.flags+={.Broken}
                broken+=1
                middle+=c.center
            }
        }
    }
    if broken>0 {middle/=f32(broken)}
    return
}

// The loads of a breakable that weighs and was not asked yet: before anything of it breaks.
@(private)
loads_take :: proc(w:^World,index:i32) {
    if d:=&w.breakables[index];d.generation&1!=0 && .Collapses in d.flags && .Loaded not_in d.flags {
        loads_carry(w,index,true)
        if .Loaded in d.flags {breakable_stamp(w,index)}
    }
}

// Something broke: what is left is asked whether it holds its weight, a few ticks later.
@(private)
load_ask :: proc(w:^World,d:^Breakable) {
    if d.flags>={.Collapses,.Anchored} {d.load_tick=u32(w.breaking.tick)+LOAD_WAVE_TICKS}
}

// One wave of a collapse: breaks the bonds that carry too much, and the next finds the load they left.
@(private)
break_load :: proc(w:^World,index:i32,event:^Break_Event) -> bool {
    broken,middle:=loads_carry(w,index,false)
    if broken==0 {return false}
    d:=&w.breakables[index]
    event.point=xf_point(body_transform(w,d.body),middle)
    d.version+=1
    event.batch=d.version
    breakable_regroup(w,index,nil)
    return true
}

// Runs the waves that are due, the one that waited longest first, up to so many bonds: those left stay due.
@(private)
loads_update :: proc(w:^World,most:=LOAD_BONDS) {
    s:=&w.breaking
    due:=s.batch_first
    count:=0
    for &d,index in w.breakables[:w.breakable_high] {
        if d.load_tick==0 || u32(s.tick)<d.load_tick || d.flags&{.Passive,.Held}!={} {continue}
        due[count]=i32(index)
        count+=1
    }
    slice.sort_by_with_data(due[:count],proc(a,b:i32,breakables:rawptr) -> bool {
        bs:=([^]Breakable)(breakables)
        return bs[a].load_tick<bs[b].load_tick || bs[a].load_tick==bs[b].load_tick && a<b
    },raw_data(w.breakables))
    bonds:=0
    for index,at in due[:count] {
        d:=&w.breakables[index]
        bonds+=int(d.bond_count)
        if at>0 && bonds>most {break}
        breakable_stamp(w,index)
        d.load_tick=0
        event:=Break_Event{breakable=breakable_handle(w,index),tick=u32(s.tick),piece=-1,kind=.Load}
        if break_load(w,index,&event) {break_push(w,index,event)}
    }
}
