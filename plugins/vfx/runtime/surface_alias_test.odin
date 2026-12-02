package vfx

import "core:testing"

@(test)
surface_alias_columns_preserve_triangle_area_proportions :: proc(t:^testing.T) {
    wide:=make([]f64,1<<17,context.temp_allocator)
    for &area,i in wide {area=f64(i%11)}
    wide[len(wide)-1]=1e7
    for weights in ([4][]f64{{2},{0,0},{0,1e-4,1,100,1e4,0},wide}) {
        areas:=make([]f64,len(weights),context.temp_allocator)
        table:=make([]Surface_Alias,len(weights),context.temp_allocator)
        copy(areas,weights)
        if !testing.expect(t,surface_alias_build(areas,table,context.temp_allocator)) {return}
        total:f64
        for weight in weights {total+=weight}
        // Integrate every column over all possible 32-bit coins.
        mass:=make([]f64,len(table),context.temp_allocator)
        for entry,column in table {
            if total==0 {
                testing.expect_value(t,entry,Surface_Alias{alias=max(u32)})
                continue
            }
            if !testing.expect(t,int(entry.alias)<len(mass)) {return}
            p:=f64(entry.threshold)/SURFACE_ALIAS_SCALE
            mass[column]+=p
            mass[entry.alias]+=1-p
        }
        if total==0 {continue}
        variation:f64
        for actual,i in mass {
            expected:=weights[i]/total
            actual:=actual/f64(len(mass))
            variation+=abs(actual-expected)*.5
            if expected==0 && actual!=0 {testing.expect(t,false,"zero-area primitive has mass");break}
            if expected>0 && actual<=0 {testing.expect(t,false,"positive-area primitive lost its mass");break}
        }
        testing.expectf(t,variation<1e-9,"%d columns: total variation %.12f",len(mass),variation)
    }
}
