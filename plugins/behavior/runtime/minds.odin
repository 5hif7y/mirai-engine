package behavior

import "base:intrinsics"
import "base:runtime"
import "mirai:core"
import "mirai:std/ai"
import "mirai:std/base"
import mm "mirai:std/math"
import scene "mirai:engine/scene"
import "mirai:engine/volume"
import nav "plugins:navigation/runtime"

// The minds of a game and the agents that run them. A mind is an enum of
// actions, a procedure for each and a think procedure that proposes them
// (ai.mind_tick). A fixed server step calls minds_run with the action
// table and think procedure. It registers the mind by name on its first
// tick in a world and gives distant agents their tick. The registry is the same
// for every world; the state of each agent is plain data in its Mind_State and
// copies with the world, and each world keeps the rows of each mind
// (Mind_Rows), so that a mind visits only its own agents. A replay runs
// the same decisions. What an action plays (anim.play, anim.look) reaches
// the clients through the replicated state of the animation.

MIND_NAME :: 16
MIND_ACTION_NAME :: 24

Mind_Name :: [MIND_NAME]u8

Mind_Entry :: struct {
    name:Mind_Name,
    actions:typeid, // the enum of its actions, in the binary of the game
    names:[ai.MIND_ACTIONS][MIND_ACTION_NAME]u8, // of each value of the enum, for whoever cannot read the enum (the editor)
}

// The minds registered, by name, as many as the game declares: each one is
// added the first time it ticks. Shared: every library that runs minds
// registers its own.
@(storage,life="host",shared)
Minds :: struct {
    entries:[dynamic]Mind_Entry,
}

minds_free :: proc(minds:^Minds) {
    delete(minds.entries)
    minds^={}
}

@(component,shared,description="Decides with the mind registered by this name.")
Mind_Agent :: struct {
    mind:Mind_Name `mirai:"text"`,
}

MIND_ENTITIES :: 4

Mind_Entity :: struct {
    name:Mind_Name `mirai:"text"`,
    entity:core.Entity,
}

// Entity references stay visible to the scene schema, including reservation targets.
Mind_Frame_Entities :: struct {
    gen:u32,
    reserved_limit,reserved_priority:u8,
    reserved_used:bool,
    entities:[MIND_ENTITIES]Mind_Entity,
    reserved:core.Entity,
}

@(component,life="save",shared)
Mind_State :: struct {
    state:ai.Mind,
    owner:Mind_Name, // whose actions must exit before a different mind takes over
    main,step:Mind_Frame_Entities,
}

MIND_EXPLAIN_HISTORY :: 8

Mind_Decision :: struct {
    tick:u64,
    chosen:u16,
    interrupted:bool,
    score,threshold:f32,
    alternative:ai.Mind_Proposal, // strongest other proposal, zero score if none
}

@(storage,life="world_host",shared)
Mind_Explain :: struct {
    target:core.Entity,
    mind:Mind_Name,
    decision:ai.Mind_Decision_Explain,
    recent:[MIND_EXPLAIN_HISTORY]Mind_Decision,
    next,count:int,
}

mind_explain_watch :: proc "contextless" (explain:^Mind_Explain,e:core.Entity) {
    if explain!=nil && explain.target!=e {explain^={target=e}}
}

mind_explain_read :: proc "contextless" (
    explain:^Mind_Explain,e:core.Entity,
) -> (ai.Mind_Decision_Explain,bool) {
    if explain==nil || e==core.NONE || explain.target!=e || explain.count==0 {return {},false}
    return explain.decision,true
}

// Back zero is the most recent live decision of the watched agent.
mind_explain_recent :: proc "contextless" (
    x:^Mind_Explain,e:core.Entity,back:int,
) -> (Mind_Decision,bool) {
    if x==nil || e==core.NONE || x.target!=e || back<0 || back>=x.count {return {},false}
    return x.recent[(x.next+len(x.recent)-1-back)%len(x.recent)],true
}

