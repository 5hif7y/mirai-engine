package ai

import "base:intrinsics"
import "mirai:std/base"
import math "mirai:std/math"

// How an agent decides. Every tick a think procedure of the game proposes the
// actions it can take now with their scores, and the highest wins; the
// running one gets a margin (`keep`) and can commit to a score until it exits,
// so near scores do not oscillate and a reaction scored higher interrupts it.
// An action not proposed and not committed is interrupted. An action is a
// procedure of the game for one value of its enum, called with Enter, Update
// and Exit; every Enter has one Exit with its cause, where it releases what it
// asked for, and the mind releases its reservation (an attack token, a smart
// object) itself. An action can run other actions of the same mind as steps,
// one after the other. The mind is plain data with the same layout for every
// enum: it is copied with the world, and behavior inspects and presents it.

MIND_WORDS :: #config(MIRAI_MIND_WORDS,4)      // memory of an action, zero on Enter
MIND_ACTIONS :: #config(MIRAI_MIND_ACTIONS,32) // values of the enum of actions: from 0 to below this
MIND_TRACE :: 4                                // exits a mind remembers
MIND_PROPOSALS :: 4                            // best proposals of its last decision it remembers
MIND_SEQUENCE :: 8
MIND_EXPLAIN_FACTORS :: 8
MIND_EXPLAIN_PROPOSALS :: 8
MIND_EXPLAIN_NAME :: 32
MIND_NONE :: u16(0xFFFF)

// At most the bits of `exited`; each value costs a Mind 8 bytes (`ended`).
#assert(MIND_ACTIONS>0 && MIND_ACTIONS<=32)

Status :: enum u8 {Running,Success,Failure}
Phase :: enum u8 {Enter,Update,Exit}
Exit_Cause :: enum u8 {Success,Failure,Aborted}

exit_cause :: #force_inline proc "contextless" (r:Status) -> Exit_Cause {return .Success if r==.Success else .Failure}

// What a frame holds of the Reservations: the target and which of its
// reservations (the game's id: 0 for an attack token).
Reservation_Key :: struct {target:u64,what:u16}

// What runs at one level: the action of the mind, or a step of it.
Act_Frame :: struct {
    action:u16,         // the action plus one; 0 when nothing runs
    stage:u16,          // the stage of the action, or the step it runs
    gen:u32,            // unique within the mind until the counter wraps; zero when idle
    entered,staged:u64, // the ticks the action and its stage started at
    reserved:Reservation_Key, // what it holds until it exits; target 0 for nothing
    memory:[MIND_WORDS]u64,
}

Mind_Exit :: struct {
    tick:u64, // it exited at
    action:u16,
    by:u16, // the action that interrupted it, MIND_NONE when none did
    cause:Exit_Cause,
    step:bool,
}

Mind_Proposal :: struct {action:u16,score:f32}

Mind_Sequence :: struct {
    steps:[MIND_SEQUENCE]u16,
    count,index:u8,
}

Mind_Factor :: struct {
    name:[MIND_EXPLAIN_NAME]u8,
    input,score:f32,
}

Mind_Proposal_Explain :: struct {
    action:u16,
    score:f32,
    factors:[MIND_EXPLAIN_FACTORS]Mind_Factor,
    count:u8,
}

Mind_Decision_Explain :: struct {
    tick:u64,
    chosen:u16,
    standing,keep_margin,commit,threshold:f32,
    interrupted,written:bool,
    proposals:[MIND_EXPLAIN_PROPOSALS]Mind_Proposal_Explain,
    count:u8,
}

Mind :: struct {
    main,step:Act_Frame,
    frame_gen:u32,
    sequence:Mind_Sequence,
    ended:[MIND_ACTIONS]u64, // the tick each action last exited at
    exited:u32,              // bit a: the action a has exited once
    commit:f32,              // the running action counts at least this until it exits; 0 for none
    score:f32,               // what it counted on the last tick
    ticks:u32,
    exits_seen:u32,
    exits:[MIND_TRACE]Mind_Exit,
    proposals:[MIND_PROPOSALS]Mind_Proposal, // of the last decision, best first; score 0 past the last
}

// The proposals of one decision: the game's think procedure calls `propose`
// for what it can do now. Only the best are kept, so it does not allocate.
Think :: struct($A:typeid) {
    using ctx:^Mind_Context,
    mind:^Mind,
    best:int,       // the best proposal but the running action and the excluded one, or -1
    score:f32,
    standing:f32,   // what the running action was proposed with
    running,excluded:int,
    top:[MIND_PROPOSALS]Mind_Proposal,
}

// Proposes an action with its score; a score of 0 or less does not propose it.
// The first of equal scores wins.
propose :: proc "contextless" (t:^Think($A),action:A,score:f32) {
    propose_factors(t,action,score)
}

factor :: proc "contextless" (name:string,input,score:f32) -> (f:Mind_Factor) {
    base.text_set(f.name[:],name)
    f.input,f.score=input,score
    return
}

