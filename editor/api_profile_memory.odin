package editor

import "base:runtime"
import "core:fmt"
import "core:mem"
import vmem "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:sync"
import "mirai:editor/api"
import gpu "mirai:render"
import "mirai:rhi"

Api_Profile_Gpu_Memory_Params :: struct {
    baseline:string `mirai:"optional,label=save replaces the session snapshot. diff compares against it without advancing frames"`,
    top:int `mirai:"optional,min=1,max=256,clamp,label=Groups in the answer, the largest first; those past it are summed in others"`,
}
Api_Profile_Gpu_Memory_Group :: struct {
    name:string `mirai:"label=The name its resources were made with; those made without one, by their kind"`,
    kind:rhi.Resource_Kind,
    format:rhi.Format `mirai:"label=Of textures that all have it; Undefined otherwise"`,
    count:int,
    bytes:u64 `mirai:"label=Of the memory of the GPU they hold; an acceleration structure, its range of the blocks"`,
    host_bytes:u64 `mirai:"label=Of system memory they hold"`,
}
Api_Profile_Gpu_Memory_Total :: struct {count:int,bytes,host_bytes:u64}
Api_Profile_Memory_Change :: struct {name:string,kind:rhi.Resource_Kind,delta_bytes:i64}
Api_Profile_Site_Change :: struct {site:string,delta_bytes:i64}
Api_Profile_Gpu_Memory :: struct {
    baseline:string `mirai:"optional,label=Requested snapshot action"`,
    delta_driver_bytes,delta_held_bytes,delta_resource_bytes:i64 `mirai:"optional"`,
    delta_host_memory:int `mirai:"optional"`,
    growing,shrinking:[]Api_Profile_Memory_Change `mirai:"optional,label=Largest changes in combined GPU and host bytes by resource kind and name, up to top each"`,
    cpu_source:string `mirai:"optional,label=tracked_live measures live bytes. profile.capture_per_frame measures bytes allocated per frame in the latest finished capture. Otherwise unavailable"`,
    cpu_comparable:bool `mirai:"optional,label=True when both snapshots measure the same CPU source. An omitted delta then means zero"`,
    cpu_bytes,delta_cpu_bytes:i64 `mirai:"optional,label=Bytes or bytes per frame according to cpu_source"`,
    cpu_growth:[]Api_Profile_Site_Change `mirai:"optional,label=Largest positive changes by site in the units of cpu_source"`,
    driver_bytes:u64 `mirai:"label=What the driver says the editor holds of the memory of the GPU; 0 when it does not say"`,
    budget_bytes:u64 `mirai:"label=What the system lets it hold before it pages some out; 0 when the driver does not say"`,
    host_memory:int `mirai:"label=GPU-local resources spilled to system RAM because VRAM was full"`,
    held_bytes:u64 `mirai:"label=What the device took of that memory: resource_bytes, free_bytes and deleting_bytes"`,
    outside_bytes:u64 `mirai:"label=What the driver holds past held_bytes: its own objects (pipelines, descriptors, the images of the window) and what the device does not ask for; 0 when the driver does not say"`,
    resource_bytes:u64 `mirai:"label=What the buffers, textures and acceleration structures hold: the groups summed"`,
    free_bytes:u64 `mirai:"label=Of the blocks of memory the device took, what no resource holds"`,
    deleting_bytes:u64 `mirai:"label=Of resources destroyed, what waits for the frames the GPU may still run"`,
    unnamed_bytes:u64 `mirai:"label=Of resources made without a name"`,
    buffers,textures,accels:Api_Profile_Gpu_Memory_Total,
    groups:[]Api_Profile_Gpu_Memory_Group `mirai:"label=The resources of each kind and name, the largest first"`,
    other_groups:int `mirai:"label=Groups past top"`,
    others:Api_Profile_Gpu_Memory_Total `mirai:"label=What the groups past top hold"`,
}

