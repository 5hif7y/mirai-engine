package vfx_editor

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "mirai:core"
import "mirai:editor"
import erender "mirai:engine/render"
import "mirai:host"
import "mirai:std/base"
import mm "mirai:std/math"
import vfx "plugins:vfx/runtime"
import "plugins:vfx/runtime/effect"

// What the audit of the playtest plugin is told of the emitters of a world:
// an effect whose Vfx program the shaders do not have (it draws without it,
// often nothing), the emitters with particles alive and the pixels they cover,
// and the frames that leave one of them out so that the pixels it drew count.

@(storage)
Vfx_Audit :: struct {provider:editor.Audit_Provider}
VFX_AUDIT_DEFAULT :: Vfx_Audit{provider={audit=vfx_audit,shown=vfx_audit_shown,leave_out=vfx_audit_leave_out}}

@(private)
vfx_audit :: proc(s:^editor.Session,w:core.World_Ref,out:^[dynamic]editor.Audit_Finding,allocator:runtime.Allocator) {
    emitters:=core.world_table_of(w,vfx.Particle_Emitter)
    a:=s.app.assets if s.app!=nil else nil
    if emitters==nil {return}
    // While the shaders of the project load or compile, every program would seem missing.
    programs_ready:=a!=nil && a.renderer!=nil && a.renderer.programs.loaded && host.app_pending(s.app).programs==0
    clocks:=core.world_storage_of(w,vfx.Particle_Clocks)
    hidden,parents:=core.world_table_of(w,erender.Hidden),core.world_table_of(w,core.Parent)
    projected:[]Layer_Projection
    sync:^vfx.Particle_Sync
    if s.app!=nil && s.app.renderer!=nil && clocks!=nil && clocks.playing {
        sync=host.app_world_storage(s.app,w.data,vfx.Particle_Sync)
        if sync!=nil && sync.pool.made && sync.pool.order_count>0 {
            r:=s.app.renderer
            if views,ok:=editor.audit_views(s.app,w,int(r.window_width),int(r.window_height));ok {
                rows,err:=make([]Layer_Projection,sync.pool.slot_end,context.temp_allocator)
                if err==nil && audit_project(s,w,views,nil,rows) {projected=rows}
            }
        }
    }
    // One finding for each effect and layer, at its first emitter.
    Missing :: struct {particle:base.Asset_Id,layer:int,entity:core.Entity,count:int,problem:string}
    missing:=make([dynamic]Missing,context.temp_allocator)
    for &emitter,row in emitters.values[:core.count(emitters)] {
        e:=emitters.entities[row]
        override,_:=editor.entity_get(w,e,vfx.Particle_Override)
        listener,listens:=editor.entity_get(w,e,vfx.Particle_Channel)
        primary:=vfx.clock_find(clocks,e)
        active:=audit_emitting(emitter,clocks) && !core.row_off(emitters,row) &&
            (primary==nil || !primary.culled) && !erender.is_hidden(hidden,parents,e)
        layers:=1
        if a!=nil && emitter.particle!={} {
            if view,found:=vfx.effect_view(a,emitter.particle);found {layers=1+len(view.layers)}
        }
        effect_layers: for layer in 0..<layers {
            info:effect.Particle_Info
            if vfx.particle_resolve_checked(a,emitter.particle,&override,&info,emitter.preset,u8(layer))!=.None {continue}
            if info.program[0]!=0 && !programs_ready {continue}
            program:vfx.Program
            needs:vfx.Program_Needs
            problem:=vfx.particle_program(a,emitter.particle,&info,&override,&program,&needs,u8(layer))
            if problem=="" {
                projection:Layer_Projection
                blended:=false
                if sync!=nil {
                    at:=vfx.pool_slot_find(&sync.pool,vfx.layer_id(e,layer))
                    if at>=0 {
                        d:=&sync.pool.slots[at].desc
                        blended=d.blended || d.mixed
                        if at<len(projected) {projection=projected[at]}
                    }
                }
                zombie_layer(out,allocator,e,layer,&info,vfx.clock_find(clocks,e,layer),
                    active,listens && !listener.silent,program.births,feeds_grid(&needs),projection,emitter.loop,blended)
                continue
            }
            if !programs_ready {continue}
            for &m in missing {
                if m.particle==emitter.particle && m.layer==layer {m.count+=1;continue effect_layers}
            }
            append(&missing,Missing{emitter.particle,layer,e,1,fmt.aprint(problem,allocator=allocator)})
        }
    }
    for m in missing {
        layer:=fmt.tprintf(" layer %d",m.layer) if m.layer>0 else ""
        append(out,editor.Audit_Finding{severity=.Error,area=.Render,entity=m.entity,code="render.particle_program",
            message=fmt.aprintf("%s%s names a Vfx program the shaders do not have, so it draws without it, usually nothing (%d emitters): %s",editor.asset_path(s,m.particle),layer,m.count,m.problem,allocator=allocator),
            fix="material.program.check says why its source does not compile; fix it, or name a program the shaders have"})
    }
}

