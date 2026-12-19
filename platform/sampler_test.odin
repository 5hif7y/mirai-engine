package platform

import "base:intrinsics"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private="file")
Spin :: struct {id:int,ready,stop:bool,sum:f64}

// Burns the CPU in a procedure the samples must find, until told to stop.
@(private="file")
sampler_test_spin :: proc "contextless" (spin:^Spin) {
    x:=1.0
    for !intrinsics.atomic_load(&spin.stop) {
        for _ in 0..<1000 {x=x*1.0000001+0.5}
    }
    spin.sum=x
}

@(private="file")
sampler_test_clock :: proc "contextless" (data:rawptr) -> i64 {return time.tick_now()._nsec}

// A sampled thread keeps running, and the procedure it spins in is in its
// samples; stop waits for the sampler and leaves the samples it wrote.
@(test)
a_sampled_thread_runs_on_and_its_samples_name_where_it_spins :: proc(t:^testing.T) {
    when ODIN_OS!=.Windows {return}
    spin:Spin
    worker:=thread.create_and_start_with_data(&spin,proc(data:rawptr) {
        spin:=(^Spin)(data)
        intrinsics.atomic_store(&spin.id,sync.current_thread_id())
        intrinsics.atomic_store(&spin.ready,true)
        sampler_test_spin(spin)
    })
    defer {intrinsics.atomic_store(&spin.stop,true);thread.join(worker);thread.destroy(worker)}
    for !intrinsics.atomic_load(&spin.ready) {thread.yield()}
    samples:=make([]Stack_Sample,400)
    defer delete(samples)
    s:Sampler
    threads:=[]Sampler_Thread{{os_id=intrinsics.atomic_load(&spin.id),slot=3}}
    if !testing.expect(t,sampler_start(&s,{threads=threads,period_us=1000,samples=samples,clock=sampler_test_clock})) {return}
    time.sleep(200*time.Millisecond)
    sampler_stop(&s)
    testing.expectf(t,s.count>=50 && s.failed==0,"%d samples, %d failed in 200 ms",s.count,s.failed)
    // Each frame is in a function its unwind data names: the spin's own is in nearly every sample.
    spin_begin:=uintptr(rawptr(sampler_test_spin))
    found,deep:=0,0
    last:=i64(0)
    for &sample in samples[:s.count] {
        testing.expect(t,sample.slot==3 && sample.depth>0 && sample.clock>=last)
        last=sample.clock
        deep=max(deep,int(sample.depth))
        for address,i in sample.frames[:sample.depth] {
            when ODIN_OS==.Windows {
                image:u64
                entry:=RtlLookupFunctionEntry(u64(address-(1 if i>0 else 0)),&image,nil)
                if entry!=nil && uintptr(image)+uintptr(entry.BeginAddress)==spin_begin {found+=1;break}
            }
        }
    }
    testing.expectf(t,found*10>=s.count*9,"sampler_test_spin in %d of %d samples, %d frames at most",found,s.count,deep)
    // The system's frames are named whether or not the test has its debug information.
    if testing.expect(t,sampler_symbols_open()) {
        defer sampler_symbols_close()
        sample:=&samples[s.count/2]
        outer,ok:=sampler_symbol(sample.frames[sample.depth-1],true)
        testing.expectf(t,ok && outer.name=="RtlUserThreadStart","the outermost frame is %q",outer.name)
    }
    testing.expect(t,!intrinsics.atomic_load(&spin.stop),"the sampled thread still runs")
}