propose_considerations :: proc "contextless" (
    t:^Think($A),action:A,weight:f32,names:[]string,considerations:[]Consideration,inputs:[]f32,
) -> f32 {
    score:=score_considerations(considerations,weight,inputs)
    if t!=nil && t.ctx!=nil && t.ctx.explain!=nil {
        factors:[MIND_EXPLAIN_FACTORS]Mind_Factor
        count:=min(len(considerations),len(factors))
        for c,i in considerations[:count] {
            name:=names[i] if i<len(names) else ""
            input:=inputs[c.input] if int(c.input)<len(inputs) else 0
            factors[i]=factor(name,input,consideration_score(c,inputs))
        }
        propose_factors(t,action,score,..factors[:count])
    } else {
        propose(t,action,score)
    }
    return score
}

propose_factors :: proc "contextless" (t:^Think($A),action:A,score:f32,factors:..Mind_Factor) {
    a:=int(action)
    if t==nil {return}
    x:^Mind_Decision_Explain
    if t.ctx!=nil {x=t.explain}
    if !(score>0 || score==0 && x!=nil && len(factors)>0) || score>max(f32) || !mind_valid(A,a) {return}
    if x!=nil {
        index:=int(x.count)
        if index<len(x.proposals) {
            x.count+=1
        } else {
            lowest:=0
            for &p,i in x.proposals {
                if p.score<=x.proposals[lowest].score {lowest=i}
            }
            if score>x.proposals[lowest].score {index=lowest}
        }
        if index<len(x.proposals) {
            p:=&x.proposals[index]
            p.action,p.score=u16(a),score
            p.count=u8(copy(p.factors[:],factors))
        }
    }
    if score==0 {return}
    if a==t.running {
        if score>t.standing {t.standing=score}
    } else if a!=t.excluded && score>t.score {
        t.best,t.score=a,score
    }
    // Into the trace, best first.
    for k in 0..<MIND_PROPOSALS {
        if score>t.top[k].score {
            for j:=MIND_PROPOSALS-1;j>k;j-=1 {t.top[j]=t.top[j-1]}
            t.top[k]={u16(a),score}
            break
        }
    }
}

// What the game hands a tick.
Mind_Context :: struct {
    user:rawptr,
    state:rawptr, // optional companion state of the caller
    explain:^Mind_Decision_Explain,
    tick:u64,     // the tick: the mind counts its waits and the leases of reservations in ticks
    dt:f32,       // seconds of a tick
    keep:f32,     // the margin of the running action over the others
    holder:u64,   // the agent, as the holder of reservations
    reservations:^Reservations,
    lease:u32,    // ticks a reservation lasts after its holder last ran; 0 is 1
}

// The dispatch table only lives on the stack, shared by an action and its steps.
Action_Set :: struct($A:typeid) {
    table:rawptr,
    invoke:proc(a:^Act(A)) -> Status,
}

// One call of an action.
Act :: struct($A:typeid) {
    using ctx:^Mind_Context,
    mind:^Mind,
    acts:Action_Set(A),
    frame:^Act_Frame,
    action:A,
    phase:Phase,
    cause:Exit_Cause, // on Exit
    memory:[]u64,
}

// Frame bytes have no schema. Check every member before reinterpreting them.
@(private)
memory_check :: proc "contextless" ($T:typeid,$variant:int) {
    #assert(T!=base.Entity,"Keep entity references in behavior.act_entity_set")
    when intrinsics.type_is_struct(T) {
        #assert(intrinsics.type_struct_field_count(T)<=32)
        when intrinsics.type_struct_field_count(T)>0 {
            memory_fields(expand_values(T{}),expand_values([32]bool{}))
        }
    } else when intrinsics.type_is_union(T) {
        when variant<intrinsics.type_union_variant_count(T) {
            memory_check(intrinsics.type_variant_type_of(T,variant),0)
            memory_check(T,variant+1)
        }
    } else when intrinsics.type_is_array(T) || intrinsics.type_is_enumerated_array(T) ||
                intrinsics.type_is_matrix(T) || intrinsics.type_is_simd_vector(T) {
        memory_check(intrinsics.type_elem_type(T),0)
    } else {
        #assert(intrinsics.type_is_numeric(T) || intrinsics.type_is_boolean(T) ||
                intrinsics.type_is_enum(T) || intrinsics.type_is_bit_set(T))
    }
}

