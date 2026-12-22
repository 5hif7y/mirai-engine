package host

import "mirai:std/jobs"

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

content_submit :: proc(app:^App,job:^Content_Job,work:proc(data:^$T,worker:int),data:^T,ready:proc(app:^App,data:^T)=nil) -> bool {
    if app==nil || job==nil || job.link!=nil || work==nil || data==nil {return false}
    c:=app_content(app)
    if c==nil {return false}
    job^={system=&app.jobs,next=c.pending,link=&c.pending,data=data,start=cast(jobs.Job_Proc)work}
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
