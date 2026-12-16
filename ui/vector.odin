package ui

import "base:runtime"
import "core:math"
import "core:strconv"
import "mirai:std/geom"
import uf "mirai:std/ui_format"

// The tree owns the flattened subpaths and triangle indices. Drawing only maps
// view coordinates onto the current rectangle, including at fractional DPI.
Vector :: struct {
    view:[2]f32,
    stroke:f32,
    clipped:bool,
    outward:[dynamic][2]f32, // miter per fill vertex in units of the feather radius
    points:[dynamic][2]f32,
    contours:[dynamic]Vector_Contour,
    indices:[dynamic]u32,
}

@(private)
Vector_Contour :: struct {first,count:int,closed:bool}

@(private)
vector_free :: proc(v:^Vector) {
    delete(v.outward)
    delete(v.points)
    delete(v.contours)
    delete(v.indices)
}

@(private)
vector_space :: proc(s:string) -> string {
    for i in 0..<len(s) {
        switch s[i] {
        case ' ','\t','\n','\r':
        case: return s[i:]
        }
    }
    return ""
}

@(private)
vector_number :: proc(rest:^string,comma,flag:bool) -> (value:f32,ok:bool) {
    s:=vector_space(rest^)
    if comma && len(s)>0 && s[0]==',' {s=vector_space(s[1:])}
    if flag {
        if len(s)==0 || s[0]!='0' && s[0]!='1' {return}
        rest^=s[1:]
        return f32(s[0]-'0'),true
    }
    i,digits:=0,0
    if i<len(s) && (s[i]=='+' || s[i]=='-') {i+=1}
    for i<len(s) && s[i]>='0' && s[i]<='9' {i+=1;digits+=1}
    if i<len(s) && s[i]=='.' {
        i+=1
        for i<len(s) && s[i]>='0' && s[i]<='9' {i+=1;digits+=1}
    }
    if digits==0 {return}
    if i<len(s) && (s[i]=='e' || s[i]=='E') {
        i+=1
        if i<len(s) && (s[i]=='+' || s[i]=='-') {i+=1}
        start:=i
        for i<len(s) && s[i]>='0' && s[i]<='9' {i+=1}
        if i==start {return}
    }
    if i>32 {return}
    value=strconv.parse_f32(s[:i]) or_return
    rest^=s[i:]
    return value,abs(value)<=1e6
}

@(private)
vector_point :: proc(v:^Vector,p:[2]f32) -> bool {
    if !(abs(p.x)<=1e6 && abs(p.y)<=1e6) {return false}
    c:=&v.contours[len(v.contours)-1]
    if c.count>0 && v.points[len(v.points)-1]==p {return true}
    if len(v.points)>=4096 {return false}
    // line_join limits a stroke miter to one full stroke width.
    v.clipped||=min(p.x,p.y,v.view.x-p.x,v.view.y-p.y)<v.stroke
    if _,err:=append(&v.points,p);err!=nil {return false}
    c.count+=1
    return true
}

// A quarter pixel at a 64 px design size.
@(private)
vector_tolerance :: proc(v:^Vector) -> f32 {return max(v.view.x,v.view.y)/256}

// Bound the chord error by the two second differences. Degree elevation
// lets quadratic segments share the same subdivision and tolerance.
@(private)
vector_curve :: proc(v:^Vector,a,b,c,d:[2]f32,depth:int) -> bool {
    u,w:=a-2*b+c,b-2*c+d
    if max(abs(u.x),abs(u.y),abs(w.x),abs(w.y))<=vector_tolerance(v) {
        return vector_point(v,d)
    }
    if depth>=14 {return false}
    ab,bc,cd:=(a+b)*0.5,(b+c)*0.5,(c+d)*0.5
    left,right:=(ab+bc)*0.5,(bc+cd)*0.5
    mid:=(left+right)*0.5
    return vector_curve(v,a,ab,left,mid,depth+1) && vector_curve(v,mid,right,cd,d,depth+1)
}

// Rotate the half chord into the unit circle of the ellipse. If it cannot
// fit, scale both radii equally. The two flags choose the center and sweep.
@(private)
vector_arc :: proc(v:^Vector,a,b:[2]f32,args:[7]f32) -> bool {
    if a==b {return true}
    radii:=[2]f64{abs(f64(args[0])),abs(f64(args[1]))}
    if radii.x==0 || radii.y==0 {return vector_point(v,b)}
    angle:=f64(args[2])*math.PI/180
    x:=[2]f64{math.cos(angle),math.sin(angle)}
    y:=[2]f64{-x.y,x.x}
    half:=(([2]f64)(a)-([2]f64)(b))*0.5
    chord:=[2]f64{half.x*x.x+half.y*x.y,half.x*y.x+half.y*y.y}/radii
    length2:=chord.x*chord.x+chord.y*chord.y
    if length2>1 {
        radii*=math.sqrt(length2)
        chord/=math.sqrt(length2)
        length2=1
    }
    offset:=[2]f64{chord.y,-chord.x}*math.sqrt((1-length2)/length2)
    if args[3]==args[4] {offset= -offset}
    start,end:=chord-offset,-chord-offset
    from:=math.atan2(start.y,start.x)
    sweep:=math.atan2(end.y,end.x)-from
    if args[4]!=0 && sweep<0 {sweep+=math.TAU}
    if args[4]==0 && sweep>0 {sweep-=math.TAU}
    step:=min(math.PI/2,math.sqrt(8*f64(vector_tolerance(v))/max(radii.x,radii.y)))
    segments:=math.ceil(abs(sweep)/step)
    if !(segments<=f64(4096-len(v.points))) {return false}
    for i in 1..<int(segments) {
        t:=from+sweep*f64(i)/segments
        delta:=([2]f64{math.cos(t),math.sin(t)}-start)*radii
        if !vector_point(v,([2]f32)(([2]f64)(a)+x*delta.x+y*delta.y)) {return false}
    }
    return vector_point(v,b)
}