// Odin exposes struct field types by name only. Expand the fields positionally,
// padding unused parameters with bool for up to one field per frame byte.
@(private)
memory_fields :: proc "contextless" (
    _:$F0,_:$F1,_:$F2,_:$F3,_:$F4,_:$F5,_:$F6,_:$F7,
    _:$F8,_:$F9,_:$F10,_:$F11,_:$F12,_:$F13,_:$F14,_:$F15,
    _:$F16,_:$F17,_:$F18,_:$F19,_:$F20,_:$F21,_:$F22,_:$F23,
    _:$F24,_:$F25,_:$F26,_:$F27,_:$F28,_:$F29,_:$F30,_:$F31,
    _:..bool,
) {
    memory_check(F0,0);memory_check(F1,0);memory_check(F2,0);memory_check(F3,0)
    memory_check(F4,0);memory_check(F5,0);memory_check(F6,0);memory_check(F7,0)
    memory_check(F8,0);memory_check(F9,0);memory_check(F10,0);memory_check(F11,0)
    memory_check(F12,0);memory_check(F13,0);memory_check(F14,0);memory_check(F15,0)
    memory_check(F16,0);memory_check(F17,0);memory_check(F18,0);memory_check(F19,0)
    memory_check(F20,0);memory_check(F21,0);memory_check(F22,0);memory_check(F23,0)
    memory_check(F24,0);memory_check(F25,0);memory_check(F26,0);memory_check(F27,0)
    memory_check(F28,0);memory_check(F29,0);memory_check(F30,0);memory_check(F31,0)
}

act_memory :: proc "contextless" (a:^Act($A),$T:typeid) -> ^T {
    // Type-check the specialization without constructing any of its values at runtime.
    if false {memory_check(T,0)}
    #assert(size_of(T)<=MIND_WORDS*size_of(u64))
    #assert(align_of(T)<=align_of(u64))
    if a==nil || a.frame==nil {return nil}
    return (^T)(&a.frame.memory)
}

@(private)
action_set :: proc(acts:^[$A]$P,$U:typeid) -> Action_Set(A) {
    return {acts,proc(a:^Act(A)) -> Status {
        callback:=(^[A]P)(a.acts.table)[a.action]
        if callback==nil {return .Failure}
        when (P==proc(a:^Act(A)) -> Status) {
            return callback(a)
        } else {
            return callback((^U)(a.user),a)
        }
    }}
}

// Decides and runs one tick. `think` proposes; the running action keeps its
// place while nothing scores above what it counts (its proposal plus `keep`,
// or its commit), and is interrupted when something does or when it is neither
// proposed nor committed. An action that ends asks `think` again in the same
// tick, over what it changed, and the best enters; it can be itself unless it
// failed. Without `decide` it does not think while an action runs: the
// action runs its tick, and `think` is asked only when it ends, or never when
// nothing runs. Returns what runs after the tick.
mind_tick :: proc(m:^Mind,acts:^[$A]$P,think:proc(t:^Think(A)),ctx:^Mind_Context,decide:=true) -> (doing:A,running:bool) {
    #assert(P==proc(a:^Act(A)) -> Status)
    return mind_decide(m,action_set(acts,u8),think,ctx,decide,u8)
}

mind_tick_with :: proc(
    m:^Mind,user:^$U,acts:^[$A]$P,think:proc(u:^U,t:^Think(A)),
    ctx:^Mind_Context,decide:=true,
) -> (doing:A,running:bool) {
    if ctx==nil || user==nil {return}
    #assert(P==proc(u:^U,a:^Act(A)) -> Status)
    local:=ctx^
    local.user=user
    return mind_decide(m,action_set(acts,U),think,&local,decide,U)
}

@(private)
mind_proposals :: proc(t:^Think($A),think:$P,$U:typeid) {
    if t.explain!=nil {
        t.explain^={tick=t.tick,chosen=MIND_NONE,commit=t.mind.commit,written=true}
    }
    when (P==proc(t:^Think(A))) {think(t)} else {think((^U)(t.user),t)}
    t.mind.proposals=t.top
    if t.explain!=nil && t.best>=0 {t.explain.chosen=u16(t.best)}
}

@(private)
mind_decide :: proc(
    m:^Mind,acts:Action_Set($A),think:$P,ctx:^Mind_Context,decide:bool,$U:typeid,
) -> (doing:A,running:bool) {
    #assert(intrinsics.type_is_enum(A) && int(min(A))>=0 && int(max(A))<MIND_ACTIONS)
    if m==nil || acts.table==nil || think==nil || ctx==nil {return}
    m.ticks+=1
    if ctx.reservations!=nil {
        lease:=u64(max(ctx.lease,1))
        if m.main.reserved.target!=0 {reserve_renew(ctx.reservations,m.main.reserved,ctx.holder,ctx.tick,lease)}
        if m.step.reserved.target!=0 {reserve_renew(ctx.reservations,m.step.reserved,ctx.holder,ctx.tick,lease)}
    }
    current:=int(m.main.action)-1
    if current>=0 && !mind_valid(A,current) {current=-1;m.main={}}
    if m.step.action!=0 && (current<0 || !mind_valid(A,int(m.step.action)-1)) {m.step={}}
    if current<0 && !decide {return}
    t:=Think(A){ctx=ctx,mind=m,best=-1,running=current,excluded=-1}
    if decide {mind_proposals(&t,think,U)}
    if current>=0 {
        standing:f32
        margin:=ctx.keep if t.standing>0 && ctx.keep>0 && ctx.keep<=max(f32) else 0
        standing=t.standing+margin
        if m.commit>standing {standing=m.commit}
        keep:=!decide || standing>0 && !(t.score>standing)
        if decide && ctx.explain!=nil {
            x:=ctx.explain
            x.standing,x.keep_margin,x.threshold=t.standing,margin,standing
            x.interrupted=!keep
            if keep {x.chosen=u16(current)}
        }
        if keep {
            if decide {m.score=standing}
            r:=act_call(m,acts,ctx,&m.main,.Update,.Success)
            if r==.Running {return A(current),true}
            mind_exit(m,acts,ctx,exit_cause(r),MIND_NONE)
            t=Think(A){ctx=ctx,mind=m,best=-1,running=-1,excluded=current if r==.Failure else -1}
            mind_proposals(&t,think,U)
        } else {
            mind_exit(m,acts,ctx,.Aborted,u16(t.best) if t.best>=0 else MIND_NONE)
        }
    }
    if t.best<0 {return}
    m.score=t.score
    if act_enter(m,acts,ctx,&m.main,t.best)==.Running {return A(t.best),true}
    return
}

