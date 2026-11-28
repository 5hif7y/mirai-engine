package mirai_audio

import "core:math"
import "core:testing"

@(private="file")
tone :: proc(t:^testing.T,m:^Mixer,hz:f32,frames:int) -> Sound {
    samples:=make([]f32,frames,context.temp_allocator)
    for &sample,i in samples {sample=math.sin(2*math.PI*hz*f32(i)/RATE)*0.5}
    sound,error:=sound_create(m,samples,1,RATE)
    testing.expect_value(t,error,Error.None)
    return sound
}

@(private="file")
impulse :: proc(t:^testing.T,m:^Mixer,amp:f32=1) -> Sound {
    samples:=[1]f32{amp}
    sound,error:=sound_create(m,samples[:],1,RATE)
    testing.expect_value(t,error,Error.None)
    return sound
}

@(private="file")
energy :: proc(samples:[]f32) -> (sum:f32) {
    for sample in samples {sum+=sample*sample}
    return
}

@(private="file")
count_subnormals :: proc(samples:[]f32) -> (n:int) {
    for sample in samples {
        bits:=transmute(u32)sample
        if bits&0x7f80_0000==0 && bits&0x007f_ffff!=0 {n+=1}
    }
    return
}

@(test)
what_a_voice_sends_rings_on_in_the_reverb_after_it_ends :: proc(t:^testing.T) {
    // A click, then what the room gives back after it.
    tail :: proc(t:^testing.T,send:f32,reverb:Reverb,muted:=false) -> f32 {
        m:=test_mixer(t)
        defer mixer_destroy(m)
        effects,_:=bus_create(m)
        testing.expect(t,reverb_set(m,reverb,effects))
        if muted {bus_set_mute(m,effects,true)}
        desc:=VOICE_DEFAULT
        desc.reverb=send
        testing.expect(t,voice_play(m,tone(t,m,440,CHUNK_FRAMES),desc)!=0)
        test_render(m,CHUNK_FRAMES)
        return energy(test_render(m,RATE/2))
    }
    room:=Reverb{room_size=0.8,damping=0.3,wet=1,width=1}
    rings:=tail(t,1,room)
    testing.expectf(t,rings>1e-4,"the room rings after the click: %v",rings)
    testing.expect_value(t,tail(t,0,room),f32(0))
    testing.expect_value(t,tail(t,1,{room_size=0.8,damping=0.3}),f32(0))
    testing.expect_value(t,tail(t,1,room,muted=true),f32(0))
    smaller:=room
    smaller.room_size=0.1
    testing.expectf(t,tail(t,1,smaller)<rings,"a smaller room rings for less")

    m:=test_mixer(t)
    defer mixer_destroy(m)
    testing.expect(t,!reverb_set(m,room,Bus(3)),"a bus that was not reserved is refused")
    testing.expect(t,reverb_set(m,{room_size=2,damping=-1,wet=-1,width=3}))
    got,bus:=reverb_get(m)
    testing.expect(t,got==Reverb{1,0,0,1} && bus==BUS_MASTER)
}

// A tail that rings down to silence passes through the subnormal floats, which
// x86 computes about a hundred times slower: the render counts them as zero.
@(test)
a_reverb_tail_rings_down_to_zeros_without_subnormals :: proc(t:^testing.T) {
    m:=test_mixer(t)
    defer mixer_destroy(m)
    testing.expect(t,reverb_set(m,{wet=1,width=1}))
    desc:=VOICE_DEFAULT
    desc.reverb=1
    testing.expect(t,voice_play(m,tone(t,m,440,CHUNK_FRAMES),desc)!=0)
    subnormals:=0
    for _ in 0..<100 {
        test_render(m,RATE/10)
        subnormals+=count_subnormals(m.reverb.memory)
    }
    testing.expect_value(t,subnormals,0)
    silent:=true
    for sample in m.reverb.memory {silent&&=sample==0}
    testing.expect(t,silent,"ten seconds after the click the room holds zeros")
    testing.expect(t,m.reverb.silent,"auto-silencing engaged once the tail decayed")
}

