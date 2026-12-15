package vfx

import "mirai:core"
import erender "mirai:engine/render"

// The stages of the Vfx programs of a world: in each step, after the births
// and before update, stage k of every emitter whose program has one, k in
// order. A stage over particles goes over those of its emitter; a stage over
// a grid goes over the cells of its region. Neighbours are found through a
// grid: a stage over particles adds each to the words of its cell, and a later
// one reads the cells around. A stage runs
// iterations times, each reading what the one before left. One emitter at a time goes over a
// grid in its stages; another that does is a problem and its stages over it
// do not run. The stages of a sub effect do not run.

Stage_Kind :: enum u8 {None,Particles,Cells}

// A stage the program of an emitter declares.
Stage_Need :: struct {
    kind:Stage_Kind,
    over:u8,       // a stage over cells: the resource of its grid
    iterations:u8,
    writes:u32,    // the grid resources it writes besides its own, a bit each
}

// What the program of an emitter declares besides its parameters.
Program_Needs :: struct {
    resources:[RESOURCES]Resource_Need,
    stages:[erender.PROGRAM_STAGES]Stage_Need,
    cleared:u32, // the grid resources that start at zero each stage that writes them, a bit each
}

// shaders/particles.slang: Particle_Stage, after the resource rows of its emitter.
Gpu_Stage :: struct {
    kind,row,iterations:u32, // row: of the resource of its grid
    writes,clears:u32,       // the grid resources it writes besides its own, and those of them that start at zero
    pad:[3]u32,
}
#assert(size_of(Gpu_Stage)==32)

// What a stage index runs in a step across the emitters of the pool.
Stage_Plan :: struct {
    particles,cells:bool,
    iterations:u32, // the most among its stages
    writes:bool,    // a stage writes grids besides the one it goes over
}

// The stage rows of an emitter, which take the grids its stages go over:
// its first in Particle_Sync.stage_rows + 1, or 0 without stages.
@(private)
emitter_stages :: proc(sync:^Particle_Sync,needs:^Program_Needs,resources:u32,id:u64,e:core.Entity,problems:^core.Problems) -> u32 {
    if needs.stages[0].kind==.None {return 0}
    first:=u32(len(sync.stage_rows))+1
    for need in needs.stages {
        row:Gpu_Stage
        switch need.kind {
        case .None:
        case .Particles: row={kind=u32(Stage_Kind.Particles),iterations=u32(need.iterations),writes=need.writes,clears=need.writes&needs.cleared}
        case .Cells:
            if resources==0 {break}
            grid:=sync.resources[resources+u32(need.over)]
            if grid.kind!=.Grid || int(grid.first)>=len(sync.grids.entries) {break}
            entry:=&sync.grids.entries[grid.first]
            if entry.writer!=0 && entry.writer!=id {
                core.report(problems,e,"vfx.grid","another emitter goes over this grid in its stages: give each emitter its own grid")
                break
            }
            entry.writer=id
            row={kind=u32(Stage_Kind.Cells),row=1+u32(need.over),iterations=u32(need.iterations),writes=need.writes,clears=need.writes&needs.cleared}
        }
        append(&sync.stage_rows,row)
    }
    return first
}

// The stage modes of particle_stage.comp.slang.
STAGE_PARTICLES :: 0
STAGE_CELLS :: 1
STAGE_SWAP :: 2
STAGE_CLEAR :: 3
STAGE_PREPARE :: 4
STAGE_SWAP_PARTICLES :: 5

// The stages of a step, k in order, over the particles and over the cells.
@(private)
stages_step :: proc(sync:^Particle_Sync,pass:^erender.Pass,params:^Simulate_Params) {
    pool:=&sync.pool
    all:=Program_Span{count=pool.stateful_count}
    programs:=sync.pipelines.groups
    stage:=sync.pipelines.stage
    for k in 0..<pool.stage_count {
        plan:=pool.plan[k]
        params.stage=k
        if plan.particles {
            for iteration in 0..<max(plan.iterations,1) {
                params.iteration=iteration
                if plan.writes {particle_work(sync,pass,params,all,.Grid_Copy,stage,STAGE_PREPARE)}
                for group in programs {
                    if group.program==0 || group.stage==0 {continue}
                    particle_work(sync,pass,params,group.span,.Particles,group.stage,STAGE_PARTICLES)
                }
                if plan.writes {particle_work(sync,pass,params,all,.Swap_Particles,stage,STAGE_SWAP_PARTICLES)}
            }
        }
        if plan.cells {
            for iteration in 0..<plan.iterations {
                params.iteration=iteration
                if plan.writes {particle_work(sync,pass,params,all,.Grid_Copy,stage,STAGE_PREPARE)}
                for group in programs {
                    if group.program==0 || group.stage==0 {continue}
                    particle_work(sync,pass,params,group.span,.Cells,group.stage,STAGE_CELLS)
                }
                particle_work(sync,pass,params,all,.Swap_Cells,stage,STAGE_SWAP)
            }
        }
    }
    params.stage,params.iteration=0,0
}

