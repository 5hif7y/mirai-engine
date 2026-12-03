package vfx

import "core:math"
import "core:mem"
import erender "mirai:engine/render"

@(private)
Surface_Alias :: struct {threshold,alias:u32}

@(private)
SURFACE_ALIAS_SCALE :: 4294967296.0

// Walker alias columns. Choosing a column and a 32-bit coin gives each primitive
// its share of the total area. The input weights are used as scratch.
@(private)
surface_alias_build :: proc(areas:[]f64,table:[]Surface_Alias,allocator:mem.Allocator) -> bool {
    if len(areas)==0 || len(areas)!=len(table) || len(areas)>=int(max(u32)) {return false}
    total:f64
    largest:=0
    for area,i in areas {
        if area<0 || math.is_nan(area) || math.is_inf(area) {return false}
        total+=area
        if area>areas[largest] {largest=i}
    }
    if math.is_inf(total) {return false}
    if total==0 {
        for &entry in table {entry={alias=max(u32)}}
        return true
    }
    work,e:=make([]u32,len(areas),allocator)
    if e!=nil {return false}
    defer delete(work,allocator)
    small,large:=0,len(work)
    for &area,i in areas {
        area=(area/total)*f64(len(areas))
        if area<1 {
            work[small]=u32(i)
            small+=1
        } else {
            large-=1
            work[large]=u32(i)
        }
    }
    for small>0 && large<len(work) {
        small-=1
        column,donor:=work[small],work[large]
        large+=1
        table[column]={u32(areas[column]*SURFACE_ALIAS_SCALE),donor}
        areas[donor]-=1-areas[column]
        if areas[donor]<1 {
            work[small]=donor
            small+=1
        } else {
            large-=1
            work[large]=donor
        }
    }
    for column in work[large:] {table[column]={alias=column}}
    for column in work[:small] {
        table[column]={alias=column if areas[column]>0 else u32(largest)}
    }
    return true
}

@(private)
surface_alias_refresh :: proc(s:^Surfaces,entry:^Surface_Entry,pass:^erender.Pass,revision:u64) -> bool {
    allocator:=s.entries.allocator
    if len(entry.alias)==0 {
        table,e:=make([]Surface_Alias,int(entry.count),allocator)
        if e!=nil {return false}
        entry.alias=table
    }
    areas,e:=make([]f64,int(entry.count),allocator)
    if e!=nil {return false}
    defer delete(areas,allocator)
    if !erender.pass_mesh_primitive_areas(pass,entry.mesh,areas) ||
        !surface_alias_build(areas,entry.alias,allocator) {return false}
    entry.revision,entry.built=revision,false
    return true
}
