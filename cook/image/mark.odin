package image

import "base:runtime"
import "core:c"
import "core:encoding/endian"
import "core:math"
import stbi "vendor:stb/image"

MARK_ARM :: [4]u8{119,66,255,255}
MARK_STAR :: [4]u8{255,255,255,255}
MARK_TILE :: [4]u8{0,0,0,255} // behind the mark in the icon, as in its artwork
MARK_ICON_SCALE :: f32(0.84)  // of the mark on its tile
MARK_ICON_SIZE :: 128         // pixels of a side of the window icon

// The mark of Mirai, traced from its artwork: its points on a square of 16
// units centered at 0, the triangles that fill it and the closed outlines of
// its parts.
MARK_SHAPE_POINTS :: [168][2]f32{
    {-0.400,3.608},{-0.288,4.144},{-0.176,4.944},{-0.064,6.312},{0.008,6.360},{0.056,6.320},{0.168,4.944},{0.328,3.872},
    {-0.040,3.760},{-5.776,0.176},{-5.760,0.248},{-5.672,0.344},{-5.176,0.728},{-4.136,1.400},{-3.264,1.896},{-1.936,2.560},
    {-1.792,2.600},{-1.472,2.760},{-1.328,2.792},{-0.808,3.040},{0.064,3.392},{1.496,3.864},{2.088,4.000},{2.256,4.064},
    {3.112,4.240},{3.480,4.280},{3.712,4.344},{4.080,4.376},{4.272,4.424},{5.080,4.464},{5.928,4.424},{6.304,4.328},
    {6.552,4.216},{6.792,4.056},{6.976,3.744},{7.080,3.472},{7.080,3.296},{6.992,2.976},{6.888,2.760},{6.608,2.368},
    {5.896,1.640},{5.472,1.304},{5.120,1.144},{4.976,1.136},{4.904,1.184},{4.936,1.336},{5.016,1.496},{5.072,1.808},
    {5.008,2.104},{4.864,2.376},{4.528,2.600},{4.208,2.720},{3.776,2.824},{2.896,2.848},{2.192,2.816},{1.880,2.752},
    {1.456,2.712},{1.240,2.648},{0.936,2.608},{0.376,2.456},{0.128,2.424},{-0.048,2.352},{-1.152,2.040},{-2.264,1.648},
    {-2.584,1.496},{-2.736,1.456},{-3.424,1.168},{-4.160,0.824},{-5.328,0.224},{-5.664,0.128},{-5.744,0.136},{1.320,-2.320},
    {1.688,-1.640},{2.024,-1.264},{2.528,-1.016},{3.320,-0.712},{3.848,-0.472},{4.432,-0.168},{4.584,-0.120},{4.720,-0.016},
    {5.224,0.240},{5.632,0.376},{5.712,0.384},{5.768,0.352},{5.736,0.240},{5.496,0.032},{4.840,-0.440},{4.256,-0.816},
    {2.952,-1.552},{2.752,-1.632},{2.152,-1.952},{-7.104,-2.920},{-7.056,-2.592},{-6.928,-2.320},{-6.768,-2.064},{-6.352,-1.560},
    {-5.544,-0.848},{-5.384,-0.744},{-5.200,-0.672},{-5.024,-0.648},{-4.944,-0.680},{-4.936,-0.776},{-5.024,-0.960},{-5.112,-1.368},
    {-4.992,-1.728},{-4.808,-1.952},{-4.464,-2.152},{-4.000,-2.288},{-3.624,-2.352},{-2.856,-2.368},{-2.400,-2.344},{-1.400,-2.176},
    {-1.232,-2.504},{-0.976,-3.192},{-1.568,-3.384},{-1.768,-3.416},{-2.272,-3.568},{-3.200,-3.760},{-4.520,-3.944},{-5.528,-3.960},
    {-5.856,-3.936},{-6.264,-3.848},{-6.664,-3.656},{-6.848,-3.520},{-6.944,-3.400},{-7.080,-3.072},{0.000,-6.368},{-0.064,-6.328},
    {-0.184,-4.880},{-0.376,-3.704},{-0.624,-2.816},{-0.912,-2.128},{-1.344,-1.352},{-1.848,-0.816},{-2.304,-0.464},{-2.704,-0.264},
    {-3.208,-0.120},{-3.256,-0.080},{-3.280,0.008},{-3.208,0.112},{-2.864,0.200},{-2.552,0.320},{-2.032,0.648},{-1.616,1.040},
    {-1.344,1.344},{-1.144,1.696},{-1.088,1.648},{0.216,2.048},{0.880,2.184},{1.336,1.344},{1.840,0.808},{2.296,0.456},
    {2.696,0.256},{3.200,0.112},{3.248,0.072},{3.272,-0.016},{3.200,-0.120},{2.880,-0.200},{2.480,-0.360},{1.976,-0.696},
    {1.336,-1.352},{1.008,-1.928},{0.784,-2.392},{0.600,-2.856},{0.376,-3.664},{0.248,-4.344},{0.160,-5.016},{0.056,-6.320},
}
MARK_SHAPE_TRIANGLES :: [474]u16{
    1,0,8,1,8,7,1,7,6,1,6,5,5,4,3,5,3,2,5,2,1,10,9,70,
    10,70,69,10,69,68,10,68,67,10,67,66,10,66,65,65,64,63,62,61,60,60,59,58,
    58,57,56,56,55,54,46,45,44,46,44,43,46,43,42,46,42,41,46,41,40,46,40,39,
    46,39,38,46,38,37,46,37,36,46,36,35,46,35,34,46,34,33,46,33,32,46,32,31,
    46,31,30,30,29,28,30,28,27,30,27,26,30,26,25,30,25,24,30,24,23,30,23,22,
    30,22,21,30,21,20,30,20,19,30,19,18,18,17,16,16,15,14,16,14,13,16,13,12,
    16,12,11,16,11,10,16,10,65,16,65,63,16,63,62,16,62,60,16,60,58,16,58,56,
    16,56,54,47,46,30,30,18,16,30,16,54,30,54,53,30,53,52,30,52,51,30,51,50,
    30,50,49,30,49,48,30,48,47,72,71,90,72,90,89,72,89,88,72,88,87,72,87,86,
    72,86,85,72,85,84,72,84,83,72,83,82,72,82,81,81,80,79,81,79,78,78,77,76,
    75,74,73,75,73,72,72,81,78,72,78,76,72,76,75,92,91,125,92,125,124,92,124,123,
    92,123,122,92,122,121,92,121,120,92,120,119,92,119,118,92,118,117,92,117,116,92,116,115,
    92,115,114,92,114,113,92,113,112,112,111,110,112,110,109,112,109,108,102,101,100,102,100,99,
    102,99,98,102,98,97,102,97,96,102,96,95,102,95,94,102,94,93,102,93,92,92,112,108,
    92,108,107,92,107,106,92,106,105,92,105,104,92,104,103,92,103,102,127,126,167,127,167,166,
    127,166,165,157,156,155,157,155,154,157,154,153,157,153,152,157,152,151,157,151,150,149,148,147,
    149,147,146,146,145,144,140,139,138,140,138,137,140,137,136,140,136,135,140,135,134,140,134,133,
    128,127,165,128,165,164,128,164,163,158,157,150,158,150,149,158,149,146,158,146,144,158,144,143,
    158,143,142,158,142,141,158,141,140,158,140,133,158,133,132,158,132,131,129,128,163,129,163,162,
    129,162,161,129,161,160,159,158,131,159,131,130,130,129,160,130,160,159,
}
MARK_SHAPE_OUTLINES :: [5][2]u16{{0,9},{9,62},{71,20},{91,35},{126,42}}

