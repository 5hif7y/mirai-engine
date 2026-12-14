package ui

import "base:runtime"
import "core:strconv"
import "mirai:std/geom"
import uf "mirai:std/ui_format"

// The tree owns the flattened subpaths and triangle indices. Drawing only maps
// view coordinates onto the current rectangle, including at fractional DPI.
Vector :: struct {
    view:[2]f32,
    stroke:f32,
    points:[dynamic][2]f32,
    contours:[dynamic]Vector_Contour,
    indices:[dynamic]u32,
}

@(private)
Vector_Contour :: struct {first,count:int,closed:bool}

@(private)
vector_free :: proc(v:^Vector) {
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
vector_number :: proc(rest:^string,comma:bool) -> (value:f32,ok:bool) {
    s:=vector_space(rest^)
    if comma && len(s)>0 && s[0]==',' {s=vector_space(s[1:])}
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
    if len(v.points)>=4096 || abs(p.x)>1e6 || abs(p.y)>1e6 {return false}
    if _,err:=append(&v.points,p);err!=nil {return false}
    v.contours[len(v.contours)-1].count+=1
    return true
}

// Bound the chord error by the two second differences. Degree elevation
// lets quadratic segments share the same subdivision and tolerance.
@(private)
vector_curve :: proc(v:^Vector,a,b,c,d:[2]f32,depth:int) -> bool {
    u,w:=a-2*b+c,b-2*c+d
    if max(abs(u.x),abs(u.y),abs(w.x),abs(w.y))<=min(v.view.x,v.view.y)/4096 {
        return vector_point(v,d)
    }
    if depth>=14 {return false}
    ab,bc,cd:=(a+b)*0.5,(b+c)*0.5,(c+d)*0.5
    left,right:=(ab+bc)*0.5,(bc+cd)*0.5
    mid:=(left+right)*0.5
    return vector_curve(v,a,ab,left,mid,depth+1) && vector_curve(v,mid,right,cd,d,depth+1)
}

@(private)
vector_parse :: proc(v:^Vector,spec:uf.Vector_Path,text:[]u8,a:runtime.Allocator) -> (ok:bool) {
    if !uf.vector_valid(spec,len(text)) || spec.path.length==0 {return}
    v.view,v.stroke=spec.view,spec.stroke
    v.points.allocator,v.contours.allocator,v.indices.allocator=a,a,a
    rest:=tree_string(text,spec.path)
    command:u8
    pen:=[2]f32{}-spec.origin
    for {
        rest=vector_space(rest)
        if rest=="" {break}
        code:=rest[0]
        explicit:=code>='A' && code<='Z' || code>='a' && code<='z'
        if explicit {command=code;rest=rest[1:]}
        lower:=command | 32
        if lower!='m' && (len(v.contours)==0 || v.contours[len(v.contours)-1].closed) {return}
        count:=2
        switch lower {
        case 'm','l':
        case 'h','v': count=1
        case 'c': count=6
        case 'q': count=4
        case 'z':
            contour:=&v.contours[len(v.contours)-1]
            contour.closed=true
            pen=v.points[contour.first]
            command=0
            continue
        case: return
        }
        coords:[6]f32
        for i in 0..<count {coords[i]=vector_number(&rest,!explicit || i>0) or_return}
        base:=pen if command==lower else -spec.origin
        p:=base+{coords[0],coords[1]}
        switch lower {
        case 'm':
            if _,e:=append(&v.contours,Vector_Contour{first=len(v.points)});e!=nil {return}
            command='l' if command==lower else 'L'
        case 'h': p.y=pen.y
        case 'v': p={pen.x,base.y+coords[0]}
        case 'q','c':
            b,c,d:=p,base+[2]f32{coords[2],coords[3]},base+[2]f32{coords[4],coords[5]}
            if lower=='q' {b,c,d=(pen+2*p)/3,(c+2*p)/3,c}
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
    for c,i in v.contours {
        if c.count<2 || spec.fill && c.count<3 {return}
        sizes[i]=c.count
    }
    if spec.fill && geom.polygon_triangulate(v.points[:],sizes[:len(v.contours)],&v.indices,.Orientation)==0 {return}
    return true
}