@(test)
the_reverb_of_a_bus_rings_on_what_plays_in_it_alone :: proc(t:^testing.T) {
    tail :: proc(t:^testing.T,on_music:bool,wet:f32) -> f32 {
        m:=test_mixer(t)
        defer mixer_destroy(m)
        music,_:=bus_create(m)
        effects,_:=bus_create(m)
        testing.expect(t,bus_set_reverb(m,music,{room_size=0.85,damping=0.2,wet=wet,width=1}))
        desc:=VOICE_DEFAULT
        desc.bus=music if on_music else effects
        testing.expect(t,voice_play(m,tone(t,m,440,CHUNK_FRAMES),desc)!=0)
        test_render(m,CHUNK_FRAMES)
        return energy(test_render(m,RATE/2))
    }
    testing.expect(t,tail(t,true,1)>1e-4,"a song in a bus with a reverb rings on")
    testing.expect_value(t,tail(t,false,1),f32(0))
    testing.expect_value(t,tail(t,true,0),f32(0))
    m:=test_mixer(t)
    defer mixer_destroy(m)
    testing.expect(t,!bus_set_reverb(m,Bus(5),{wet=1}),"a bus that was not reserved is refused")
    testing.expect(t,bus_set_reverb(m,BUS_MASTER,{room_size=0.5,wet=2}))
    testing.expect(t,bus_reverb(m,BUS_MASTER)==Reverb{0.5,0,2,0})
}

@(test)
reverb_impulse_response_is_deterministic_chunk_invariant_and_stereo :: proc(t:^testing.T) {
    render_ir :: proc(t:^testing.T,reverb:Reverb,chunk_size,total_frames:int) -> []f32 {
        m:=test_mixer(t)
        defer mixer_destroy(m)
        testing.expect(t,reverb_set(m,reverb))
        // Prime steady parameters with one silent chunk so wet ramp is settled before the impulse.
        test_render(m,CHUNK_FRAMES)
        desc:=VOICE_DEFAULT
        desc.reverb=1
        testing.expect(t,voice_play(m,impulse(t,m,1),desc)!=0)
        out:=make([]f32,total_frames*2,context.temp_allocator)
        for done:=0;done<total_frames; {
            n:=min(chunk_size,total_frames-done)
            mixer_render(m,out[done*2:][:n*2])
            done+=n
        }
        return out
    }

    room:=Reverb{room_size=0.7,damping=0.35,wet=1,width=1}
    total:=RATE/2 // 0.5 s
    ir_a:=render_ir(t,room,CHUNK_FRAMES,total)
    ir_b:=render_ir(t,room,CHUNK_FRAMES,total)
    ir_chunked:=render_ir(t,room,64,total)

    for i in 0..<len(ir_a) {
        testing.expectf(t,finite(ir_a[i]),"non-finite sample at %d: %v",i,ir_a[i])
        testing.expectf(t,ir_a[i]==ir_b[i],"impulse response must be deterministic at %d",i)
        testing.expectf(t,ir_a[i]==ir_chunked[i],"chunk size must not alter steady-state IR at %d: %v vs %v",i,ir_a[i],ir_chunked[i])
    }

    // Early reflections (10..55 ms) and late diffused tail (100..500 ms) both carry energy.
    early_e:=energy(ir_a[480*2:2640*2])
    late_e:=energy(ir_a[4800*2:total*2])
    testing.expectf(t,early_e>1e-5,"early reflections carry energy: %v",early_e)
    testing.expectf(t,late_e>1e-4,"late reflections carry energy: %v",late_e)

    // Wide stereo decorrelates L and R; width=0 collapses to exact mono.
    side_e:=f32(0)
    for k in 480..<total {
        diff:=ir_a[k*2]-ir_a[k*2+1]
        side_e+=diff*diff
    }
    testing.expectf(t,side_e>1e-4,"width=1 produces stereo decorrelation: %v",side_e)

    mono_room:=room
    mono_room.width=0
    ir_mono:=render_ir(t,mono_room,CHUNK_FRAMES,total)
    max_lr_diff:=f32(0)
    for k in 1..<total {
        max_lr_diff=max(max_lr_diff,abs(ir_mono[k*2]-ir_mono[k*2+1]))
    }
    testing.expect_value(t,max_lr_diff,f32(0))
}