// Whether a point belongs to the star: the first outline is the needle under
// the lower arm and the last the star; those between are the arms.
mark_shape_star :: proc(point:u16) -> bool {
    outlines:=MARK_SHAPE_OUTLINES
    return point<outlines[1][0] || point>=outlines[len(outlines)-1][0]
}

// The mark as size squared RGBA pixels, supersampled on a dark tile with
// round corners so the white star reads on light surfaces as well.
mark_icon_pixels :: proc(size:=MARK_ICON_SIZE,allocator:=context.allocator) -> []u8 {
    if size<=0 || size>2048 {return nil}
    samples:=4 if size<=256 else 2
    side:=size*samples
    radius:=f32(side)*0.22
    Layer :: enum u8 {None,Tile,Arm,Star}
    layers,error:=make([]Layer,side*side,context.temp_allocator)
    if error!=nil {return nil}
    for y in 0..<side {
        for x in 0..<side {
            q:=[2]f32{f32(x)+0.5,f32(y)+0.5}
            corner:=[2]f32{clamp(q.x,radius,f32(side)-radius),clamp(q.y,radius,f32(side)-radius)}
            d:=q-corner
            if d.x*d.x+d.y*d.y<=radius*radius {layers[y*side+x]=.Tile}
        }
    }
    points:=MARK_SHAPE_POINTS
    triangles:=MARK_SHAPE_TRIANGLES
    unit:=f32(side)/16*MARK_ICON_SCALE
    half:=f32(side)*0.5
    for i:=0;i+2<len(triangles);i+=3 {
        p:[3][2]f32
        for k in 0..<3 {p[k]=half+points[triangles[i+k]]*unit}
        layer:=Layer.Star if mark_shape_star(triangles[i]) else .Arm
        x0:=max(int(min(p[0].x,p[1].x,p[2].x)),0)
        y0:=max(int(min(p[0].y,p[1].y,p[2].y)),0)
        x1:=min(int(max(p[0].x,p[1].x,p[2].x))+1,side)
        y1:=min(int(max(p[0].y,p[1].y,p[2].y))+1,side)
        for y in y0..<y1 {
            for x in x0..<x1 {
                if mark_inside(p,{f32(x)+0.5,f32(y)+0.5}) {layers[y*side+x]=layer}
            }
        }
    }
    pixels,pe:=make([]u8,size*size*4,allocator)
    if pe!=nil {return nil}
    inv_samples:=f32(1)/f32(samples*samples)
    for py in 0..<size {
        for px in 0..<size {
            sum:[4]f32
            for sy in 0..<samples {
                for sx in 0..<samples {
                    color:[4]u8
                    switch layers[(py*samples+sy)*side+px*samples+sx] {
                    case .None:
                    case .Tile: color=MARK_TILE
                    case .Arm: color=MARK_ARM
                    case .Star: color=MARK_STAR
                    }
                    a:=f32(color[3])
                    sum+={f32(color[0])*a,f32(color[1])*a,f32(color[2])*a,a}
                }
            }
            p:=pixels[(py*size+px)*4:]
            if sum[3]>0 {for i in 0..<3 {p[i]=u8(math.round(sum[i]/sum[3]))}}
            p[3]=u8(math.round(sum[3]*inv_samples))
        }
    }
    return pixels
}