// Exits what runs with Aborted, the step first.
mind_stop :: proc(m:^Mind,acts:^[$A]$P,ctx:^Mind_Context) {
    #assert(P==proc(a:^Act(A)) -> Status)
    if m==nil || acts==nil || ctx==nil || m.main.action==0 {return}
    mind_exit(m,action_set(acts,u8),ctx,.Aborted,MIND_NONE)
}

mind_stop_with :: proc(m:^Mind,user:^$U,acts:^[$A]$P,ctx:^Mind_Context) {
    if m==nil || user==nil || acts==nil || ctx==nil || m.main.action==0 {return}
    #assert(P==proc(u:^U,a:^Act(A)) -> Status)
    local:=ctx^
    local.user=user
    mind_exit(m,action_set(acts,U),&local,.Aborted,MIND_NONE)
}

// Forgets what runs and what the mind remembers without calling a procedure,
// releasing what its frames hold: for a mind whose state is of another enum,
// whose procedures cannot run its Exit.
mind_clear :: proc "contextless" (m:^Mind,reservations:^Reservations,holder:u64) {
    if m==nil {return}
    if reservations!=nil {
        if m.main.reserved.target!=0 {reserve_release(reservations,m.main.reserved,holder)}
        if m.step.reserved.target!=0 {reserve_release(reservations,m.step.reserved,holder)}
    }
    m^={}
}

// What runs: the action and the step it runs, MIND_NONE for none. The same
// for any enum: what behavior presents.
mind_running :: proc "contextless" (m:^Mind) -> (action,step:u16) {
    action,step=MIND_NONE,MIND_NONE
    if m.main.action!=0 && int(m.main.action)<=MIND_ACTIONS {action=m.main.action-1}
    if action!=MIND_NONE && m.step.action!=0 && int(m.step.action)<=MIND_ACTIONS {step=m.step.action-1}
    return
}

// What runs, as values of the enum.
mind_doing :: proc "contextless" (m:^Mind,$A:typeid) -> (action:A,step:A,running,stepping:bool) {
    main,inner:=mind_running(m)
    if main!=MIND_NONE && mind_valid(A,int(main)) {action,running=A(main),true}
    if running && inner!=MIND_NONE && mind_valid(A,int(inner)) {step,stepping=A(inner),true}
    return
}

// Seconds since the action last exited, at the tick `tick` of `dt` seconds, or +inf if it never ran.
mind_since :: proc "contextless" (m:^Mind,action:$A,tick:u64,dt:f32) -> f64 {
    a:=int(action)
    if !mind_valid(A,a) || m.exited&(1<<uint(a))==0 {return 0h7FF0000000000000}
    return seconds_since(tick,m.ended[a],dt)
}

// Whether `cooldown` seconds passed since the action last exited.
mind_ready :: proc "contextless" (m:^Mind,action:$A,tick:u64,dt:f32,cooldown:f64) -> bool {
    a:=int(action)
    if !mind_valid(A,a) || m.exited&(1<<uint(a))==0 {return true}
    return waited(tick,m.ended[a],dt,cooldown)
}

@(private)
seconds_since :: #force_inline proc "contextless" (tick,since:u64,dt:f32) -> f64 {
    return f64(tick-since)*f64(dt) if tick>since && dt>0 else 0
}

// Whether `seconds` passed from the tick `since` to `tick`: counted in ticks,
// so it lasts the same at any tick rate. Never while the clock does not advance.
@(private)
waited :: #force_inline proc "contextless" (tick,since:u64,dt:f32,seconds:f64) -> bool {
    return dt>0 && tick>=since && tick-since>=math.ticks_of(seconds,dt)
}

// The last exits, the latest first: back 0 is the latest.
mind_exit_trace :: proc "contextless" (m:^Mind,back:int) -> (exit:Mind_Exit,ok:bool) {
    seen:=int(min(m.exits_seen,MIND_TRACE))
    if back<0 || back>=seen {return}
    return m.exits[(int(m.exits_seen)-1-back)%MIND_TRACE],true
}

entering :: #force_inline proc "contextless" (a:^Act($A)) -> bool {return a.phase==.Enter}