@(private)
mind_explain_record :: proc "contextless" (x:^Mind_Explain,key:Mind_Name,m:^ai.Mind) {
    d:=&x.decision
    if last,ok:=mind_explain_recent(x,x.target,0);ok && (key!=x.mind || d.tick<=last.tick) {
        x.next,x.count=0,0
    }
    row:=Mind_Decision{tick=d.tick,chosen=d.chosen,threshold=d.threshold,interrupted=d.interrupted}
    if d.chosen!=ai.MIND_NONE {row.score=m.score}
    for p in m.proposals {
        if p.action!=d.chosen {row.alternative=p;break}
    }
    x.recent[x.next]=row
    x.next=(x.next+1)%len(x.recent)
    x.count=min(x.count+1,len(x.recent))
    x.mind=key
}

@(private)
frame_entities :: proc "contextless" (a:^ai.Act($A)) -> ^Mind_Frame_Entities {
    if a==nil || a.frame==nil || a.ctx==nil || a.state==nil || a.mind==nil {return nil}
    state:=(^Mind_State)(a.state)
    fe:=&state.main
    if a.frame==&a.mind.step {fe=&state.step} else if a.frame!=&a.mind.main {return nil}
    if fe.gen!=a.frame.gen {fe^={gen=a.frame.gen}}
    return fe
}

act_entity :: proc "contextless" (a:^ai.Act($A),name:string) -> core.Entity {
    key,ok:=name_make(name)
    if !ok {return core.NONE}
    if fe:=frame_entities(a);fe!=nil {
        for ref in fe.entities {if ref.name==key {return ref.entity}}
    }
    return core.NONE
}

// A missing target after remapping also frees its place.
act_entity_set :: proc "contextless" (a:^ai.Act($A),name:string,e:core.Entity) -> bool {
    key,ok:=name_make(name)
    if !ok {return false}
    fe:=frame_entities(a)
    if fe==nil {return false}
    free:^Mind_Entity
    for &ref in fe.entities {
        if ref.name==key {
            if e==core.NONE {ref={}} else {ref.entity=e}
            return true
        }
        if free==nil && ref.entity==core.NONE {free=&ref}
    }
    if e==core.NONE {return true}
    if free==nil {return false}
    free^={key,e}
    return true
}

@(private)
restore_reservation :: proc "contextless" (
    frame:^ai.Act_Frame,fe:^Mind_Frame_Entities,ctx:^ai.Mind_Context,
) {
    if fe.gen!=frame.gen || fe.reserved==core.NONE {frame.reserved={};return}
    frame.reserved.target=u64(fe.reserved)
    r,key:=ctx.reservations,frame.reserved
    if r==nil || ai.reserve_holds(r,key,ctx.holder,ctx.tick) {return}
    if !ai.reserve_take(r,key,ctx.holder,max(int(fe.reserved_limit),1),ctx.tick,
                        u64(max(ctx.lease,1)),fe.reserved_priority) {
        frame.reserved={}
    } else if fe.reserved_used {
        ai.reserve_use(r,key,ctx.holder)
    }
}

@(private)
store_entities :: proc "contextless" (
    frame:^ai.Act_Frame,fe:^Mind_Frame_Entities,ctx:^ai.Mind_Context,
) {
    if fe.gen!=frame.gen {fe^={gen=frame.gen}}
    fe.reserved=core.Entity(frame.reserved.target)
    fe.reserved_limit,fe.reserved_priority,fe.reserved_used,_=
        ai.reserve_details(ctx.reservations,frame.reserved,ctx.holder,ctx.tick)
}

MIND_KEEP :: f32(0.05) // the margin of the running action of an agent over the others

// The rows of the Mind_Agents of each mind that ticked in a world, on then
// off, in the order of the table: a row is of its owner while the owner
// still has to exit its action, else of its mind. They are grouped again when
// the rows move, when a mind ticks there the first time, and when an agent
// changed its mind: its old mind finds another name in its row, or a row of
// no mind found the name of one, at the first tick after. Shared: every
// library that runs minds keeps those of its own.
@(storage,life="world_host",shared)
Mind_Rows :: struct {
    names:[dynamic]Mind_Name,
    actions:[dynamic]typeid,    // each was registered with
    rows:[dynamic][dynamic]i32, // of each
    loose:[dynamic]i32,         // of no mind that ticked in the world
    shape:core.Shape,
    tick:u64,                   // the loose rows were last looked at
    first:u64,                  // the first tick a mind ticked in the world: every mind did by the next
    begun,stale:bool,
}