@(private="file")
mark_inside :: proc(p:[3][2]f32,q:[2]f32) -> bool {
    edge :: proc(a,b,q:[2]f32) -> f32 {return (b.x-a.x)*(q.y-a.y)-(b.y-a.y)*(q.x-a.x)}
    e0,e1,e2:=edge(p[0],p[1],q),edge(p[1],p[2],q),edge(p[2],p[0],q)
    return (e0>=0 && e1>=0 && e2>=0) || (e0<=0 && e1<=0 && e2<=0)
}

@(private="file")
Png_Buffer :: struct {
    out:^[dynamic]u8,
    allocator:runtime.Allocator,
    failed:bool,
}

@(private="file")
png_write_callback :: proc "c" (ctx:rawptr,data:rawptr,size:c.int) {
    if ctx==nil || data==nil || size<=0 {return}
    b:=(^Png_Buffer)(ctx)
    if b.failed {return}
    context=runtime.default_context()
    context.allocator=b.allocator
    if _,err:=append(b.out,..([^]u8)(data)[:int(size)]);err!=nil {b.failed=true}
}

@(private="file")
mark_icon_png :: proc(size:int,allocator:=context.temp_allocator) -> ([]u8,bool) {
    pixels:=mark_icon_pixels(size,context.temp_allocator)
    if len(pixels)==0 {return nil,false}
    out,err:=make([dynamic]u8,0,size*size/2,allocator)
    if err!=nil {return nil,false}
    buf:=Png_Buffer{out=&out,allocator=allocator}
    ok:=stbi.write_png_to_func(png_write_callback,&buf,c.int(size),c.int(size),4,raw_data(pixels),c.ptrdiff_t(size*4))
    if ok==0 || buf.failed || len(out)==0 {return nil,false}
    return out[:],true
}

// Encodes the Mirai mark as a macOS .icns container carrying PNG icons for
// 128, 256, 512 and 1024 px (standard and @2x Retina slots).
mark_icns :: proc(allocator:=context.allocator) -> ([]u8,bool) {
    sizes :: [4]int{128,256,512,1024}
    Slot :: struct {tag:string,index:int}
    slots :: [6]Slot{{"ic07",0},{"ic08",1},{"ic13",1},{"ic09",2},{"ic14",2},{"ic10",3}}
    pngs:[len(sizes)][]u8
    for size,i in sizes {
        data,ok:=mark_icon_png(size,context.temp_allocator)
        if !ok {return nil,false}
        pngs[i]=data
    }
    total:=8
    for slot in slots {total+=8+len(pngs[slot.index])}
    out,err:=make([]u8,total,allocator)
    if err!=nil {return nil,false}
    copy(out[:4],"icns")
    endian.put_u32(out[4:8],.Big,u32(total))
    at:=8
    for slot in slots {
        data:=pngs[slot.index]
        copy(out[at:at+4],slot.tag)
        endian.put_u32(out[at+4:at+8],.Big,u32(8+len(data)))
        copy(out[at+8:],data)
        at+=8+len(data)
    }
    return out,true
}