// Seconds since the action (or the step) entered, and since its stage started.
elapsed :: #force_inline proc "contextless" (a:^Act($A)) -> f64 {return seconds_since(a.tick,a.frame.entered,a.dt)}
stage_elapsed :: #force_inline proc "contextless" (a:^Act($A)) -> f64 {return seconds_since(a.tick,a.frame.staged,a.dt)}

// Success once the action has run `seconds`.
after :: #force_inline proc "contextless" (a:^Act($A),seconds:f64) -> Status {
    return .Success if waited(a.tick,a.frame.entered,a.dt,seconds) else .Running
}

stage_after :: proc "contextless" (a:^Act($A),seconds:f64) -> Status {
    if a==nil || a.ctx==nil || a.frame==nil || !(seconds>=0 && seconds<=max(f64)) {return .Failure}
    return .Success if waited(a.tick,a.frame.staged,a.dt,seconds) else .Running
}

stage :: #force_inline proc "contextless" (a:^Act($A)) -> int {return int(a.frame.stage)}

// Goes to the next stage now; returns Running.
next_stage :: proc "contextless" (a:^Act($A)) -> Status {
    a.frame.stage+=1
    a.frame.staged=a.tick
    return .Running
}

// The action counts `score` until it exits, proposed or not: what scores
// less does not interrupt it.
commit :: proc "contextless" (a:^Act($A),score:f32) {
    if score>0 && score<=max(f32) {a.mind.commit=score} else {a.mind.commit=0}
}

// Runs the actions of `list` as steps, one after the other, the next in the
// same tick as the one before succeeds: Success after the last, Failure at the
// first that fails. A step cannot run steps. The list is the same on every
// tick; a different action at the current stage is interrupted for the new one.
steps :: proc(a:^Act($A),list:..A) -> Status {
    if !can_step(a) || len(list)>int(max(u16)) {return .Failure}
    for int(a.frame.stage)<len(list) {
        r:=run_step(a,int(list[a.frame.stage]))
        if r!=.Success {return r}
        next_stage(a)
    }
    return .Success
}

@(private)
can_step :: proc "contextless" (a:^Act($A)) -> bool {
    return a!=nil && a.ctx!=nil && a.mind!=nil && a.frame==&a.mind.main && a.phase!=.Exit
}

@(private)
run_step :: proc(a:^Act($A),action:int) -> Status {
    if !mind_valid(A,action) || a.acts.table==nil || a.acts.invoke==nil {return .Failure}
    m:=a.mind
    if m.step.action!=0 && int(m.step.action)-1!=action {step_exit(a,.Aborted)}
    if m.step.action==0 {return act_enter(m,a.acts,a.ctx,&m.step,action)}
    r:=act_call(m,a.acts,a.ctx,&m.step,.Update,.Success)
    if r!=.Running {step_exit(a,exit_cause(r))}
    return r
}

// A rejected replacement leaves the running step and the rest of the plan intact.
sequence_set :: proc(a:^Act($A),list:..A) -> bool {
    if !can_step(a) || len(list)>MIND_SEQUENCE {return false}
    for action in list {if !mind_valid(A,int(action)) {return false}}
    sequence_clear(a)
    for action,i in list {a.mind.sequence.steps[i]=u16(action)}
    a.mind.sequence.count=u8(len(list))
    return true
}

sequence_push :: proc "contextless" (a:^Act($A),action:A) -> bool {
    if !can_step(a) || !mind_valid(A,int(action)) {return false}
    s:=&a.mind.sequence
    if s.count>=MIND_SEQUENCE || s.index>s.count {return false}
    s.steps[s.count]=u16(action)
    s.count+=1
    return true
}

sequence_clear :: proc(a:^Act($A)) {
    if !can_step(a) {return}
    if a.mind.step.action!=0 {step_exit(a,.Aborted)}
    a.mind.sequence={}
}

sequence_index :: proc "contextless" (a:^Act($A)) -> int {
    return int(a.mind.sequence.index) if can_step(a) else 0
}

sequence_count :: proc "contextless" (a:^Act($A)) -> int {
    return int(a.mind.sequence.count) if can_step(a) else 0
}

sequence_run :: proc(a:^Act($A)) -> Status {
    if !can_step(a) {return .Failure}
    s:=&a.mind.sequence
    if s.count>MIND_SEQUENCE || s.index>s.count {return .Failure}
    for s.index<s.count {
        r:=run_step(a,int(s.steps[s.index]))
        if r!=.Success {return r}
        s.index+=1
    }
    return .Success
}

// Takes one of the `limit` attack tokens of `target` for the action (or step)
// that asks, which holds it until it exits: false when `limit` others hold one.
token_take :: proc(a:^Act($A),target:u64,limit:int) -> bool {return claim(a,target,0,limit)}

