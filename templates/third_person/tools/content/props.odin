package main

import "core:math"
import "mirai:asset"
import "mirai:cook/content"
import "mirai:std/base"
import "mirai:std/geom"

// The props of the islands: a few shapes each, painted, with cut facets.

GRASS :: geom.Vec4{0.13,0.40,0.07,1}
EARTH :: geom.Vec4{0.30,0.15,0.08,1}
STONE :: geom.Vec4{0.26,0.24,0.32,1}
WOOD :: geom.Vec4{0.22,0.11,0.05,1}
GOLD :: geom.Vec4{1.0,0.48,0.03,1}

buffer :: proc() -> (m:geom.Mesh_Buffer) {
    geom.mesh_buffer_init(&m,context.temp_allocator)
    return
}

// A closed outline of points around the origin, from radius in to out: a star, or a disc when equal.
outline :: proc(points:int,outer,inner:f32) -> []geom.Vec2 {
    out:=make([]geom.Vec2,points,context.temp_allocator)
    for &p,i in out {
        angle:=f32(i)/f32(points)*math.TAU+math.PI/2
        p=geom.Vec2{math.cos(angle),math.sin(angle)}*(i%2==0?outer:inner)
    }
    return out
}

write_props :: proc(w:^content.Writer) {
    painted:=asset.MATERIAL_DEFAULTS
    painted.stylized.enabled,painted.stylized.softness,painted.stylized.shade=true,0.25,{0.85,0.85,1.0}
    paint:=content.material_write(w,"level/painted.mat",painted)
    write :: proc(w:^content.Writer,name:string,m:^geom.Mesh_Buffer,paint:base.Asset_Id) {
        geom.mesh_buffer_flatten(m)
        content.mesh(w,name,m,paint)
    }

    // An island one meter in radius with its top at 0: the scene scales it across and in depth.
    m:=buffer()
    geom.lathe_build(&m,{{0,-1},{0.22,-0.82},{0.5,-0.5},{0.72,-0.3},{0.93,-0.12}},14)
    geom.mesh_buffer_paint(&m,EARTH)
    geom.lathe_build(&m,{{0.93,-0.13},{1.0,-0.08},{1.0,-0.015},{0.97,0}},14)
    geom.mesh_buffer_paint(&m,GRASS)
    write(w,"assets/level/island.mesh",&m,paint)

    m=buffer()
    geom.tube_build(&m,{{0,0,0},{0.1,0.8,0},{0,1.6,0}},{0.18,0.1},6,3)
    geom.mesh_buffer_paint(&m,WOOD)
    for i in 0..<3 {
        first:=len(m.positions)
        geom.cone_build(&m,1.15-f32(i)*0.28,1.3,8)
        geom.mesh_buffer_place(&m,first,{0,1.7+f32(i)*0.75,0},f32(i)*0.07)
        geom.mesh_buffer_paint(&m,{0.04+f32(i)*0.03,0.22+f32(i)*0.07,0.08,1})
    }
    write(w,"assets/level/tree.mesh",&m,paint)

    m=buffer()
    geom.blob_build(&m,{0.8,0.6,0.7},1,0.3,7)
    geom.mesh_buffer_place(&m,0,{0,0.35,0})
    geom.mesh_buffer_paint(&m,STONE)
    write(w,"assets/level/rock.mesh",&m,paint)

    // A cloud one meter in radius: three lumps, flat below.
    m=buffer()
    for at,i in ([3]geom.Vec3{{0,0.1,0},{-0.62,0,0.12},{0.6,-0.02,-0.1}}) {
        first:=len(m.positions)
        size:=f32(0.62)-f32(i)*0.08
        geom.blob_build(&m,{size,size,size},2,0.12,u32(i+1))
        geom.mesh_buffer_place(&m,first,at)
    }
    write(w,"assets/level/cloud.mesh",&m,paint)

    m=buffer()
    geom.fan_build(&m,{0,0,0},9,{length=0.45,width=0.09,rise=0.3,droop=0.12,belly=0.3,fold=0.02},seed=3)
    geom.mesh_buffer_paint(&m,{0.22,0.52,0.08,1})
    content.mesh(w,"assets/level/tuft.mesh",&m,paint)

    m=buffer()
    geom.extrude_build(&m,outline(16,0.32,0.32),0.1)
    geom.mesh_buffer_paint(&m,GOLD)
    geom.extrude_build(&m,outline(16,0.2,0.2),0.14)
    geom.mesh_buffer_paint(&m,{1.0,0.68,0.14,1})
    write(w,"assets/level/coin.mesh",&m,paint)

    m=buffer()
    geom.extrude_build(&m,outline(10,0.9,0.42),0.25)
    geom.mesh_buffer_paint(&m,GOLD)
    write(w,"assets/level/star.mesh",&m,paint)

    m=buffer()
    geom.lathe_build(&m,{{0.35,0},{0.3,0.15},{0.06,0.2},{0.05,3.1},{0.1,3.2},{0,3.3}},8)
    geom.mesh_buffer_paint(&m,{0.92,0.90,0.86,1})
    write(w,"assets/level/pole.mesh",&m,paint)

    m=buffer()
    geom.extrude_build(&m,{{0.05,-0.4},{1.1,0},{0.05,0.4}},0.06)
    geom.mesh_buffer_paint(&m,{0.02,0.32,0.72,1})
    write(w,"assets/level/flag.mesh",&m,paint)
}
