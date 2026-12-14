package editor

import "core:slice"
import "mirai:core"
import ecamera "mirai:engine/camera"
import "mirai:host"
import "mirai:rhi"

// The camera and opaque depth at the resolution of the audit image.
Audit_View :: struct {
    view:core.View,
    width,height:int,
    depth:[]f32,
}

// Furthest opaque sample in each cell. Sky lets anything through, nested
// views mark their depth with its sign.
@(private)
audit_depth :: proc(out:Audit_View,source:[]f32,width,height:int) {
    for y in 0..<out.height {
        y0,y1:=y*height/out.height,((y+1)*height+out.height-1)/out.height
        for x in 0..<out.width {
            x0,x1:=x*width/out.width,((x+1)*width+out.width-1)/out.width
            far:f32
            samples: for sy in y0..<y1 {
                for d in source[sy*width+x0:sy*width+x1] {
                    if d==0 {far=max(f32);break samples}
                    far=max(far,abs(d))
                }
            }
            out.depth[y*out.width+x]=far
        }
    }
}

// Between the game capture and the next frame. Equal-sized split views
// share a target, so only its last writer still has its own depth.
audit_views :: proc(app:^host.App,w:core.World_Ref,width,height:int) -> (views:[]Audit_View,ok:bool) {
    if app==nil || app.renderer==nil || width<=0 || height<=0 {return}
    r:=app.renderer
    view:=core.world_storage_of(w,core.View)
    if view==nil {return nil,true}
    local:=core.world_storage_of(w,ecamera.Local_Views)
    list,err:=make([]Audit_View,max(r.view_count,1),context.temp_allocator)
    if err!=nil {return}
    count:=0
    each: for i in 0..<len(list) {
        t:=&r.main.targets
        grid:=Audit_View{view=view^,width=width,height=height}
        if r.view_count>0 {
            if app.views[i].disabled {continue}
            t=&r.views[i].targets
            for j in i+1..<r.view_count {
                if !app.views[j].disabled && t.linear_depth==r.views[j].targets.linear_depth {continue each}
            }
            if local==nil || i>=len(local.items) {return}
            grid.view=local.items[i]
            grid.width=max(1,width*int(t.output_width)/int(r.window_width))
            grid.height=max(1,height*int(t.output_height)/int(r.window_height))
        }
        grid.view.size={f32(grid.width),f32(grid.height)}
        grid.depth,err=make([]f32,grid.width*grid.height,context.temp_allocator)
        if err!=nil || t.linear_depth==0 {return}
        source,memory:=make([]f32,int(t.width)*int(t.height),app.allocator)
        if memory!=nil {return}
        defer delete(source,app.allocator)
        if !rhi.texture_read(app.device,t.linear_depth,slice.to_bytes(source)) {return}
        audit_depth(grid,source,int(t.width),int(t.height))
        list[count]=grid
        count+=1
    }
    return list[:count],true
}