@(private)
api_profile_gpu_memory :: proc(s:^Session,call:^api.Call) {
    p:=api.call_params(call,Api_Profile_Gpu_Memory_Params)
    if p.baseline!="" && p.baseline!="save" && p.baseline!="diff" {
        api.call_fail(call,api.INVALID_PARAMS,"baseline must be save or diff")
        return
    }
    if p.baseline=="diff" && s.profiles.baseline==nil {
        api.call_fail(call,api.NOT_NOW,"No memory baseline. Call profile.gpu_memory with baseline save first")
        return
    }
    d:=s.app.device
    if d==nil {api.call_fail(call,api.SERVER_ERROR,"This editor has no GPU device: it runs without a GPU");return}
    groups:=make([]rhi.Memory_Group,p.top,context.temp_allocator)
    report,ok:=rhi.device_memory_report(d,groups)
    if !ok {api.call_fail(call,api.SERVER_ERROR,"Out of memory for the report of the GPU memory");return}
    // Keep the complete set even when a group falls out of the displayed top.
    if p.baseline!="" && report.group_count>len(groups) {
        all,err:=make([]rhi.Memory_Group,report.group_count,context.temp_allocator)
        if err!=nil {api.call_fail(call,api.SERVER_ERROR,"No memory for the snapshot");return}
        if report,ok=rhi.device_memory_report(d,all);!ok || len(report.groups)!=report.group_count {
            api.call_fail(call,api.SERVER_ERROR,"Cannot capture all GPU memory groups")
            return
        }
    }
    host_memory:=rhi.device_stats(d).host_memory
    if s.app.renderer!=nil {
        host_memory=max(host_memory,gpu.renderer_stats(s.app.renderer).host_memory)
    }
    profile_memory_report(s,call,&report,host_memory)
}

@(private)
profile_memory_report :: proc(s:^Session,call:^api.Call,report:^rhi.Memory_Report,host_memory:int) {
    p:=api.call_params(call,Api_Profile_Gpu_Memory_Params)
    out:=Api_Profile_Gpu_Memory{host_memory=host_memory}
    out.driver_bytes,out.budget_bytes,out.held_bytes=report.driver_bytes,report.budget_bytes,report.held_bytes
    if report.driver_bytes>report.held_bytes {out.outside_bytes=report.driver_bytes-report.held_bytes}
    out.resource_bytes,out.free_bytes,out.deleting_bytes,out.unnamed_bytes=report.resource_bytes,report.free_bytes,report.deleting_bytes,report.unnamed_bytes
    total::proc(t:rhi.Memory_Kind_Total) -> Api_Profile_Gpu_Memory_Total {return {t.count,t.bytes,t.host_bytes}}
    out.buffers,out.textures,out.accels=total(report.kinds[.Buffer]),total(report.kinds[.Texture]),total(report.kinds[.Accel])
    if p.baseline!="" {
        out.baseline=p.baseline
        current:=profile_snapshot(s,report,out.host_memory)
        if current==nil {api.call_fail(call,api.SERVER_ERROR,"No memory for the snapshot");return}
        out.cpu_bytes,out.cpu_source=current.cpu_bytes,current.cpu_source
        if p.baseline=="save" {
            profile_snapshot_free(s.profiles.baseline)
            s.profiles.baseline=current
        } else {
            defer profile_snapshot_free(current)
            profile_memory_diff(&out,s.profiles.baseline,current,p.top,call.allocator)
        }
    }
    shown:=min(p.top,len(report.groups))
    out.groups=make([]Api_Profile_Gpu_Memory_Group,shown,call.allocator)
    for g,i in report.groups[:shown] {
        out.groups[i]={strings.clone(g.name,call.allocator),g.kind,g.format,g.count,g.bytes,g.host_bytes}
    }
    out.other_groups,out.others=report.group_count-shown,total(report.others)
    for g in report.groups[shown:] {
        out.others.count+=g.count
        out.others.bytes+=g.bytes
        out.others.host_bytes+=g.host_bytes
    }
    api.call_result(call,Api_Profile_Gpu_Memory)^=out
}

Profile_Group_Key :: struct {kind:rhi.Resource_Kind,name:string}
Profile_Memory_Snapshot :: struct {
    owner:runtime.Allocator,
    arena:vmem.Arena,
    driver,held,resources:u64,
    host_memory:int,
    gpu:map[Profile_Group_Key]i64,
    cpu:map[string]i64,
    cpu_source:string,
    cpu_bytes:i64,
}

@(private)
profile_snapshot_free :: proc(snapshot:^Profile_Memory_Snapshot) {
    if snapshot==nil {return}
    vmem.arena_destroy(&snapshot.arena)
    free(snapshot,snapshot.owner)
}