mind_rows_free :: proc(g:^Mind_Rows) {
    for &rows in g.rows {delete(rows)}
    delete(g.names)
    delete(g.actions)
    delete(g.rows)
    delete(g.loose)
    g^={}
}

// Agents to think at their next tick whatever their cadence: an event of the
// game for them (damage, an order). minds_wake also wakes those that noticed
// something (Perception_Events) and those navigation told about their path
// (Nav_Events).
@(storage,queue)
Mind_Wakes :: struct {
    using queue:core.Queue(core.Entity),
}

wake :: proc(wakes:^Mind_Wakes,e:core.Entity) {
    if wakes!=nil && e!=core.NONE {core.push(&wakes.queue,e)}
}

// The agents that think in this tick whatever their cadence, a bit by the
// index of their entity: minds_wake, its only writer, sets them before the
// minds tick and clears them at the next tick.
@(storage)
Mind_Woken :: struct {
    shapes:[2]core.Shape,
    bits:[dynamic]u64,
    any:bool,
}

// Gathers the wakes of the tick: those asked, what the perceivers noticed in
// this tick and what navigation told the agents in the tick before. It grows
// only with the entities.
@(step="fixed",stage="input",after="perception_update",server)
minds_wake :: proc(
    woken:^Mind_Woken,wakes:^Mind_Wakes,noticed:core.Ref(Perception_Events),paths:core.Ref(nav.Nav_Events),
    entities:core.Ref(core.Entities),problems:^core.Problems,
    agents:^core.Table(Mind_Agent,.Read),states:^core.Table(Mind_State),
) {
    if core.reshaped(agents,&woken.shapes[0]) | core.reshaped(states,&woken.shapes[1]) {
        mind_states_sync(agents,states,problems)
    }
    if woken.any {
        for &word in woken.bits {word=0}
        woken.any=false
    }
    if entities.ptr!=nil {
        if words:=(len(entities.generation)+63)/64;len(woken.bits)<words && resize(&woken.bits,words)!=nil {
            core.report(problems,core.NONE,"behavior.memory","No memory to wake the minds; free memory")
        }
    }
    for e in core.take(&wakes.queue) {mind_wake(woken,e)}
    if noticed.ptr!=nil {
        for event in noticed.items {if event.kind==.Noticed {mind_wake(woken,event.perceiver)}}
    }
    if paths.ptr!=nil {
        for event in paths.items {mind_wake(woken,event.entity)}
    }
}

@(private)
mind_states_sync :: proc(
    agents:^core.Table(Mind_Agent,$Access),states:^core.Table(Mind_State),problems:^core.Problems,
) {
    staged:=len(states.added)!=0
    for e in agents.entities {
        if core.raw_row(core.raw(states),e)>=0 {continue}
        if staged && core.raw_added(core.raw(states),type_info_of(Mind_State),e)!=nil {continue}
        if !core.add(states,e,Mind_State{}) {
            core.report(problems,e,"behavior.memory","No memory for a mind state")
        }
    }
    for e in states.entities {
        if core.raw_row(core.raw(agents),e)<0 {core.remove(states,e)}
    }
}

@(private)
mind_wake :: proc "contextless" (woken:^Mind_Woken,e:core.Entity) {
    i:=core.entity_index(e)
    if e==core.NONE || i>>6>=len(woken.bits) {return}
    woken.bits[i>>6]|=1<<uint(i&63)
    woken.any=true
}

// Whether the agent thinks in this tick whatever its cadence.
mind_woken :: #force_inline proc "contextless" (woken:^Mind_Woken,e:core.Entity) -> bool {
    if woken==nil {return false}
    i:=core.entity_index(e)
    return i>>6<len(woken.bits) && woken.bits[i>>6]&(1<<uint(i&63))!=0
}

// Registers a mind under a name, or replaces the one there (a game that
// changed its code). False without memory.
mind_register :: proc(minds:^Minds,name:string,$A:typeid) -> bool {
    key,ok:=name_make(name)
    if !ok || minds==nil {return false}
    for &entry in minds.entries {
        if entry.name!=key {continue}
        if entry.actions!=A {entry_set(&entry,key,A,type_info_of(A))}
        return true
    }
    if _,err:=append(&minds.entries,Mind_Entry{});err!=nil {return false}
    entry_set(&minds.entries[len(minds.entries)-1],key,A,type_info_of(A))
    return true
}