@(test)
reverb_energy_decays_monotonically_with_time_room_size_and_damping :: proc(t:^testing.T) {
    Case :: struct {room_size:f32}
    cases:=[?]Case{{0.1},{0.5},{0.85},{1.0}}
    prev_late:=f32(-1)
    for c in cases {
        m:=test_mixer(t)
        defer mixer_destroy(m)
        testing.expect(t,reverb_set(m,{room_size=c.room_size,damping=0.3,wet=1,width=1}))
        desc:=VOICE_DEFAULT
        desc.reverb=1
        testing.expect(t,voice_play(m,tone(t,m,440,CHUNK_FRAMES),desc)!=0)
        test_render(m,CHUNK_FRAMES)
        // Measure consecutive 0.5 s windows after the excitation ends.
        w0:=energy(test_render(m,RATE/2))
        w1:=energy(test_render(m,RATE/2))
        w2:=energy(test_render(m,RATE/2))
        testing.expectf(t,w0>w1 && w1>w2,"tail must decay over time for room_size=%v: %v -> %v -> %v",c.room_size,w0,w1,w2)
        if prev_late>=0 {
            testing.expectf(t,w1>prev_late,"larger room_size=%v must sustain more late energy: %v vs %v",c.room_size,w1,prev_late)
        }
        prev_late=w1
    }

    // Damping attenuates high frequencies faster than low frequencies.
    band_tail :: proc(t:^testing.T,hz,damping:f32) -> f32 {
        m:=test_mixer(t)
        defer mixer_destroy(m)
        testing.expect(t,reverb_set(m,{room_size=0.75,damping=damping,wet=1,width=1}))
        desc:=VOICE_DEFAULT
        desc.reverb=1
        testing.expect(t,voice_play(m,tone(t,m,hz,CHUNK_FRAMES),desc)!=0)
        test_render(m,CHUNK_FRAMES)
        return energy(test_render(m,RATE/2))
    }
    bright_ratio:=band_tail(t,6000,0.0)/max(band_tail(t,250,0.0),1e-12)
    damped_ratio:=band_tail(t,6000,0.9)/max(band_tail(t,250,0.9),1e-12)
    testing.expectf(t,damped_ratio<bright_ratio*0.35,"damping must roll off highs faster than lows: damped=%v bright=%v",damped_ratio,bright_ratio)
}

@(test)
reverb_auto_silences_and_allocates_nothing_on_audio_thread :: proc(t:^testing.T) {
    m:=test_mixer(t)
    defer mixer_destroy(m)
    music,_:=bus_create(m)
    testing.expect(t,reverb_set(m,{room_size=0.35,damping=0.4,wet=1,width=1}))
    testing.expect(t,bus_set_reverb(m,music,{room_size=0.35,damping=0.4,wet=1,width=1}))

    // With no audio played, both reverbs remain idle/silent.
    test_render(m,CHUNK_FRAMES*4)
    testing.expect(t,m.reverb.silent,"room reverb stays silent with silent input")
    testing.expect(t,m.bus_reverbs[music].silent,"bus reverb stays silent with silent input")

    // Play on the music bus with room send; verify zero heap allocations during render.
    desc:=VOICE_DEFAULT
    desc.bus=music
    desc.reverb=1
    testing.expect(t,voice_play(m,tone(t,m,440,CHUNK_FRAMES),desc)!=0)

    out:=make([]f32,CHUNK_FRAMES*2,context.temp_allocator)
    allocs:=0
    prev_alloc:=context.allocator
    context.allocator=test_no_allocator(&allocs)
    mixer_render(m,out)
    context.allocator=prev_alloc
    testing.expect_value(t,allocs,0)
    testing.expect(t,!m.reverb.silent && !m.bus_reverbs[music].silent,"both reverbs wake on audio")

    // Let tails decay; both auto-silence and flush memory to exact zeros.
    for _ in 0..<80 {test_render(m,RATE/10)}
    testing.expect(t,m.reverb.silent,"room reverb auto-silences after decay")
    testing.expect(t,m.bus_reverbs[music].silent,"bus reverb auto-silences after decay")
    for sample in m.reverb.memory {testing.expect_value(t,sample,f32(0))}
    for sample in m.bus_reverbs[music].memory {testing.expect_value(t,sample,f32(0))}

    // Turning wet to 0 mid-tail fades out across one chunk and flushes immediately after.
    testing.expect(t,voice_play(m,tone(t,m,440,CHUNK_FRAMES),desc)!=0)
    test_render(m,CHUNK_FRAMES*4)
    testing.expect(t,!m.reverb.silent && !m.bus_reverbs[music].silent)
    testing.expect(t,reverb_set(m,{room_size=0.35,damping=0.4,wet=0,width=1}))
    testing.expect(t,bus_set_reverb(m,music,{room_size=0.35,damping=0.4,wet=0,width=1}))
    fade:=test_render(m,CHUNK_FRAMES)
    testing.expect(t,energy(fade)>0,"wet->0 fades over the chunk instead of cutting abruptly")
    testing.expect(t,m.reverb.silent && m.bus_reverbs[music].silent,"memory flushes once wet reaches 0")
    for sample in m.reverb.memory {testing.expect_value(t,sample,f32(0))}
    for sample in m.bus_reverbs[music].memory {testing.expect_value(t,sample,f32(0))}
    after:=test_render(m,CHUNK_FRAMES)
    testing.expect_value(t,energy(after),f32(0))
}