// Claims `what` of `target` (an offer of a smart object, the game's id) for
// the action (or step) that asks, one of `limit` holders at once, until it
// exits: false when `limit` others hold it and none can be displaced. A claim
// of a higher `priority` displaces the lowest one not in use (claim_use),
// whose holder then finds it no longer holds it. A frame holds one
// reservation: a new one releases the one it held.
claim :: proc(a:^Act($A),target:u64,what:u16,limit:int,priority:u8=0) -> bool {
    if a.reservations==nil || target==0 {return false}
    key:=Reservation_Key{target,what}
    lease:=u64(max(a.lease,1))
    if a.frame.reserved==key {return reserve_take(a.reservations,key,a.holder,limit,a.tick,lease,priority)}
    if !reserve_take(a.reservations,key,a.holder,limit,a.tick,lease,priority) {return false}
    if a.frame.reserved.target!=0 {reserve_release(a.reservations,a.frame.reserved,a.holder)}
    a.frame.reserved=key
    return true
}

// What the frame claimed is in use from now on: no claim displaces it until it is released.
claim_use :: proc "contextless" (a:^Act($A)) {
    if a.frame.reserved.target!=0 {reserve_use(a.reservations,a.frame.reserved,a.holder)}
}

// Whether the frame still holds what it claimed: false once a claim of a higher priority took it.
claim_held :: proc "contextless" (a:^Act($A)) -> bool {
    return reserve_holds(a.reservations,a.frame.reserved,a.holder,a.tick)
}

@(private)
mind_valid :: #force_inline proc "contextless" ($A:typeid,action:int) -> bool {
    if action<0 || action>=MIND_ACTIONS || action<int(min(A)) || action>int(max(A)) {return false}
    when !intrinsics.type_enum_is_contiguous(A) {
        #unroll for v in A {if int(v)==action {return true}}
        return false
    } else {
        return true
    }
}

@(private)
act_call :: proc(
    m:^Mind,acts:Action_Set($A),ctx:^Mind_Context,frame:^Act_Frame,phase:Phase,cause:Exit_Cause,
) -> Status {
    if !mind_valid(A,int(frame.action)-1) {return .Failure}
    action:=A(frame.action-1)
    if acts.table==nil || acts.invoke==nil {return .Failure}
    a:=Act(A){ctx=ctx,mind=m,acts=acts,frame=frame,action=action,phase=phase,cause=cause,memory=frame.memory[:]}
    r:=acts.invoke(&a)
    return r if r==.Running || r==.Success else .Failure
}

@(private)
act_enter :: proc(
    m:^Mind,acts:Action_Set($A),ctx:^Mind_Context,frame:^Act_Frame,action:int,
) -> Status {
    m.frame_gen+=1
    if m.frame_gen==0 {m.frame_gen=1}
    frame^={action=u16(action+1),gen=m.frame_gen,entered=ctx.tick,staged=ctx.tick}
    r:=act_call(m,acts,ctx,frame,.Enter,.Success)
    if r!=.Running {
        if frame==&m.main {mind_exit(m,acts,ctx,exit_cause(r),MIND_NONE)} else {frame_exit(m,acts,ctx,frame,exit_cause(r),MIND_NONE)}
    }
    return r
}

@(private)
frame_exit :: proc(
    m:^Mind,acts:Action_Set($A),ctx:^Mind_Context,frame:^Act_Frame,cause:Exit_Cause,by:u16,
) {
    if frame.action==0 {return}
    if !mind_valid(A,int(frame.action)-1) {frame^={};return}
    action:=int(frame.action)-1
    act_call(m,acts,ctx,frame,.Exit,cause)
    if frame.reserved.target!=0 && ctx.reservations!=nil {reserve_release(ctx.reservations,frame.reserved,ctx.holder)}
    m.ended[action]=ctx.tick
    m.exited|=1<<uint(action)
    m.exits[m.exits_seen%MIND_TRACE]={tick=ctx.tick,action=u16(action),by=by,cause=cause,step=frame==&m.step}
    m.exits_seen+=1
    frame^={}
}

@(private)
step_exit :: #force_inline proc(a:^Act($A),cause:Exit_Cause) {frame_exit(a.mind,a.acts,a.ctx,&a.mind.step,cause,MIND_NONE)}

@(private)
mind_exit :: proc(m:^Mind,acts:Action_Set($A),ctx:^Mind_Context,cause:Exit_Cause,by:u16) {
    frame_exit(m,acts,ctx,&m.step,.Aborted,by)
    frame_exit(m,acts,ctx,&m.main,cause,by)
    m.commit=0
    m.sequence={}
}

// Reservations: how many agents hold a target at once, for an attack token
// or an offer of a smart object. A holder renews its lease on every tick its
// mind runs; one that stops (destroyed, or its mind no longer ticks) loses it
// `lease` ticks after its last renewal. A holder of a lower priority that does
// not use it yet gives its place to a taker of a higher one; one that uses it
// keeps it. Plain data, shared by the agents a function ticks.

RESERVATION_TARGETS :: #config(MIRAI_RESERVATION_TARGETS,128)
RESERVATION_HOLDERS :: #config(MIRAI_RESERVATION_HOLDERS,4)
@(private) RESERVATION_BUCKETS :: 2*RESERVATION_TARGETS