@(private)
feeds_grid :: proc(needs:^vfx.Program_Needs) -> bool {
    for stage in needs.stages {if stage.kind==.Cells || stage.writes!=0 {return true}}
    return false
}

@(private)
audit_emitting :: proc "contextless" (emitter:vfx.Particle_Emitter,clocks:^vfx.Particle_Clocks) -> bool {
    return emitter.active if clocks!=nil && clocks.playing else emitter.preview
}

@(private)
Layer_Projection :: struct {alive,in_view,pixels:int}

@(private)
zombie_layer :: proc(out:^[dynamic]editor.Audit_Finding,allocator:runtime.Allocator,
    entity:core.Entity,layer:int,info:^effect.Particle_Info,clock:^vfx.Emitter_Clock,
    active,listener,program_births,feeds:bool,projection:Layer_Projection,looping,blended:bool,
) {
    if !active || listener || program_births || feeds || info.render==.Light ||
        clock!=nil && (clock.culled || clock.emission.program_births) {return}
    cause,fix:=zombie_cause(info,clock,projection,looping,blended)
    if cause=="" {return}
    append(out,editor.Audit_Finding{severity=.Warn,area=.Render,entity=entity,
        code="render.particle_zombie_layer",
        message=fmt.aprintf("Particle layer %d has %s",layer,cause,allocator=allocator),fix=fix})
}

@(private)
zombie_cause :: proc(info:^effect.Particle_Info,clock:^vfx.Emitter_Clock,
    projection:Layer_Projection,looping:=false,blended:=false,
) -> (string,string) {
    duration:=f64(max(info.duration,0.001))
    if clock!=nil && clock.emitted==clock.first && info.rate_over_distance<=0 {
        // No authored births is a valid manual-only layer. A looping clock can
        // wait multiple cycles for its first rate birth or its next burst.
        scheduled,pending:=info.rate>0,info.rate>0 && (looping || clock.time<duration)
        for b in info.bursts {
            if b.count==0 {continue}
            scheduled=true
            if f64(b.time)>duration {continue}
            last:=f64(b.time)
            if b.cycles>1 && b.interval>0 {
                last+=min(f64(b.cycles-1),math.floor((duration-last)/f64(b.interval)))*f64(b.interval)
            }
            pending||=looping || clock.time<=last
        }
        if scheduled && !pending {
            return "zero births","Set a positive rate or schedule a nonempty burst within the duration."
        }
    }
    if projection.in_view>0 && projection.pixels==0 {
        return "live particles but zero projected pixels in all views",
            "Check particle.instance.inspect and particle size."
    }
    if info.program[0]!=0 {return "",""}
    if info.blend==.Distort && info.distortion<=0 {
        return "zero distortion","Increase distortion or choose a color blend."
    }
    positive:=false
    for size in info.size_over_life.values[:effect.particle_key_count(info.size_over_life.times[:])] {
        positive||=size>0
    }
    if max(info.size.x,info.size.y)<=0 || !positive {
        return "zero size","Give the particles a positive size and a positive size curve key."
    }
    additive:=info.blend==.Additive
    if info.blend!=.Distort && (!info.lit || additive) && info.intensity<=0 {
        return "zero intensity","Set intensity above zero."
    }
    if info.render==.Mesh && !blended {return "",""}
    colors:=&info.color_over_life
    for list in ([][][4]f32{info.colors[:],colors.colors[:effect.particle_key_count(colors.times[:])]}) {
        visible:=false
        for c in list {visible||=max(c.r,c.g,c.b)>0 if additive else c.a>0}
        if !visible {
            return "zero visible color","Raise alpha in the base and gradient, or RGB for additive particles."
        }
    }
    return "",""
}

@(private)
vfx_audit_leave_out :: proc(s:^editor.Session,w:core.World_Ref,e:core.Entity) {
    if s.app==nil {return}
    if sync:=host.app_world_storage(s.app,w.data,vfx.Particle_Sync);sync!=nil {sync.pool.left_out=e}
}