// The names come from the type info of the binary that registers: the editor
// and the plugins are other binaries, which do not know the enums of a game.
@(private)
entry_set :: proc "contextless" (entry:^Mind_Entry,name:Mind_Name,actions:typeid,info:^runtime.Type_Info) {
    entry^={name=name,actions=actions}
    t:=info
    for t!=nil {
        named,ok:=t.variant.(^runtime.Type_Info_Named)
        if !ok {break}
        t=named.base
    }
    if t==nil {return}
    e,ok:=t.variant.(^runtime.Type_Info_Enum)
    if !ok {return}
    for value,i in e.values {
        if value>=0 && int(value)<ai.MIND_ACTIONS && i<len(e.names) {base.text_set(entry.names[value][:],e.names[i])}
    }
}

// The name of a value of the enum of a mind; empty when it has none.
mind_action_name :: proc(entry:^Mind_Entry,action:u16) -> string {
    if entry==nil || int(action)>=ai.MIND_ACTIONS {return ""}
    return base.text_get(entry.names[action][:])
}

// The mind registered under a name, or nil.
mind_of :: proc "contextless" (minds:^Minds,name:Mind_Name) -> ^Mind_Entry {
    if minds==nil {return nil}
    for &entry in minds.entries {
        if entry.name==name {return &entry}
    }
    return nil
}

mind_name :: proc "contextless" (name:string) -> Mind_Name {
    key,_:=name_make(name)
    return key
}

// What every mind reads and asks for: its agents, how they walk,
// the smart objects and the claims. Place it first in a step's params so
// both the helpers and the game's callbacks can read ai.Mind_Context.user.
@(params)
Mind_World :: struct {
    minds:^Minds,
    agents:^core.Table(Mind_Agent),
    mind_states:^core.Table(Mind_State),
    explain:^Mind_Explain,
    rows:^Mind_Rows,
    requests:^nav.Nav_Requests,
    paths:^core.Table(nav.Nav_Path,.Read),
    fars:^core.Table(nav.Nav_Far,.Read),
    objects:^core.Table(Smart_Object,.Read),
    smart_index:core.Ref(Smart_Index),
    states:^core.Table(Smart_State,.Read),
    worlds:^core.Table(core.World_Transform,.Read),
    patrols:^core.Table(Patrol),
    splines:^core.Table(volume.Spline,.Read),
    claims:^Claims,
    woken:core.Ref(Mind_Woken),
    sources:core.Ref(scene.Simulation_Sources),
    settings:core.Ref(Behavior_Settings),
    problems:^core.Problems,
    time:core.Time,
}

// Callbacks receive the same parameter group as the step. Helpers read its first field.
minds_run :: proc(w:$W,name:string,acts:^[$A]$P,think:$T) {
    params:=w
    when (P==proc(a:^ai.Act(A)) -> ai.Status) {
        #assert(T==proc(t:^ai.Think(A)))
        #assert(offset_of(intrinsics.type_elem_type(W),world)==0)
        if w!=nil {minds_loop(w.world,params,name,acts,think,Mind_World)}
    } else {
        #assert(offset_of(W,world)==0)
        #assert(P==proc(w:^W,a:^ai.Act(A)) -> ai.Status)
        #assert(T==proc(w:^W,t:^ai.Think(A)))
        minds_loop(w.world,&params,name,acts,think,W)
    }
}