#assert(RESERVATION_TARGETS>0 && RESERVATION_HOLDERS>0)

Reservation_Slot :: struct {
    key:Reservation_Key,
    holders:[RESERVATION_HOLDERS]u64,
    until:[RESERVATION_HOLDERS]u64, // the last tick of each lease
    limit,priority:[RESERVATION_HOLDERS]u8,
    used:[RESERVATION_HOLDERS]bool, // in use: no taker displaces it
}
Reservations :: struct {
    slots:[RESERVATION_TARGETS]Reservation_Slot,
    buckets:[RESERVATION_BUCKETS]u32, // slot index plus one; 0 when empty
    count:u32,
    failed:u32, // takes without a slot for the key or a place for the holder
}

@(private="file")
reserve_live :: #force_inline proc "contextless" (s:^Reservation_Slot,k:int,tick:u64) -> bool {
    return s.holders[k]!=0 && s.until[k]>=tick
}

@(private)
reserve_home :: #force_inline proc "contextless" (key:Reservation_Key) -> int {
    return int(base.hash_u64(key.target~(u64(key.what)*0x9e3779b97f4a7c15))%RESERVATION_BUCKETS)
}

// The bucket of the key, or the empty bucket where it would go.
@(private="file")
reserve_bucket :: proc "contextless" (r:^Reservations,key:Reservation_Key) -> int {
    if r.count>RESERVATION_TARGETS {return -1}
    bucket:=reserve_home(key)
    for _ in 0..<RESERVATION_BUCKETS {
        index:=r.buckets[bucket]
        if index>r.count {return -1}
        if index==0 || r.slots[index-1].key==key {return bucket}
        bucket=(bucket+1)%RESERVATION_BUCKETS
    }
    return -1
}

@(private="file")
reserve_slot :: proc "contextless" (r:^Reservations,key:Reservation_Key) -> ^Reservation_Slot {
    bucket:=reserve_bucket(r,key)
    if bucket<0 || r.buckets[bucket]==0 {return nil}
    return &r.slots[r.buckets[bucket]-1]
}

// Closes the hole in the probe chain, then fills the freed slot from the end.
@(private="file")
reserve_remove :: proc "contextless" (r:^Reservations,bucket:int) {
    index:=r.buckets[bucket]
    hole,next:=bucket,bucket
    for _ in 1..<RESERVATION_BUCKETS {
        next=(next+1)%RESERVATION_BUCKETS
        entry:=r.buckets[next]
        if entry==0 || entry>r.count {break}
        home:=reserve_home(r.slots[entry-1].key)
        if (next-home+RESERVATION_BUCKETS)%RESERVATION_BUCKETS >=
            (next-hole+RESERVATION_BUCKETS)%RESERVATION_BUCKETS {
            r.buckets[hole]=entry
            hole=next
        }
    }
    r.buckets[hole]=0
    if index!=r.count {
        moved:=&r.slots[r.count-1]
        moved_bucket:=reserve_bucket(r,moved.key)
        if moved_bucket>=0 && r.buckets[moved_bucket]==r.count {
            r.slots[index-1]=moved^
            r.buckets[moved_bucket]=index
        }
    }
    r.slots[r.count-1]={}
    r.count-=1
}

// The holder a taker at `priority` displaces: of the live ones below it and
// not in use, the lowest, the first of equals; -1 for none.
@(private="file")
reserve_displaced :: proc "contextless" (s:^Reservation_Slot,tick:u64,priority:u8) -> int {
    found:=-1
    for k in 0..<RESERVATION_HOLDERS {
        if !reserve_live(s,k,tick) || s.used[k] || s.priority[k]>=priority {continue}
        if found<0 || s.priority[k]<s.priority[found] {found=k}
    }
    return found
}

// Holders of `key` whose lease is live.
reserve_count :: proc "contextless" (r:^Reservations,key:Reservation_Key,tick:u64) -> int {
    return reserve_counts(r,key,tick,false)
}

reserve_used_count :: proc "contextless" (r:^Reservations,key:Reservation_Key,tick:u64) -> int {
    return reserve_counts(r,key,tick,true)
}

@(private)
reserve_counts :: proc "contextless" (r:^Reservations,key:Reservation_Key,tick:u64,used:bool) -> int {
    if r==nil || key.target==0 {return 0}
    s:=reserve_slot(r,key)
    if s==nil {return 0}
    count:=0
    for k in 0..<RESERVATION_HOLDERS {if reserve_live(s,k,tick) && (!used || s.used[k]) {count+=1}}
    return count
}

// Whether the agent that thinks holds the token of subject or could take it,
// as one of limit: what a think proposes an attack on (ai.token_take takes it).
reserve_free :: proc{reserve_free_subject,reserve_free_key}

reserve_free_subject :: proc "contextless" (t:^Think($A),subject:$T,limit:int) -> bool where intrinsics.type_is_integer(T) {
    return reserve_open(t.reservations,{u64(subject),0},t.holder,limit,t.tick)
}

