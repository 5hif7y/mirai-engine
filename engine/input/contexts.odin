package input

import "mirai:core"

// Input contexts. Every action is in one context (the base one unless its
// default or Input_Settings name another), and a seat takes the actions of a
// context only while it is in it. Every seat is always in the base context;
// something (a menu, a vehicle) puts seats in others until its owner takes
// them out, and the one entered last is on top. A context on top takes from
// those under it the keys, buttons and axes its actions read; a modal one
// leaves them nothing. So a menu binds South to its own confirm while jump,
// bound to South too, waits under it. Requests apply before device sampling
// and again after game intent, before the consumers in apply.

CONTEXT_LAYERS :: 8          // contexts a seat is in at once, over the base one
CONTEXT_ENTRY_CAPACITY :: 32

// The contexts a seat is in, from the bottom up, over the base one.
Context_Stack :: struct {
    layers:[CONTEXT_LAYERS]Input_Context,
    count:u8,
    modal:u8, // bit i: layers[i] leaves nothing to the layers under it
}

Context_Entry :: struct {
    owner,seat:core.Entity, // seat none: every local seat
    input_context:Input_Context,
    modal:bool,
    order:u32,              // when it was entered: a later one is higher
    active:bool,
}

// The contexts something put seats in, until its owner takes them out.
@(storage)
Input_Contexts :: struct {
    entries:[CONTEXT_ENTRY_CAPACITY]Context_Entry,
    order:u32,
    changed:bool,
}

// One row on each owner in the save snapshot. A missing seat reference must
// not turn a context that was local to one seat into one for every player.
@(component,derived,save)
Saved_Input_Context :: struct {
    seat:core.Entity,
    input_context:Input_Context,
    modal,all_local,anonymous:bool,
    order:u32,
}

input_contexts_save_prepare :: proc(state:^Input_Contexts,world:core.World_Ref) -> bool {
    saved:=core.world_table_of(world,Saved_Input_Context)
    if saved==nil {return true}
    es:=core.world_entities(world)
    for entry in state.entries {
        if !entry.active || entry.seat!=core.NONE && !core.alive(es,entry.seat) {continue}
        owner:=entry.owner
        if owner==core.NONE {
            owner=core.create(es)
            if owner==core.NONE {return false}
        } else if !core.alive(es,owner) {continue}
        if !core.add(saved,owner,Saved_Input_Context{
            seat=entry.seat,input_context=entry.input_context,modal=entry.modal,
            all_local=entry.seat==core.NONE,anonymous=entry.owner==core.NONE,order=entry.order,
        }) {return false}
    }
    return true
}

@(step="fixed",stage="begin",before="input_contexts",requires="Saved_Input_Context")
input_contexts_restore :: proc(
    es:core.Commands,saved:^core.Table(Saved_Input_Context),seats:^core.Table(Seat,.Read),
    state:^Input_Contexts,problems:^core.Problems,
) {
    for value,row in saved.values[:core.count(saved)] {
        owner:=core.entity_at(saved,row)
        if value.anonymous {
            if !core.destroy(es,owner) {
                core.report(problems,owner,"input.context_restore","out of memory removing the saved input context")
                continue
            }
            owner=core.NONE
        } else {core.remove(saved,owner)}
        if !value.all_local && value.seat==core.NONE {continue}
        context_request_apply(es.entities,seats,state,{
            owner=owner,seat=value.seat,input_context=value.input_context,modal=value.modal,
        },problems,value.order)
    }
}

Context_Request :: struct {
    owner,seat:core.Entity,
    input_context:Input_Context,
    modal:bool,
    leave:bool,
}

@(storage,queue)
Context_Requests :: struct {
    using queue:core.Queue(Context_Request),
}

// Puts a seat (none: every local seat) in a context until owner leaves it.
// An owner has one context: entering another replaces it.
input_context_enter :: proc(r:^Context_Requests,owner,seat:core.Entity,input_context:Input_Context,modal:=false) {
    core.offer(&r.queue,Context_Request{owner=owner,seat=seat,input_context=input_context,modal=modal})
}
input_context_leave :: proc(r:^Context_Requests,owner:core.Entity) {
    core.offer(&r.queue,Context_Request{owner=owner,leave=true})
}