// The size after the life curve and render program, and the program's scale,
// as particle_draw_look reads them. All other words belong to the shader.
@(private)
Audit_Look :: struct {
    color:[4]f32,
    size:f32,
    other:[vfx.TURN_AT-20]u8,
    turn:[2]u32,
    scale:[4]f16,
}
#assert(size_of(Audit_Look)==vfx.DRAW_LOOK_BYTES)
#assert(offset_of(Audit_Look,turn)==vfx.TURN_AT)

@(private)
Audit_Channel :: enum u8 {Color,Distort}

@(private)
Audit_Cell :: struct {
    row:u32, // emitter row plus one, valid for this pass
    channels:bit_set[Audit_Channel;u8],
    layer:u32,
}

@(private)
Audit_Grid :: struct {
    using image:editor.Audit_View,
    cells:[]Audit_Cell,
    row:u32,
    channel:Audit_Channel,
    counts:[Audit_Channel]int,
    covered:int,
    layer:u32,
    layer_pixels:int,
}

// Read each buffer once, only up to the last occupied range. The comparison
// omits every layer and sub-effect of one entity together.
@(private)
vfx_audit_shown :: proc(s:^editor.Session,w:core.World_Ref,views:[]editor.Audit_View,out:^[dynamic]editor.Audit_Shown) -> bool {
    return audit_project(s,w,views,out,nil)
}

@(private)
audit_project :: proc(s:^editor.Session,w:core.World_Ref,views:[]editor.Audit_View,
    out:^[dynamic]editor.Audit_Shown,projected:[]Layer_Projection,
) -> bool {
    emitters:=core.world_table_of(w,vfx.Particle_Emitter)
    if emitters==nil || s.app==nil || len(views)==0 {return true}
    sync:=host.app_world_storage(s.app,w.data,vfx.Particle_Sync)
    if sync==nil || !sync.pool.made || sync.pool.order_count==0 {return true}
    pool:=&sync.pool
    particles,err:=make([]vfx.Gpu_Particle,pool.pool_end,s.app.allocator)
    if err!=nil {return false}
    defer delete(particles,s.app.allocator)
    looks,memory:=make([]Audit_Look,pool.pool_end,s.app.allocator)
    if memory!=nil {return false}
    defer delete(looks,s.app.allocator)
    if pool.pool_end>0 && (!erender.buffer_read(s.app.renderer,sync.world_id,vfx.pool_buffer(pool,.Particles),0,slice.to_bytes(particles)) ||
       !erender.buffer_read(s.app.renderer,sync.world_id,vfx.pool_buffer(pool,.Data),vfx.ATTRIBUTES_AT,slice.to_bytes(looks))) {return false}
    grids,failed:=make([]Audit_Grid,len(views),context.temp_allocator)
    if failed!=nil {return false}
    for &grid,i in grids {
        grid.image=views[i]
        grid.cells,err=make([]Audit_Cell,len(grid.depth),context.temp_allocator)
        if err!=nil {return false}
    }
    for &emitter,row in emitters.values[:core.count(emitters)] {
        e:=emitters.entities[row]
        primary:=vfx.shown_find(sync,e,0)
        if primary==nil || core.row_off(emitters,row) {continue}
        for &grid in grids {grid.row,grid.covered,grid.counts=u32(row+1),0,{}}
        for layer in 0..=int(primary.layer_count) {
            shown:=vfx.shown_find(sync,e,layer)
            if shown==nil {continue}
            feeds:=feeds_grid(&shown.needs)
            for d in ([2]^vfx.Emitter_Desc{&shown.desc,&shown.sub_desc}) {
                if d.id==0 || d.spec==nil || d.culled || d.view!=0 || d.info.render==.Light {continue}
                at:=vfx.pool_slot_find(pool,d.id)
                if at<0 {continue}
                slot:=&pool.slots[at]
                begin,end:=int(slot.offset),int(slot.offset+slot.capacity)
                if end>len(particles) {return false}
                pose:=Emitter_Pose{origin=pool.origin,local_space=d.info.local_space,transform=d.transform}
                layer_pixels:^Layer_Projection
                if at<len(projected) {layer_pixels=&projected[at]}
                if !audit_layer(grids,&slot.desc,pose,particles[begin:end],looks[begin:end],
                    feeds && d==&shown.desc,slot.stateless_count,layer_pixels) {return false}
            }
        }
        if out==nil {continue}
        covered:=0
        counts:[Audit_Channel]int
        for &grid in grids {
            covered+=grid.covered
            counts+=grid.counts
        }
        if covered==0 {continue}
        name:=editor.asset_path(s,emitter.particle)
        what:=fmt.aprintf("%s (%d projected pixels with color, %d with distortion alone)",name,
            counts[.Color],covered-counts[.Color],allocator=out.allocator) if counts[.Distort]>0 else
            fmt.aprint(name,allocator=out.allocator)
        if _,error:=append(out,editor.Audit_Shown{e,covered,what});error!=nil {return false}
    }
    return true
}