@(test)
reverb_parameter_updates_are_smooth_and_hostile_inputs_never_produce_nan :: proc(t:^testing.T) {
    m:=test_mixer(t)
    defer mixer_destroy(m)
    testing.expect(t,reverb_set(m,{room_size=0.2,damping=0.1,wet=0.8,width=0.2}))
    desc:=VOICE_DEFAULT
    desc.loop=true
    desc.reverb=1
    testing.expect(t,voice_play(m,tone(t,m,220,RATE),desc)!=0)

    steps:=[?]Reverb{
        {room_size=0.2,damping=0.1,wet=0.8,width=0.2},
        {room_size=0.95,damping=0.9,wet=1.0,width=1.0},
        {room_size=0.05,damping=0.0,wet=0.3,width=0.0},
        {room_size=0.75,damping=0.5,wet=0.0,width=0.7},
        {room_size=0.8,damping=0.4,wet=0.9,width=1.0},
    }
    prev_l,prev_r:=f32(0),f32(0)
    have_prev:=false
    max_step:=f32(0)
    for step in steps {
        testing.expect(t,reverb_set(m,step))
        for _ in 0..<4 {
            chunk:=test_render(m,CHUNK_FRAMES)
            for k in 0..<CHUNK_FRAMES {
                l,r:=chunk[k*2],chunk[k*2+1]
                testing.expect(t,finite(l) && finite(r),"output must stay finite across parameter steps")
                if have_prev {
                    max_step=max(max_step,max(abs(l-prev_l),abs(r-prev_r)))
                }
                prev_l,prev_r=l,r
                have_prev=true
            }
        }
    }
    testing.expectf(t,max_step<0.15,"parameter transitions must stay smooth without clicks: max_step=%v",max_step)

    // Hostile non-finite parameters clamp cleanly.
    nan:=math.nan_f32()
    pos_inf:=math.inf_f32(1)
    neg_inf:=math.inf_f32(-1)
    testing.expect(t,reverb_set(m,{room_size=nan,damping=pos_inf,wet=pos_inf,width=neg_inf}))
    got,_:=reverb_get(m)
    testing.expect_value(t,got,Reverb{room_size=0,damping=1,wet=0,width=0})
    testing.expect(t,bus_set_reverb(m,BUS_MASTER,{room_size=pos_inf,damping=nan,wet=nan,width=pos_inf}))
    testing.expect_value(t,bus_reverb(m,BUS_MASTER),Reverb{room_size=1,damping=0,wet=0,width=1})

    // Direct hostile input samples (NaN / Inf) must never poison delay state or emit non-finite output.
    m2:=test_mixer(t)
    defer mixer_destroy(m2)
    m2.reverb.params={room_size=nan,damping=pos_inf,wet=1,width=nan}
    hostile_in:[CHUNK_FRAMES*2]f32
    hostile_out:[CHUNK_FRAMES*2]f32
    hostile_in[0]=nan
    hostile_in[1]=pos_inf
    hostile_in[2]=neg_inf
    hostile_in[3]=0.5
    reverb_run(&m2.reverb,&hostile_in[0],&hostile_out[0],CHUNK_FRAMES)
    for sample in hostile_out {testing.expect(t,finite(sample),"hostile input must not emit NaN/Inf")}
    for sample in m2.reverb.memory {testing.expect(t,finite(sample),"hostile input must not poison delay memory")}
}
