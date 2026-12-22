package host

import "base:runtime"
import "mirai:asset"
import "mirai:std/base"
import "mirai:std/jobs"

File_Stamp :: struct {size,time:i64,found:bool}

file_stamp :: proc(a:^Assets,id:base.Asset_Id) -> File_Stamp {
    if a==nil || id=={} {return {}}
    f,ok:=asset.registry_find(&a.registry,id)
    if !ok {return {}}
    return {f.size,f.time,true}
}

Content_Input :: struct {id:base.Asset_Id,source:^Assets_Source}
Content_File :: struct {id:base.Asset_Id,stamp:File_Stamp,file:Assets_Source,ticket:Content_Job}

// A file with one result per version. Entries stay at stable addresses
// while the world, earlier predictions or workers can still read them.
content_file :: proc(app:^App,files:^[dynamic]^$T,id:base.Asset_Id,kind:asset.Fourcc,
    work:proc(data:^T,worker:int),ready:proc(app:^App,data:^T)=nil) -> ^T {
    stamp:=file_stamp(app.assets,id)
    for item in files^ {if item.id==id && item.stamp==stamp {return item}}
    context.allocator=runtime.heap_allocator()
    item,err:=new(T)
    if err!=nil {return nil}
    if append(files,item)!=1 {free(item);return nil}
    item.id,item.stamp=id,stamp
    if record,ok:=asset.registry_find(&app.assets.registry,id);ok && record.kind==kind {
        if !content_submit(app,&item.ticket,work,item,ready,{{id,&item.file}}) {
            pop(files)
            free(item)
            return nil
        }
    }
    return item
}

content_file_free :: proc(f:^Content_File) {
    content_cancel(&f.ticket)
    assets_source_free(&f.file)
}

// Embed in an address-stable host cache entry. The job writes only its result.
// The owning thread publishes it between frames and keeps its generation.
Content_Job :: struct {
    adopted:u32,
    replaces:bool, // invalidates snapshots of the file version it replaces
    counter:jobs.Counter,
    system:^jobs.Job_System,
    next:^Content_Job,
    link:^^Content_Job,
    start:jobs.Job_Proc,
    data:rawptr,
    ready:proc(app:^App,data:rawptr),
}

content_submit :: proc(app:^App,job:^Content_Job,work:proc(data:^$T,worker:int),data:^T,ready:proc(app:^App,data:^T)=nil,inputs:[]Content_Input=nil) -> (ok:bool) {
    if app==nil || job==nil || job.link!=nil || work==nil || data==nil {return false}
    c:=app_content(app)
    if c==nil {return false}
    // Track the file independently of the many cuts, collider kinds and
    // scales that can ask for it. A different recipe is not a reload.
    replaced:=false
    if c.allocator.procedure!=nil {context.allocator=c.allocator}
    defer if !ok {for input in inputs {assets_source_free(input.source)}}
    for input in inputs {
        if input.id=={} {continue}
        found:bool
        input.source^,found=assets_source(app.assets,input.id,runtime.heap_allocator())
        if !found {return false}
    }
    for input in inputs {
        if input.id=={} {continue}
        stamp:=file_stamp(app.assets,input.id)
        if prior,known:=c.files[input.id];known {
            if prior==stamp {continue}
            replaced=true
        }
        if _,err:=map_insert(&c.files,input.id,stamp);err!=nil {return false}
    }
    job^={replaces=replaced,system=&app.jobs,next=c.pending,link=&c.pending,data=data,start=cast(jobs.Job_Proc)work}
    job.ready=cast(proc(app:^App,data:rawptr))ready
    if job.next!=nil {job.next.link=&job.next}
    c.pending=job
    return true
}

// Synchronous geometry made from the World has no task and is always available.
content_available :: proc "contextless" (app:^App,job:^Content_Job) -> bool {
    return job.link==nil && (job.adopted==0 || job.adopted<=content_generation(app))
}

@(private)
content_unlink :: proc(job:^Content_Job) {
    job.link^=job.next
    if job.next!=nil {job.next.link=job.link}
    job.link,job.next=nil,nil
}

// Shutdown only. In-flight work owns the output until the counter reaches zero.
content_cancel :: proc(job:^Content_Job) {
    if job==nil || job.link==nil {return}
    if job.start==nil {jobs.wait(job.system,jobs.OWNER,&job.counter)}
    content_unlink(job)
    job^={}
}

@(private)
content_jobs_adopt :: proc(app:^App,c:^Content) {
    for job:=c.pending;job!=nil; {
        next:=job.next
        // Dispatch outside simulation. With no helpers or a full deque the
        // caller itself can execute a background job.
        if job.start!=nil {
            if jobs.worker_count(job.system)>1 {
                jobs.run(job.system,jobs.OWNER,.Background,job.start,job.data,&job.counter)
            } else {job.start(job.data,jobs.OWNER)}
            job.start=nil
        }
        if !jobs.pending(&job.counter) {
            content_unlink(job)
            if job.ready!=nil {job.ready(app,job.data)}
            c.generations+=1
            job.adopted=c.generations
            if job.replaces {c.reloaded=c.generations}
        }
        job=next
    }
}
