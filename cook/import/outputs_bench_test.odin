package importer

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import "mirai:asset"
import "mirai:std/base"
import "mirai:std/jobs"
import "mirai:store"

// A level as a plugin imports one whole: BENCH_MODELS packages given ahead
// (output_model_ahead), each with three textures of BENCH_IMAGES images
// 1024x1024 that the packages share and name after themselves, into a store
// that already holds BENCH_PACKS packs, as a machine's store does. The time of
// the import, the textures written and their bytes. COOK_BENCH=true.
@(test)
bench_a_level_of_packages_that_share_images :: proc(t:^testing.T) {
    if !BENCH {return}
    BENCH_MODELS :: 64
    BENCH_IMAGES :: 12
    BENCH_PACKS :: 400
    SIZE :: 1024
    root,assets,_:=test_assets(t,"bench-level")
    if root=="" {return}
    folder:=fmt.tprintf("%s/machine",root)
    for at in 0..<BENCH_PACKS {
        s,error:=store.open(folder,context.temp_allocator)
        if !testing.expect_value(t,error,store.Error.None) {return}
        data:=fmt.tprintf("pack %d",at)
        address,_:=store.put(&s,transmute([]u8)data)
        store.ref_set(&s,"bench",fmt.tprintf("p%d",at),address)
        store.close(&s)
    }
    s,open_error:=store.open(folder,context.temp_allocator)
    if !testing.expect_value(t,open_error,store.Error.None) {return}
    defer store.close(&s)
    images:[BENCH_IMAGES][]u8
    for &texels,k in images {
        texels=make([]u8,SIZE*SIZE*4,context.temp_allocator)
        rng:=base.rng_make(u64(k+1),7)
        for &texel in texels {texel=u8(base.rng_u64(&rng)>>56)}
    }
    js:jobs.Job_System
    if !testing.expect(t,jobs.system_init(&js,{threads=jobs.THREADS_AUTO,allocator=context.allocator})) {return}
    defer jobs.system_destroy(&js)
    source:=fmt.tprintf("%s/level.map",assets)
    bytes:="a level of packages"
    testing.expect(t,os.write_entire_file(source,bytes)==nil)
    o:Outputs
    options:=Import_Options{store=&s,root=root,documents=assets,worker={system=&js}}
    profile:base.Profile
    if !testing.expect(t,profile_begin(&profile,&options,context.temp_allocator)) {return}
    start:=time.tick_now()
    if error:=outputs_begin(&o,source,"level",u64(len(bytes)),base.hash64(transmute([]u8)bytes),import_version(0),options,allocator=context.temp_allocator);!testing.expectf(t,error.code==.None,"%s",error.message) {return}
    for m in 0..<BENCH_MODELS {
        model:=bench_package(m,images[:],SIZE)
        _,error:=output_model_ahead(&o,&model,context.temp_allocator)
        testing.expectf(t,error.code==.None,"%s",error.message)
    }
    report,end_error:=outputs_end(&o,false,context.temp_allocator)
    took:=time.tick_since(start)
    testing.expectf(t,end_error.code==.None,"%s",end_error.message)
    count,total:=0,0
    for w in report.assets {
        if w.kind!=asset.KIND_TEXTURE {continue}
        count+=1
        total+=w.bytes
    }
    totals,_:=profile_totals(&profile,context.temp_allocator)
    for z in totals {
        if z.depth<=2 && z.seconds>0.05 {fmt.printfln("%*s%-24s %8.2f s (owner %6.2f s) x%d",z.depth*2,"",z.name,z.seconds,z.owner,z.count)}
    }
    fmt.printfln("%d packages of 3 textures from %d images, a store of %d packs: %v, %d textures, %.1f MB",BENCH_MODELS,BENCH_IMAGES,BENCH_PACKS,took,count,f64(total)/1e6)
}

// Package m: a quad of three materials, each showing one of images, named after the package.
@(private="file")
bench_package :: proc(m:int,images:[][]u8,size:int) -> Imported_Model {
    vertices:=make([]asset.Vertex,4,context.temp_allocator)
    for corner,at in ([4][2]f32{{0,0},{1,0},{1,1},{0,1}}) {vertices[at]=test_vertex({corner.x,corner.y,0},{0,0,1},corner*0.5)}
    indices:=make([]u32,18,context.temp_allocator)
    submeshes:=make([]Submesh,3,context.temp_allocator)
    slots:=make([]Imported_Slot,3,context.temp_allocator)
    shown:=make([]Imported_Image,3,context.temp_allocator)
    materials:=make([]Imported_Material,3,context.temp_allocator)
    for k in 0..<3 {
        copy(indices[k*6:],[]u32{0,1,2,0,2,3})
        submeshes[k]={first_index=u32(k*6),index_count=6,slot=u32(k),bounds_max={1,1,0}}
        slots[k]={id=u32(k+1),label="surface",material=k}
        image:=(m*3+k)%len(images)
        shown[k]={name=fmt.tprintf("Pkg%d/T_%d",m,image),made={texels=images[image],width=size,height=size,format=.RGBA8},srgb=image%3!=0,normal_map=image%3==0}
        materials[k]={name=fmt.tprintf("Pkg%d/M_%d",m,k),info=asset.MATERIAL_DEFAULTS}
        for &row in materials[k].images {row=-1}
        materials[k].images[.Base_Color]=k
    }
    meshes:=make([]Imported_Mesh,1,context.temp_allocator)
    meshes[0]={name=fmt.tprintf("Pkg%d/SM_Prop",m),vertices=vertices,indices=indices,submeshes=submeshes,slots=slots,skeleton=-1,bounds_max={1,1,0}}
    return {name=fmt.tprintf("Pkg%d",m),meshes=meshes,materials=materials,images=shown}
}