@(private)
profile_snapshot :: proc(s:^Session,report:^rhi.Memory_Report,host_memory:int) -> ^Profile_Memory_Snapshot {
    owner:=s.app.counter.inner
    if owner.procedure==nil {owner=context.allocator}
    snap,err:=new(Profile_Memory_Snapshot,owner)
    if err!=nil {return nil}
    snap.owner=owner
    if vmem.arena_init_growing(&snap.arena)!=nil {free(snap,owner);return nil}
    context.allocator=vmem.arena_allocator(&snap.arena)
    snap.driver,snap.held,snap.resources=report.driver_bytes,report.held_bytes,report.resource_bytes
    snap.host_memory=host_memory
    snap.gpu=make(map[Profile_Group_Key]i64,len(report.groups))
    for group in report.groups {
        snap.gpu[{group.kind,strings.clone(group.name)}]=i64(group.bytes+group.host_bytes)
    }
    snap.cpu_source="unavailable"
    snap.cpu=make(map[string]i64)
    divisor:=i64(1)
    if inner:=s.app.counter.inner;inner.procedure==mem.tracking_allocator_proc {
        // Allocate from the snapshot arena while holding the tracker, never through it.
        tracker:=(^mem.Tracking_Allocator)(inner.data)
        totals:=make(map[runtime.Source_Code_Location]i64)
        {
            sync.mutex_guard(&tracker.mutex)
            for address,entry in tracker.allocation_map {
                if address!=rawptr(snap) && address!=rawptr(s.profiles.baseline) {totals[entry.location]+=i64(entry.size)}
            }
        }
        snap.cpu_source="tracked_live"
        for loc,size in totals {
            site:=fmt.aprintf("%s:%d:%d %s",loc.file_path,loc.line,loc.column,loc.procedure)
            snap.cpu[site]+=size
        }
    } else if capture:=profile_find(s,0);capture!=nil && len(capture.frames)>0 {
        snap.cpu_source="profile.capture_per_frame"
        divisor=i64(len(capture.frames))
        for frame in capture.frames {
            for source in frame.sources {
                site:=fmt.aprintf("%s/%s/%s",source.plugin,source.step,source.operation)
                snap.cpu[site]+=i64(source.bytes)
            }
        }
    }
    // Average after summing so infrequent sites still count toward the total.
    for _,&size in snap.cpu {
        snap.cpu_bytes+=size
        size/=divisor
    }
    snap.cpu_bytes/=divisor
    return snap
}

@(private)
profile_memory_diff :: proc(out:^Api_Profile_Gpu_Memory,before,after:^Profile_Memory_Snapshot,top:int,allocator:runtime.Allocator) {
    out.delta_driver_bytes=i64(after.driver)-i64(before.driver)
    out.delta_held_bytes=i64(after.held)-i64(before.held)
    out.delta_resource_bytes=i64(after.resources)-i64(before.resources)
    out.delta_host_memory=after.host_memory-before.host_memory
    growing,shrinking:=make([dynamic]Api_Profile_Memory_Change,allocator),make([dynamic]Api_Profile_Memory_Change,allocator)
    add :: proc(list:^[dynamic]Api_Profile_Memory_Change,key:Profile_Group_Key,delta:i64) {
        append(list,Api_Profile_Memory_Change{strings.clone(key.name,list.allocator),key.kind,delta})
    }
    for key,size in after.gpu {
        delta:=size-before.gpu[key]
        if delta>0 {add(&growing,key,delta)}
        if delta<0 {add(&shrinking,key,delta)}
    }
    for key,size in before.gpu {
        if size>0 && key not_in after.gpu {add(&shrinking,key,-size)}
    }
    largest :: proc(list:[]Api_Profile_Memory_Change,top:int) -> []Api_Profile_Memory_Change {
        slice.sort_by(list,proc(a,b:Api_Profile_Memory_Change) -> bool {
            if a.delta_bytes!=b.delta_bytes {return abs(a.delta_bytes)>abs(b.delta_bytes)}
            return a.name<b.name if a.name!=b.name else a.kind<b.kind
        })
        return list[:min(top,len(list))]
    }
    out.growing,out.shrinking=largest(growing[:],top),largest(shrinking[:],top)
    out.cpu_comparable=before.cpu_source==after.cpu_source && after.cpu_source!="unavailable"
    if !out.cpu_comparable {return}
    out.delta_cpu_bytes=after.cpu_bytes-before.cpu_bytes
    growth:=make([dynamic]Api_Profile_Site_Change,allocator)
    for site,size in after.cpu {
        if delta:=size-before.cpu[site];delta>0 {
            append(&growth,Api_Profile_Site_Change{strings.clone(site,allocator),delta})
        }
    }
    slice.sort_by(growth[:],proc(a,b:Api_Profile_Site_Change) -> bool {
        return a.delta_bytes>b.delta_bytes if a.delta_bytes!=b.delta_bytes else a.site<b.site
    })
    out.cpu_growth=growth[:min(top,len(growth))]
}