// Live row groups preserve table order. Replay scans that same order without changing host data.
@(private)
minds_loop :: proc(w:Mind_World,user:rawptr,name:string,acts:^[$A]$P,think:$T,$W:typeid) {
    key,valid:=name_make(name)
    if !valid {
        core.report(w.problems,core.NONE,"behavior.mind",
            "Choose a mind name of 1 to %d bytes",MIND_NAME-1)
        return
    }
    rows:[]i32
    grouped:=false
    if !w.time.resimulating {
        if x:=w.explain;x!=nil && x.count>0 &&
           (w.agents==nil || core.raw_row(core.raw(w.agents),x.target)<0) {
            x^={target=x.target}
        }
        slot,registered:=mind_slot(w,name,key,A,w.time.tick)
        if !registered {
            core.report(w.problems,core.NONE,"behavior.memory",
                "No memory to register the mind %q",name)
            return
        }
        if slot>=0 && w.agents!=nil && w.mind_states!=nil {
            if !mind_rows_group(w.rows,w.agents,w.mind_states,w.time.tick) {
                core.report(w.problems,core.NONE,"behavior.memory","No memory to group mind agents")
                return
            }
            rows,grouped=w.rows.rows[slot][:],true
        }
    }
    agents,states:=w.agents,w.mind_states
    if !w.time.playing || w.time.dt<=0 || agents==nil || states==nil || acts==nil || think==nil {
        return
    }
    // Direct callers and agents created since the wake step may still need their companion.
    if len(states.entities)+len(states.added)<len(agents.entities) {
        mind_states_sync(agents,states,w.problems)
    }
    total:=len(rows) if grouped else len(agents.entities)
    on:=core.count(agents)
    near:=w.settings.ptr.think_near if w.settings.ptr!=nil else 0
    slowest:=core.ticks_of(w.time,w.settings.ptr.think_slowest) if w.settings.ptr!=nil else 0
    far_tick:=w.fars!=nil && nav.nav_far_decide(w.time)
    for i in 0..<total {
        row:=int(rows[i]) if grouped else i
        far:=row>=on
        if far && !far_tick {break}
        e:=agents.entities[row]
        if far && !far_of(w.fars,e) {continue}
        owner:=mind_owner(states,e)
        turn:=mind_turn(core.ref(w.minds),core.ref(w.rows),agents.values[row].mind,
            owner,key,w.time.tick)
        if !w.time.resimulating && w.rows!=nil && turn!=.Run {w.rows.stale=true}
        if turn==.Skip {continue}
        state:=(^Mind_State)(core.raw_staged(core.raw(states),type_info_of(Mind_State),e))
        if state==nil {
            if !core.add(states,e,Mind_State{}) {
                core.report(w.problems,e,"behavior.memory","No memory for a mind state")
                continue
            }
            state=core.staged(states,e)
        }
        ctx:=ai.Mind_Context{
            tick=w.time.tick,dt=w.time.dt,keep=MIND_KEEP,lease=1,holder=u64(e),state=state,
        }
        ctx.user=user
        if w.claims!=nil {ctx.reservations=&w.claims.reservations}
        m:=&state.state
        if far {ctx.lease=u32(nav.NAV_FAR_PERIOD/max(w.time.dt,1e-6)+0.5)+1}
        restore_reservation(&m.main,&state.main,&ctx)
        restore_reservation(&m.step,&state.step,&ctx)
        if turn==.Stop {
            when W==Mind_World {ai.mind_stop(m,acts,&ctx)}
            else {ai.mind_stop_with(m,(^W)(ctx.user),acts,&ctx)}
        }
        if state.owner!=key || turn==.Stop {
            if !w.time.resimulating && w.explain!=nil && w.explain.target==e {
                w.explain^={target=e}
            }
            if state.owner!={} {ai.mind_clear(m,ctx.reservations,ctx.holder)}
            state^={}
            if turn==.Stop {continue}
            state.owner=key
        }
        decide:=far || mind_woken(w.woken.ptr,e)
        if !decide {
            period:=u64(1)
            if near>0 && w.worlds!=nil {
                if at,ok:=core.get(w.worlds,e);ok {
                    distance:=scene.sources_distance(w.sources.ptr,at.position,at.position)
                    period=ai.cadence_period(distance,near,slowest)
                }
            }
            decide=ai.cadence_due(w.time.tick,u64(core.entity_index(e)),period)
        }
        if !w.time.resimulating && w.explain!=nil && w.explain.target==e {
            ctx.explain=&w.explain.decision
            ctx.explain.written=false
        }
        when W==Mind_World {ai.mind_tick(m,acts,think,&ctx,decide)}
        else {ai.mind_tick_with(m,(^W)(ctx.user),acts,think,&ctx,decide)}
        store_entities(&m.main,&state.main,&ctx)
        store_entities(&m.step,&state.step,&ctx)
        if !w.time.resimulating && ctx.explain!=nil && ctx.explain.written {
            mind_explain_record(w.explain,key,m)
        }
    }
}