// Whether an owner has seats in a context now.
in_context :: proc "contextless" (state:^Input_Contexts,owner:core.Entity) -> bool {
    for entry in state.entries {
        if entry.active && entry.owner==owner {return true}
    }
    return false
}

// The contexts as they were asked, without what refers to what no longer
// exists, in the stack of each seat.
@(step="fixed",stage="begin")
input_contexts :: proc(es:core.Ref(core.Entities),seats:^core.Table(Seat,.Read),states:^Seat_States,state:^Input_Contexts,requests:^Context_Requests,problems:^core.Problems) {
    core.queue_serve(&requests.queue,CONTEXT_ENTRY_CAPACITY*2,problems,"input.contexts_requests",
        "context requests","the input request capacity")
    for request in core.take(&requests.queue) {context_request_apply(es.ptr,seats,state,request,problems)}
    for &entry in state.entries {
        if !entry.active {continue}
        if entry.seat!=core.NONE && !core.alive(es.ptr,entry.seat) || entry.owner!=core.NONE && !core.alive(es.ptr,entry.owner) {entry.active=false}
    }
    if core.touched(seats,&states.seen) {
        for i:=len(states.entries.entities)-1;i>=0;i-=1 {
            e:=states.entries.entities[i]
            if core.raw_find(core.raw(seats),type_info_of(Seat),e)==nil {
                core.entity_map_remove_at(&states.entries,i)
            }
        }
    }
    for &seat,row in seats.values[:core.count(seats)] {
        entity:=core.entity_at(seats,row)
        stack:=context_stack(state,entity,seat_local(seat))
        if source:=seat_runtime_edit(states,entity);source!=nil {source.contexts=stack}
    }
    state.changed=false
}

@(params)
Context_Changes :: struct {
    es:core.Ref(core.Entities),
    seats:^core.Table(Seat,.Read),
    states:^Seat_States,
    state:^Input_Contexts,
    requests:^Context_Requests,
    players:core.Ref(Seats),
    bindings:core.Ref(Input_Map),
    device:core.Ref(core.Input),
    time:core.Time,
    problems:^core.Problems,
}

@(step="fixed",stage="input",after="input_mounts",before="camera_drive")
input_mount_contexts :: proc(c:Context_Changes) {
    if c.state.changed {input_contexts_apply(c)}
}

@(step="fixed",stage="apply")
input_contexts_apply :: proc(c:Context_Changes) {
    if !c.state.changed && len(c.requests.items)==0 {return}
    input_contexts(c.es,c.seats,c.states,c.state,c.requests,c.problems)
    for seat,row in c.seats.values[:core.count(c.seats)] {
        if !seat_local(seat) {continue}
        s:=seat_runtime(core.ref(c.states),core.entity_at(c.seats,row))
        if s==nil || s.contexts==s.fed || s.received {continue}
        slot:=int(seat.slot)
        count:=c.players.local_count
        own:=slot<count?slot_input(c.device.ptr^,slot,count,c.players.focus):core.Input{}
        // Reuse the tick's edges and hold times for actions that stayed active.
        previous:=s.actions
        seat_feed(s,&own,c.bindings.ptr,false,c.time.dt)
        for &now,i in s.actions.states[:s.actions.count] {
            was:=action(&previous,Action(i))
            if now.down==was.down && (now.down || !was.pressed || now.pressed) {
                was.value,was.vector=now.value,now.vector
                now=was
            } else if !now.down {now={}}
        }
    }
}

