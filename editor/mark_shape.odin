package editor

import img "mirai:cook/image"
import "mirai:ui"

// The mark over the square of side 16*s centered at c, its arms in arm and
// its star in star: the triangles, and the outlines as hairlines so the edges
// are smooth at any size.
mark_shape_draw :: proc(ctx:^ui.Context,c:[2]f32,s:f32,arm,star:ui.Color) {
    points:=img.MARK_SHAPE_POINTS
    triangles:=img.MARK_SHAPE_TRIANGLES
    for i:=0;i+2<len(triangles);i+=3 {
        color:=star if img.mark_shape_star(triangles[i]) else arm
        ui.draw_triangle(ctx,c+points[triangles[i]]*s,c+points[triangles[i+1]]*s,c+points[triangles[i+2]]*s,color)
    }
    for outline in img.MARK_SHAPE_OUTLINES {
        first,count:=int(outline[0]),int(outline[1])
        color:=star if img.mark_shape_star(outline[0]) else arm
        for k in 0..<count {
            ui.draw_line(ctx,c+points[first+k]*s,c+points[first+(k+1)%count]*s,1,color)
        }
    }
}