// The index of a mind in the Mind_Rows of the world, which registers it
// the first time it ticks there and again when its actions are of another
// binary; -1 without Mind_Rows, registering it every tick. False without
// memory.
@(private)
mind_slot :: proc(w:Mind_World,name:string,key:Mind_Name,$A:typeid,tick:u64) -> (int,bool) {
    g:=w.rows
    if g==nil {return -1,mind_register(w.minds,name,A)}
    if !g.begun {g.begun,g.first=true,tick}
    for i in 0..<len(g.names) {
        if g.names[i]!=key {continue}
        if g.actions[i]!=A {
            if !mind_register(w.minds,name,A) {return -1,false}
            g.actions[i]=A
        }
        return i,true
    }
    if !mind_register(w.minds,name,A) {return -1,false}
    if _,err:=append(&g.names,key);err!=nil {return -1,false}
    if _,err:=append(&g.actions,A);err!=nil {
        pop(&g.names)
        return -1,false
    }
    if _,err:=append(&g.rows,[dynamic]i32{});err!=nil {
        pop(&g.names)
        pop(&g.actions)
        return -1,false
    }
    g.stale=true
    return len(g.names)-1,true
}

@(private)
Mind_Turn :: enum u8 {
    Skip, // not of this mind, or of a new one that waits for its old one to exit
    Run,
    Stop, // the agent changed its mind: this one, its owner, exits what it runs
}

// What the mind `key` does with an agent in this tick. A state owned by a
// mind that does not tick in the world (once every mind ticked there) is
// forgotten by the new one, which cannot run its Exit. Without Mind_Rows a
// mind waits for any registered owner. A row in the group of another mind
// groups them again.
@(private)
mind_turn :: proc "contextless" (
    minds:core.Ref(Minds),rows:core.Ref(Mind_Rows),name,owner,key:Mind_Name,tick:u64,
) -> Mind_Turn {
    if name==key && (owner==key || owner=={}) {return .Run}
    if owner==key {return .Stop}
    if name==key {
        waits:=mind_of(minds.ptr,owner)!=nil
        if g:=rows.ptr;g!=nil && g.begun {waits=mind_rows_index(g,owner)>=0 || g.first==tick}
        if !waits {return .Run}
    }
    return .Skip
}

@(private)
mind_owner :: proc "contextless" (states:^core.Table(Mind_State),e:core.Entity) -> Mind_Name {
    if row:=core.raw_row(core.raw(states),e);row>=0 {return states.values[row].owner}
    if v:=core.raw_added(core.raw(states),type_info_of(Mind_State),e);v!=nil {
        return (^Mind_State)(v).owner
    }
    return {}
}

// Groups the rows by mind again when they moved or went stale. False without memory.
@(private)
mind_rows_group :: proc(
    g:^Mind_Rows,agents:^core.Table(Mind_Agent),states:^core.Table(Mind_State),tick:u64,
) -> bool {
    moved:=core.reshaped(agents,&g.shape)
    if g.tick!=tick {
        g.tick=tick
        for row in g.loose {
            if int(row)<len(agents.entities) && mind_row_group(g,agents,states,int(row))>=0 {
                g.stale=true
                break
            }
        }
    }
    if !moved && !g.stale {return true}
    g.stale=true
    for &rows in g.rows {clear(&rows)}
    clear(&g.loose)
    for row in 0..<len(agents.entities) {
        i:=mind_row_group(g,agents,states,row)
        if _,err:=append(&g.loose if i<0 else &g.rows[i],i32(row));err!=nil {return false}
    }
    g.stale=false
    return true
}

// The mind a row is grouped with: its owner while that ticks in the world and
// has to exit its action, else its mind.
@(private)
mind_row_group :: proc "contextless" (
    g:^Mind_Rows,agents:^core.Table(Mind_Agent),states:^core.Table(Mind_State),row:int,
) -> int {
    name:=agents.values[row].mind
    owner:=mind_owner(states,agents.entities[row])
    if owner!={} && owner!=name {
        if i:=mind_rows_index(g,owner);i>=0 {return i}
    }
    return mind_rows_index(g,name)
}

@(private)
mind_rows_index :: proc "contextless" (g:^Mind_Rows,name:Mind_Name) -> int {
    for i in 0..<len(g.names) {
        if g.names[i]==name {return i}
    }
    return -1
}