reserve_free_key :: proc "contextless" (t:^Think($A),key:Reservation_Key,limit:int) -> bool {
    return reserve_open(t.reservations,key,t.holder,limit,t.tick)
}

// Whether `holder` holds `key` or could take it as one of `limit` at `priority`.
reserve_open :: proc "contextless" (r:^Reservations,key:Reservation_Key,holder:u64,limit:int,tick:u64,priority:u8=0) -> bool {
    if r==nil || key.target==0 || holder==0 || limit<=0 {return false}
    s:=reserve_slot(r,key)
    if s==nil {return true}
    count:=0
    for k in 0..<RESERVATION_HOLDERS {
        if !reserve_live(s,k,tick) {continue}
        if s.holders[k]==holder {return true}
        count+=1
    }
    return count<limit && count<RESERVATION_HOLDERS || reserve_displaced(s,tick,priority)>=0
}

// Whether `holder` holds `key` now.
reserve_holds :: proc "contextless" (r:^Reservations,key:Reservation_Key,holder:u64,tick:u64) -> bool {
    _,_,_,held:=reserve_details(r,key,holder,tick)
    return held
}

reserve_details :: proc "contextless" (
    r:^Reservations,key:Reservation_Key,holder:u64,tick:u64,
) -> (limit,priority:u8,used,held:bool) {
    if r==nil || key.target==0 || holder==0 {return}
    s:=reserve_slot(r,key)
    if s==nil {return}
    for k in 0..<RESERVATION_HOLDERS {
        if s.holders[k]==holder && reserve_live(s,k,tick) {
            return s.limit[k],s.priority[k],s.used[k],true
        }
    }
    return
}

// Takes `key` for `holder` as one of `limit` at `priority`, displacing a
// holder reserve_displaced names when there is no room; renews it when it
// holds it already.
reserve_take :: proc "contextless" (r:^Reservations,key:Reservation_Key,holder:u64,limit:int,tick:u64,lease:u64=1,priority:u8=0) -> bool {
    if r==nil || key.target==0 || holder==0 || limit<=0 {return false}
    bucket:=reserve_bucket(r,key)
    if bucket<0 {return false}
    index:=r.buckets[bucket]
    if index==0 {
        if r.count==RESERVATION_TARGETS {
            for &stale in r.slots {
                live:=false
                for k in 0..<RESERVATION_HOLDERS {if reserve_live(&stale,k,tick) {live=true;break}}
                if live {continue}
                expired:=reserve_bucket(r,stale.key)
                if expired>=0 && r.buckets[expired]!=0 {reserve_remove(r,expired)}
                break
            }
            if r.count==RESERVATION_TARGETS {r.failed+=1;return false}
            bucket=reserve_bucket(r,key)
            if bucket<0 {return false}
        }
        r.count+=1
        index=r.count
        r.buckets[bucket]=index
        r.slots[index-1]={key=key}
    }
    s:=&r.slots[index-1]
    count:=0
    place:=-1
    for k in 0..<RESERVATION_HOLDERS {
        if !reserve_live(s,k,tick) {s.holders[k]=0;if place<0 {place=k};continue}
        if s.holders[k]==holder {s.until[k]=tick+lease;return true}
        count+=1
    }
    if count>=limit || place<0 {
        unplaced:=count<limit
        if place=reserve_displaced(s,tick,priority);place<0 {
            if unplaced {r.failed+=1}
            return false
        }
    }
    s.limit[place]=u8(min(limit,int(max(u8))))
    s.holders[place],s.until[place],s.priority[place],s.used[place]=holder,tick+lease,priority,false
    return true
}

// What `holder` holds of `key` is in use: no taker displaces it.
reserve_use :: proc "contextless" (r:^Reservations,key:Reservation_Key,holder:u64) {
    if r==nil || key.target==0 || holder==0 {return}
    if s:=reserve_slot(r,key);s!=nil {
        for k in 0..<RESERVATION_HOLDERS {if s.holders[k]==holder {s.used[k]=true}}
    }
}

reserve_renew :: proc "contextless" (r:^Reservations,key:Reservation_Key,holder:u64,tick:u64,lease:u64=1) {
    if r==nil || key.target==0 {return}
    if s:=reserve_slot(r,key);s!=nil {
        for k in 0..<RESERVATION_HOLDERS {if s.holders[k]==holder && s.until[k]<tick+lease {s.until[k]=tick+lease}}
    }
}

reserve_release :: proc "contextless" (r:^Reservations,key:Reservation_Key,holder:u64) {
    if r==nil || key.target==0 {return}
    bucket:=reserve_bucket(r,key)
    if bucket<0 || r.buckets[bucket]==0 {return}
    s:=&r.slots[r.buckets[bucket]-1]
    empty:=true
    for k in 0..<RESERVATION_HOLDERS {
        if s.holders[k]==holder {s.holders[k],s.used[k]=0,false}
        if s.holders[k]!=0 {empty=false}
    }
    if empty {reserve_remove(r,bucket)}
}