// The world buffer of the frame: surface sampling data, grids zeroed when
// they were made again, and the cells that came
// into the regions that moved since the frame the GPU went over last.
// False when the device does not take it.
@(private)
world_prepare :: proc(sync:^Particle_Sync,pass:^erender.Pass,params:^Simulate_Params) -> bool {
    s:=&sync.surfaces
    world:=world_buffer(sync)
    bound,made:=erender.pass_buffer(pass,6,world)
    if !bound {return false}
    if made {
        sync.curl_uploaded=false
        for &entry in s.entries {entry.built=false}
        sync.grids.made=false
    }
    if sync.curl_ready && !sync.curl_uploaded {
        if !erender.pass_buffer_write(pass,world,size_of(Gpu_Fields),&sync.curl,size_of(Curl_Table)) {
            return false
        }
        sync.curl_uploaded=true
    }
    if made || sync.fields_dirty || sync.fields_origin!=pass.origin {
        fields:=fields_relative(sync.fields,pass.origin)
        if !erender.pass_buffer_write(pass,world,0,&fields,size_of(fields)) {return false}
        sync.fields_dirty=false
        sync.fields_origin=pass.origin
    }
    Surface_Params :: struct {mesh,first,count,pose_slot:u32}
    for &entry in s.entries {
        if entry.frame!=sync.pool.frame {continue}
        first:=entry.first+SURFACES_AT/4
        if entry.pose_slot==max(u32) {
            revision:=erender.pass_mesh_primitive_revision(pass,entry.mesh)
            if revision==0 {return false}
            if entry.revision!=revision && !surface_alias_refresh(s,&entry,pass,revision) {return false}
            if !entry.built {
                if !erender.pass_buffer_write(pass,world,u64(first)*4,raw_data(entry.alias),
                    len(entry.alias)*size_of(Surface_Alias)) {return false}
                entry.built=true
            }
            continue
        }
        surface:=Surface_Params{u32(entry.mesh),first,entry.count,entry.pose_slot}
        erender.pass_pipeline(pass,sync.pipelines.surface)
        if !erender.pass_params(pass,&surface,size_of(surface)) {return false}
        erender.pass_dispatch(pass,1)
    }
    if len(sync.bone_sources)>0 && sync.pipelines.bones!=0 {
        clear(&sync.bone_jobs)
        if reserve(&sync.bone_jobs,len(sync.bone_sources))==nil {
            dt:=sync.pool.dt if sync.pool.dt>0 else pass.delta_time
            dt_bits:=transmute(u32)dt
            base_at:=bones_base(sync)
            total:=u32(0)
            for &src in sync.bone_sources {
                append(&sync.bone_jobs,Gpu_Bone_Job{
                    joint_first=src.joint_first,
                    joint_count=src.joint_count,
                    out_at=base_at+src.out_first*size_of(Gpu_Bone),
                    bind_at=src.bind_at,
                    world=rows_of(src.transform,pass.origin),
                    previous=rows_of(src.previous,pass.origin),
                    start_bone=total,
                    dt_bits=dt_bits,
                })
                total+=src.joint_count
            }
            if total>0 && erender.pass_skin_bones_bind(pass,7) &&
               erender.pass_upload(pass,8,raw_data(sync.bone_jobs),len(sync.bone_jobs)*size_of(Gpu_Bone_Job)) {
                Bone_Params :: struct {job_count,total_bones,pad0,pad1:u32}
                bp:=Bone_Params{job_count=u32(len(sync.bone_jobs)),total_bones=total}
                erender.pass_pipeline(pass,sync.pipelines.bones)
                if erender.pass_params(pass,&bp,size_of(bp)) {
                    erender.pass_dispatch(pass,groups(total,64))
                }
            }
        }
    }
    g:=&sync.grids
    if len(g.entries)==0 {return true}
    if !g.made {
        erender.pass_buffer_fill(pass,world,u64(grids_base(sync)),u64(g.bytes))
        g.made=true
        for &entry in g.entries {entry.cleared,entry.texture_dirty=entry.first,true}
        return true
    }
    params.mode=STAGE_CLEAR
    erender.pass_pipeline(pass,sync.pipelines.stage)
    for &entry,at in g.entries {
        if entry.cleared==entry.first {continue}
        params.stage=sync.pool.grids_at+u32(at)*size_of(Gpu_Grid)
        if !erender.pass_params(pass,params,size_of(params^)) {return false}
        erender.pass_dispatch(pass,groups(grid_cells(entry.cells),64))
        entry.cleared=entry.first
        entry.texture_dirty=true
    }
    params.stage=0
    return true
}

@(private)
world_work :: proc "contextless" (sync:^Particle_Sync) -> bool {
    return len(sync.grids.entries)>0 || sync.pool.volume_count>0 || sync.world_texture_count>0
}

// The world buffer: fields, curl streamlines, surface sampling data, grids and unpacked bones.
SURFACES_AT :: size_of(Gpu_Fields)+size_of(Curl_Table)

@(private)
world_buffer :: proc "contextless" (sync:^Particle_Sync) -> erender.Buffer_Desc {
    bones:=u64(sync.bones_capacity)*size_of(Gpu_Bone)
    if bones==0 {return {"vfx world",u64(grids_base(sync))+u64(sync.grids.bytes)}}
    return {"vfx world",u64(bones_base(sync))+bones}
}

@(private)
grids_base :: proc "contextless" (sync:^Particle_Sync) -> u32 {return SURFACES_AT+max(sync.surfaces.capacity,64)*4}