// Reports the agents of a name no mind of the game declares.
@(step="fixed",stage="apply",server)
minds_unknown :: proc(minds:core.Ref(Minds),agents:^core.Table(Mind_Agent,.Read),time:core.Time,problems:^core.Problems) {
    if !time.playing {return}
    for row in 0..<core.count(agents) {
        name:=agents.values[row].mind
        if mind_of(minds.ptr,name)!=nil {continue}
        text:=base.text_get(name[:])
        core.report(problems,core.entity_at(agents,row),"behavior.mind",
            "No mind registered as %q. Call behavior.minds_run in a fixed server step "+
            "or correct Mind_Agent.mind",text)
    }
}

// The agent a procedure of a mind runs for: of its ai.Act or its ai.Think.
agent :: #force_inline proc "contextless" (a:^$T) -> core.Entity {return core.Entity(a.holder)}

@(private)
world_of :: #force_inline proc "contextless" (a:^$T) -> ^Mind_World {return (^Mind_World)(a.user)}

// The Nav_Path of the agent of an action or a think procedure: on, or off
// while it is far.
agent_path :: proc(a:^$T) -> (nav.Nav_Path,bool) {
    w,e:=world_of(a),agent(a)
    return read_row(w.paths,e,far_of(w.fars,e))
}

behavior_row :: proc "contextless" (table:^core.Table($T,$A),e:core.Entity,include_off:bool) -> int {
    if table==nil {return -1}
    if include_off {return core.raw_row(core.raw(table),e)}
    return core.row_of(table,e)
}

@(private)
read_row :: proc "contextless" (table:^core.Table($T,$A),e:core.Entity,include_off:bool) -> (T,bool) {
    if row:=behavior_row(table,e,include_off);row>=0 {return table.values[row],true}
    return {},false
}

// Walks the agent to `goal`: Success when it arrives, Failure when
// navigation cannot take it there; it stops the agent when the action is
// interrupted.
move_act :: proc(a:^ai.Act($A),goal:[3]f32) -> ai.Status {
    w,e:=world_of(a),agent(a)
    switch a.phase {
    case .Enter:
        nav.nav_move_to(w.requests,e,goal)
        return .Running
    case .Update:
        return path_status(a)
    case .Exit:
        if a.cause==.Aborted {nav.nav_stop(w.requests,e)}
    }
    return .Success
}

// Walks the agent to a point at random that it can reach within `radius` m, as move_act.
wander_act :: proc(a:^ai.Act($A),radius:f32) -> ai.Status {
    if a.phase!=.Enter {return move_act(a,{})}
    nav.nav_wander(world_of(a).requests,agent(a),radius)
    return .Running
}

// Follows `target`, keeping `distance`, and follows the new one when the
// target changes: Running while it follows, Failure without a target or when
// navigation cannot; it stops the agent on Exit.
chase_act :: proc(a:^ai.Act($A),target:core.Entity,distance:f32) -> ai.Status {
    w,e:=world_of(a),agent(a)
    if a.phase==.Exit {
        nav.nav_stop(w.requests,e)
        return .Success
    }
    if target==core.NONE {return .Failure}
    p,ok:=agent_path(a)
    if a.phase==.Enter || target!=act_entity(a,"target") || !ok || p.state==.Idle || p.target!=target {
        if !act_entity_set(a,"target",target) {return .Failure}
        nav.nav_follow(w.requests,e,target,distance)
        return .Running
    }
    return .Failure if p.state==.Failed else .Running
}

// Running while the agent walks or waits for its path, Success once there
// (Failure when it could only get near), Failure when navigation failed.
path_status :: proc(a:^$T) -> ai.Status {
    p,ok:=agent_path(a)
    if !ok {return .Running}
    #partial switch p.state {
    case .Arrived: return .Failure if p.partial else .Success
    case .Failed,.Idle,.Arrived_Partial: return .Failure
    }
    return .Running
}

// A name for a mind: false when it is empty or longer than a Mind_Name holds.
name_make :: proc "contextless" (text:string) -> (name:Mind_Name,ok:bool) {
    if len(text)==0 || len(text)>=MIND_NAME {return}
    if !base.text_set(name[:],text) {return {},false}
    return name,true
}