@(private)
Audit_Knot :: struct {id:u32,age:f32,slot:int,at:[3]f32,radius:f32}

@(private)
audit_layer :: proc(
    grids:[]Audit_Grid,d:^vfx.Emitter_Desc,pose:Emitter_Pose,
    particles:[]vfx.Gpu_Particle,looks:[]Audit_Look,feeds:=false,
    analytical:u32=0,projection:^Layer_Projection=nil,
) -> bool {
    info:=&d.info
    for &grid in grids {
        grid.channel=.Distort if vfx.emitter_distorts(d) else .Color
        grid.layer+=1
        grid.layer_pixels=0
    }
    defer if projection!=nil {
        for &grid in grids {projection.pixels+=grid.layer_pixels}
    }
    scale:=effect.particle_scale(info)
    knots:[]Audit_Knot
    count:=0
    if info.render==.Ribbon {
        err:runtime.Allocator_Error
        knots,err=make([]Audit_Knot,len(particles),context.temp_allocator)
        if err!=nil {return false}
    }
    total:=int(min(analytical,WATCH_MAX)) if d.stateless else len(particles)
    for i in 0..<total {
        p:vfx.Gpu_Particle
        look:Audit_Look
        if d.stateless {
            sample,visual,alive:=vfx.stateless_eval(d,analytical_index(u32(i),analytical))
            if !alive {continue}
            p=sample
            look={size=visual.size,color=visual.color,scale=1}
        } else {
            p=particles[i]
            if !particle_live(p) {continue}
            look=looks[i]
        }
        if projection!=nil {projection.alive+=1}
        // A grid writer can make its inputs transparent and draw only the volume.
        // The comparison omits the particle draws, never the grid simulation.
        if feeds && look.color.a==0 {continue}
        at,velocity:=p.position,p.velocity
        if !d.stateless {at,velocity=pose_world(pose,p)}
        radius:=0.5*look.size*scale*[3]f32{f32(look.scale.x),f32(look.scale.y),f32(look.scale.z)}
        if projection!=nil {
            for &grid in grids {
                pixel,z,ahead:=core.view_project(grid.view,at)
                if !ahead || z<grid.view.near || grid.view.far>0 && z>grid.view.far {continue}
                if !(pixel.x>=0 && pixel.y>=0 && pixel.x<grid.view.size.x &&
                    pixel.y<grid.view.size.y) {continue}
                i:=int(pixel.y)*grid.width+int(pixel.x)
                if i<len(grid.depth) && z<=grid.depth[i] {projection.in_view+=1;break}
            }
        }
        if info.render==.Ribbon {
            knots[count]={p.flags>>vfx.RIBBON_SHIFT,p.age,i,at,radius.x}
            count+=1
            continue
        }
        for &grid in grids {
            if grid.layer_pixels==len(grid.depth) {continue}
            right:=mm.quat_rotate(grid.view.rotation,{1,0,0})
            up:=mm.quat_rotate(grid.view.rotation,{0,1,0})
            angle:=p.rotation
            extent:=radius.xy
            front:=f32(0)
            switch info.render {
            case .Light,.Ribbon: continue
            case .Beam:
                end:=(pose.transform*[4]f32{info.beam_end.x,info.beam_end.y,info.beam_end.z,0}).xyz
                arc:=(pose.transform*[4]f32{0,info.beam_arc,0,0}).xyz
                previous:=at
                for k in 1..=vfx.BEAM_PIECES {
                    t:=f32(k)/vfx.BEAM_PIECES
                    next:=at+t*end+4*t*(1-t)*arc
                    audit_strip(&grid,previous,next,radius.x)
                    previous=next
                }
                continue
            case .Mesh:
                // A sphere around the mesh also admits its own front in the opaque pass.
                front=2*d.mesh_extent*max(radius.x,radius.y,radius.z)
                if pose.local_space || info.facing!=.Tumble || look.turn!={} {
                    longest:f32
                    for axis in 0..<3 {
                        m:=pose.transform
                        longest=max(longest,linalg.length([3]f32{m[0,axis],m[1,axis],m[2,axis]}))
                    }
                    front*=longest
                }
                extent={front,front}
            case .Horizontal: right,up={1,0,0},{0,0,-1}
            case .Velocity,.Billboard:
            }
            align:=f32(1) if info.render==.Velocity else info.velocity_align
            if align>0 && info.render!=.Mesh {
                face:=[3]f32{0,1,0} if info.render==.Horizontal else linalg.normalize(grid.view.position-at)
                axis:=velocity-face*linalg.dot(velocity,face)
                if linalg.length(axis)>1e-5 {
                    initial:=up*math.cos(angle)-right*math.sin(angle)
                    up=linalg.normalize(axis)
                    right=linalg.normalize(linalg.cross(up,face))
                    angle=math.atan2(-linalg.dot(initial,right),linalg.dot(initial,up))*(1-align)
                    extent.y+=align*0.5*linalg.length(velocity)*info.stretch
                }
            }
            sn,cs:=math.sin(angle),math.cos(angle)
            audit_stamp(&grid,at,(right*cs+up*sn)*extent.x,(up*cs-right*sn)*extent.y,true,front)
        }
    }
    if count<2 {return true}
    slice.sort_by(knots[:count],proc(a,b:Audit_Knot) -> bool {
        return a.id<b.id || a.id==b.id && (a.age<b.age || a.age==b.age && a.slot<b.slot)
    })
    for i in 1..<count {
        a,b:=knots[i-1],knots[i]
        if a.id!=b.id {continue}
        for &grid in grids {audit_strip(&grid,a.at,b.at,(a.radius+b.radius)*0.5)}
    }
    return true
}