@(private)
context_request_apply :: proc(es:^core.Entities,seats:^core.Table(Seat,.Read),state:^Input_Contexts,r:Context_Request,problems:^core.Problems,order:=u32(0)) {
    own:^Context_Entry
    for &entry in state.entries {
        if entry.active && entry.owner==r.owner {own=&entry;break}
    }
    if r.leave {
        if own!=nil {own.active=false;state.changed=true}
        return
    }
    switch {
    case int(r.input_context)>=CONTEXT_CAPACITY:
        core.report(problems,r.owner,"input.context_value","a seat was asked to enter the input context of value %d; contexts take values below %d: declare it as a free one",r.input_context,CONTEXT_CAPACITY)
        return
    case r.input_context==CONTEXT_BASE || r.input_context==CONTEXT_ALWAYS:
        core.report(problems,r.owner,"input.context_base","a seat was asked to enter the %s input context, which every seat is always in; enter a context of the actions to take, or leave the one entered",r.input_context==CONTEXT_BASE?"base":"always")
        return
    case r.seat!=core.NONE && !(core.alive(es,r.seat) && (seats==nil || core.has(seats,r.seat))):
        core.report(problems,r.owner,"input.context_seat","entity 0x%016x was asked to enter an input context and is not a live Seat; ask with the seat of a player (local_seat), or none for every local seat",u64(r.seat))
        return
    }
    if own!=nil && own.seat==r.seat && own.input_context==r.input_context && own.modal==r.modal {return}
    deep:=0
    free:=own
    for &entry in state.entries {
        if !entry.active {
            if free==nil {free=&entry}
            continue
        }
        if &entry!=own && (entry.seat==r.seat || entry.seat==core.NONE || r.seat==core.NONE) {deep+=1}
    }
    if free==nil || deep>=CONTEXT_LAYERS {
        core.report(problems,r.owner,"input.contexts_full","an input context was refused: its seats are in %d contexts already, as many as fit (or %d are entered); leave the ones no longer needed with input_context_leave",CONTEXT_LAYERS,CONTEXT_ENTRY_CAPACITY)
        return
    }
    entered:=order if order!=0 else state.order+1
    state.order=max(state.order,entered)
    state.changed=true
    free^={owner=r.owner,seat=r.seat,input_context=r.input_context,modal=r.modal,order=entered,active=true}
}

// The contexts of a seat, the one entered last on top.
@(private)
context_stack :: proc "contextless" (state:^Input_Contexts,seat:core.Entity,local:bool) -> (stack:Context_Stack) {
    sorted:[CONTEXT_LAYERS]^Context_Entry
    count:=0
    for &entry in state.entries {
        if !entry.active || !(entry.seat==seat || entry.seat==core.NONE && local) || count>=CONTEXT_LAYERS {continue}
        at:=count
        for at>0 && sorted[at-1].order>entry.order {
            sorted[at]=sorted[at-1]
            at-=1
        }
        sorted[at]=&entry
        count+=1
    }
    for entry,i in sorted[:count] {
        stack.layers[i]=entry.input_context
        if entry.modal {stack.modal|=1<<u8(i)}
    }
    stack.count=u8(count)
    return
}

@(private)
context_levels :: proc "contextless" (contexts:^Context_Stack) -> (layers:[CONTEXT_CAPACITY]u8,higher:[CONTEXT_CAPACITY]u16) {
    layers[CONTEXT_BASE],layers[CONTEXT_ALWAYS]=1,1
    if contexts==nil || contexts.count==0 {return}
    floor:=u8(1)
    for c,i in contexts.layers[:min(int(contexts.count),CONTEXT_LAYERS)] {
        if int(c)>=CONTEXT_CAPACITY {continue}
        layers[c]=u8(i+2)
        if contexts.modal&(1<<u8(i))!=0 {floor=u8(i+2)}
    }
    for &level,c in layers {
        if c==int(CONTEXT_ALWAYS) {level=1}
        else if level<floor {level=0}
    }
    at_level:[CONTEXT_LAYERS+2]u16
    for level,c in layers {
        if level>0 {at_level[level]|=u16(1)<<u8(c)}
    }
    for i:=len(at_level)-2;i>=1;i-=1 {at_level[i]|=at_level[i+1]}
    for level,c in layers {
        if level>0 && int(level)+1<len(at_level) {higher[c]=at_level[level+1]}
    }
    return
}