@(private)
vector_fringe :: proc(v:^Vector) -> bool {
    if resize(&v.outward,len(v.points))!=nil {return false}
    // Holes keep the winding of the triangles around them. An isolated
    // clockwise outline instead has clockwise triangles of its own.
    for i:=0;i<len(v.indices);i+=3 {
        tri:=v.indices[i:][:3]
        a:=v.points[tri[0]]
        b,c:=v.points[tri[1]]-a,v.points[tri[2]]-a
        if b.x*c.y<b.y*c.x {for j in tri {v.outward[j].x=1}}
    }
    for c in v.contours {
        points:=v.points[c.first:][:c.count]
        normals:=v.outward[c.first:][:c.count]
        sign:=f32(-1)
        for n in normals {if n.x>0 {sign=1;break}}
        vector_normals(points,normals,sign)
    }
    return true
}

@(private)
vector_normals :: proc(points,normals:[][2]f32,sign:f32) {
    prev:=line_normal(points[0]-points[len(points)-1])
    for p,i in points {
        next:=line_normal(points[(i+1)%len(points)]-p)
        normals[i]=sign*line_join(prev,next)
        prev=next
    }
}

@(private)
vector_finish :: proc(v:^Vector) {
    if len(v.contours)==0 {return}
    c:=&v.contours[len(v.contours)-1]
    if c.count>2 && v.points[c.first]==v.points[len(v.points)-1] {
        pop(&v.points)
        c.count-=1
        c.closed=true
    }
}

@(private)
vector_parse :: proc(v:^Vector,spec:uf.Vector_Path,text:[]u8,a:runtime.Allocator) -> (ok:bool) {
    if !uf.vector_valid(spec,len(text)) || spec.path.length==0 {return}
    v.view,v.stroke=spec.view,spec.stroke
    v.points.allocator,v.contours.allocator,v.indices.allocator=a,a,a
    rest:=tree_string(text,spec.path)
    v.outward.allocator=a
    command,previous:u8
    control:[2]f32
    pen:=[2]f32{}-spec.origin
    for {
        rest=vector_space(rest)
        if rest=="" {break}
        code:=rest[0]
        explicit:=code>='A' && code<='Z' || code>='a' && code<='z'
        if explicit {command=code;rest=rest[1:]}
        lower:=command | 32
        if lower!='m' && len(v.contours)==0 {return}
        count:=2
        switch lower {
        case 'm','l','t':
        case 'h','v': count=1
        case 'c': count=6
        case 'q','s': count=4
        case 'a': count=7
        case 'z':
            contour:=&v.contours[len(v.contours)-1]
            if contour.closed {return}
            contour.closed=true
            pen=v.points[contour.first]
            command,previous=0,0
            continue
        case: return
        }
        coords:[7]f32
        for i in 0..<count {
            coords[i]=vector_number(&rest,!explicit || i>0,lower=='a' && (i==3 || i==4)) or_return
        }
        last:=previous
        previous=lower
        base:=pen if command==lower else -spec.origin
        p:=base+{coords[0],coords[1]}
        if lower=='m' || v.contours[len(v.contours)-1].closed {
            vector_finish(v)
            if _,e:=append(&v.contours,Vector_Contour{first=len(v.points)});e!=nil {return}
            if lower!='m' && !vector_point(v,pen) {return}
        }
        switch lower {
        case 'm': command='l' if command==lower else 'L'
        case 'h': p.y=pen.y
        case 'v': p={pen.x,base.y+coords[0]}
        case 'a':
            p=base+{coords[5],coords[6]}
            if !vector_arc(v,pen,p,coords) {return}
            pen=p
            continue
        case 'q','t','c','s':
            b,c,d:=p,base+[2]f32{coords[2],coords[3]},base+[2]f32{coords[4],coords[5]}
            if lower=='q' || lower=='t' {
                if lower=='t' {
                    c=p
                    b=2*pen-control if last=='q' || last=='t' else pen
                }
                control=b
                b,c,d=(pen+2*b)/3,(c+2*b)/3,c
            } else {
                if lower=='s' {
                    d,c=c,b
                    b=2*pen-control if last=='c' || last=='s' else pen
                }
                control=c
            }
            if !vector_curve(v,pen,b,c,d,0) {return}
            pen=d
            continue
        }
        if !vector_point(v,p) {return}
        pen=p
    }
    if len(v.contours)==0 {return}
    sizes:[2048]int
    if len(v.contours)>len(sizes) {return}
    vector_finish(v)
    for c,i in v.contours {
        if c.count<2 || spec.fill && c.count<3 {return}
        sizes[i]=c.count
    }
    if !spec.fill {return true}
    return geom.polygon_triangulate(v.points[:],sizes[:len(v.contours)],&v.indices,.Orientation)>0 &&
           vector_fringe(v)
}