@(private)
audit_strip :: proc(grid:^Audit_Grid,a,b:[3]f32,radius:f32) {
    mid:=(a+b)*0.5
    side:=linalg.cross(b-a,grid.view.position-mid)
    if linalg.length(side)>0 {audit_stamp(grid,mid,linalg.normalize(side)*radius,(b-a)*0.5,false,0)}
}

// Project the two half axes of a disc or strip. A pixel belongs to the
// emitter once, even where particles of several layers overlap.
@(private)
audit_stamp :: proc(g:^Audit_Grid,at,right,up:[3]f32,disc:bool,front:f32) {
    center,z,ahead:=core.view_project(g.view,at)
    if !ahead {return}
    // Project the receding ends so that an axis crossing the eye still
    // contributes its visible part. inv_w below undoes the perspective divide.
    forward:=core.view_forward(g.view)
    x,dx,ok_x:=core.view_project(g.view,at+(right if linalg.dot(right,forward)>=0 else -right))
    y,dy,ok_y:=core.view_project(g.view,at+(up if linalg.dot(up,forward)>=0 else -up))
    if !ok_x || !ok_y {return}
    slope:=[2]f32{}
    if g.view.projection==.Perspective {slope={(dx-z)/z,(dy-z)/z}}
    u,v:=(x-center)*(1+slope.x),(y-center)*(1+slope.y)
    det:=u.x*v.y-u.y*v.x
    if !(abs(det)>0 && abs(det)<max(f32)) {return}
    reach:=[2]f32{abs(u.x)+abs(v.x),abs(u.y)+abs(v.y)}
    reach/=max(1-slope.x-slope.y,1e-6)
    low,high:=center-reach,center+reach
    x0,x1:=int(clamp(low.x,0,g.view.size.x)),int(clamp(high.x+1,0,g.view.size.x))
    y0,y1:=int(clamp(low.y,0,g.view.size.y)),int(clamp(high.y+1,0,g.view.size.y))
    for row in y0..<y1 {
        for col in x0..<x1 {
            i:=row*g.width+col
            cell:=&g.cells[i]
            if cell.layer==g.layer && cell.row==g.row && g.channel in cell.channels {continue}
            delta:=[2]f32{f32(col)+0.5,f32(row)+0.5}-center
            a,b:=(delta.x*v.y-delta.y*v.x)/det,(delta.y*u.x-delta.x*u.y)/det
            inv_w:=1-a*slope.x-b*slope.y
            if !(inv_w>0) || abs(a)>inv_w || abs(b)>inv_w || disc && a*a+b*b>inv_w*inv_w {continue}
            depth:=z+(a*(dx-z)+b*(dy-z))/inv_w
            if depth<g.view.near || g.view.far>0 && depth-front>g.view.far || depth-front>g.depth[i] {continue}
            if cell.row!=g.row {
                cell^={row=g.row}
                g.covered+=1
            }
            if cell.layer!=g.layer {cell.layer=g.layer;g.layer_pixels+=1}
            if g.channel not_in cell.channels {
                cell.channels+={g.channel}
                g.counts[g.channel]+=1
            }
        }
    }
}
