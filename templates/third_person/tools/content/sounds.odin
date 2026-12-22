package main

import "core:math"
import "core:slice"
import "mirai:cook/content"
import importer "mirai:cook/import"
import "mirai:std/base"

RATE :: 22050

// One note: from pitch a to b (Hz) over seconds, dying at decay per second, with a share of noise.
Note :: struct {at,seconds,a,b,decay,noise,gain:f64}

// Notes into a mono 16-bit WAV at path and its .sound beside it. The noise is a fixed sequence, so
// the file is the same every time. A loop wraps what rings past its end to its start.
sound_write :: proc(w:^content.Writer,path:string,seconds:f64,notes:[]Note,loop:=false) {
    mix:=make([]f64,int(seconds*RATE),context.temp_allocator)
    state:=u64(0x5307)
    for n in notes {
        phase:=0.0
        for i in 0..<int(n.seconds*RATE) {
            t:=f64(i)/RATE
            at:=int(n.at*RATE)+i
            if at>=len(mix) {if !loop {break};at%=len(mix)}
            phase+=(n.a+(n.b-n.a)*t/n.seconds)/RATE
            tone:=math.sin(math.TAU*phase)+0.3*math.sin(math.TAU*2*phase)+0.12*math.sin(math.TAU*3*phase)
            hiss:=f64(base.splitmix_next(&state)>>40)/f64(1<<24)*2-1
            fade:=min(t*200,1)*min((n.seconds-t)*40,1)
            mix[at]+=(tone*(1-n.noise)+hiss*n.noise)*math.exp(-t*n.decay)*fade*n.gain
        }
    }
    file:=make([]u8,44+len(mix)*2,context.temp_allocator)
    le :: proc(file:[]u8,at:int,value:u32,size:int) {for i in 0..<size {file[at+i]=u8(value>>uint(8*i))}}
    copy(file,"RIFF");le(file,4,u32(len(file)-8),4);copy(file[8:],"WAVEfmt ")
    le(file,16,16,4);le(file,20,1,2);le(file,22,1,2);le(file,24,RATE,4);le(file,28,RATE*2,4);le(file,32,2,2);le(file,34,16,2)
    copy(file[36:],"data");le(file,40,u32(len(mix)*2),4)
    for sample,i in mix {le(file,44+i*2,u32(u16(i16(clamp(sample,-1,1)*30000))),2)}
    if !content.source_write(w,path,file) {return}
    if report,imported:=content.import_source(w,path);imported {importer.report_destroy(&report)}
}

// The frequency of a key: semitones over A3.
key :: proc(semitones:int) -> f64 {return 220*math.pow(2,f64(semitones)/12)}

write_sounds :: proc(w:^content.Writer) {
    sound_write(w,"assets/sounds/step.wav",0.09,{{0,0.09,150,70,40,0.55,0.4}})
    sound_write(w,"assets/sounds/swing.wav",0.28,{{0,0.28,320,140,7,0.85,0.45}})
    sound_write(w,"assets/sounds/hit.wav",0.25,{{0,0.25,190,60,16,0.35,0.7},{0,0.05,900,300,50,0.6,0.4}})
    sound_write(w,"assets/sounds/alert.wav",0.4,{{0,0.16,330,360,3,0,0.3},{0.18,0.22,494,520,4,0,0.35}})
    sound_write(w,"assets/sounds/coin.wav",0.4,{{0,0.1,key(26),key(26),8,0,0.3},{0.08,0.32,key(31),key(31),9,0,0.35}})
    sound_write(w,"assets/sounds/checkpoint.wav",0.9,{{0,0.5,key(12),key(12),5,0,0.25},{0.12,0.5,key(16),key(16),5,0,0.25},{0.24,0.6,key(19),key(19),4,0,0.3}})
    sound_write(w,"assets/sounds/death.wav",0.8,{{0,0.8,300,70,4,0.1,0.5}})
    sound_write(w,"assets/sounds/win.wav",1.6,{{0,0.4,key(12),key(12),4,0,0.25},{0.15,0.4,key(16),key(16),4,0,0.25},{0.3,0.4,key(19),key(19),4,0,0.25},{0.45,1.1,key(24),key(24),2.5,0,0.3},{0.45,1.1,key(16),key(16),2.5,0,0.2}})

    // The music: four bars of four chords, a plucked arpeggio over a soft bass.
    BEAT :: 0.25
    notes:=make([dynamic]Note,context.temp_allocator)
    chords:=[4][3]int{{3,7,10},{-2,2,5},{0,3,7},{-4,0,3}}
    order:=[8]int{0,1,2,1,0,2,1,2}
    for chord,bar in chords {
        start:=f64(bar)*8*BEAT
        append(&notes,Note{start,4*BEAT,key(chord[0]-12),key(chord[0]-12),0.8,0,0.22},Note{start+4*BEAT,4*BEAT,key(chord[0]-12),key(chord[0]-12),0.8,0,0.18})
        for pick,i in order {
            pitch:=key(chord[pick]+(12 if i%4==3 else 0)+12)
            append(&notes,Note{start+f64(i)*BEAT,3*BEAT,pitch,pitch,5,0,0.10})
        }
    }
    sound_write(w,"assets/sounds/music.wav",32*BEAT,slice.clone(notes[:],context.temp_allocator),loop=true)
}
