package host

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"
import "mirai:asset"
import "mirai:std/base"

// What opening a large project costs on the CPU: the scan of its registry,
// cold and from its cache, and every mesh, texture, material and scene read
// as a load reads it for a renderer. The project is the demo's native assets,
// copied LOAD_BENCH_COPIES times under other ids. Run with
//   mirai test host loading_a_large_project_reads_its_assets --no-gpu -define:LOAD_BENCH=true

@(private="file") LOAD_BENCH :: #config(LOAD_BENCH,false)
@(private="file") LOAD_BENCH_COPIES :: #config(LOAD_BENCH_COPIES,16)

@(private="file")
bench_copy :: proc(t:^testing.T,from,to:string) -> (files:int) {
    walker:=os.walker_create(from)
    defer os.walker_destroy(&walker)
    for info in os.walker_walk(&walker) {
        if info.type!=.Regular {continue}
        if !(strings.has_suffix(info.name,".mesh") || strings.has_suffix(info.name,".tex") || strings.has_suffix(info.name,".mat") || strings.has_suffix(info.name,".scene")) {continue}
        data,error:=os.read_entire_file(info.fullpath,context.temp_allocator)
        if error!=nil {continue}
        header,header_error:=asset.header_read(data)
        if header_error!=.None {continue}
        relative:=strings.trim_left(info.fullpath[len(from):],"/\\")
        for copy in 0..<LOAD_BENCH_COPIES {
            moved:=header
            moved.id[1]~=u64(copy+1)*0x9e3779b97f4a7c15
            (^asset.Header)(raw_data(data))^=moved
            path:=fmt.tprintf("%s/%d/%s",to,copy,relative)
            os.make_directory_all(filepath.dir(path))
            testing.expect(t,os.write_entire_file(path,data)==nil)
            files+=1
        }
        free_all(context.temp_allocator)
    }
    return
}

@(private="file")
bench_ms :: proc(start:time.Tick) -> f64 {return time.duration_milliseconds(time.tick_since(start))}

@(test)
loading_a_large_project_reads_its_assets :: proc(t:^testing.T) {
    when !LOAD_BENCH {return}
    else {
        context.allocator=runtime.heap_allocator()
        root:=base.test_folder(t,"load-bench")
        if root=="" {return}
        demo,_:=os.get_absolute_path(#directory+"../demo/assets",context.allocator)
        start:=time.tick_now()
        files:=bench_copy(t,demo,root)
        fmt.printfln("%d files copied in %.0f ms",files,bench_ms(start))

        cache:=fmt.aprintf("%s/.mirai/cache/registry",root)
        for round in 0..<3 {
            r:asset.Registry
            asset.registry_init(&r,root,cache if round>0 else "")
            start=time.tick_now()
            testing.expect_value(t,asset.registry_scan(&r),asset.Error.None)
            fmt.printfln("scan %s: %.1f ms, %v",round==0?"cold":round==1?"cold, writing the cache":"from the cache",bench_ms(start),r.stats)
            asset.registry_destroy(&r)
        }

        a:Assets
        if !testing.expect(t,assets_init(&a,{root=root,cache=cache,capacity=1<<15})) {return}
        defer assets_destroy(&a)
        start=time.tick_now()
        testing.expect(t,assets_scan(&a))
        fmt.printfln("assets scan: %.1f ms",bench_ms(start))
        types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
        decoder:asset.Decoder;asset.decoder_init(&decoder);defer asset.decoder_destroy(&decoder)
        limits:=Assets_Limits{renderer=true,texture={max_size=16384,blocks=true}}
        Kind_Time :: struct {count:int,ms:f64,bytes:i64}
        kinds:[Assets_Kind]Kind_Time
        all:=time.tick_now()
        for file in a.registry.files {
            if file.state!=.Asset {continue}
            prepared:Assets_Prepared
            source,found:=assets_source(&a,file.id,context.allocator)
            if !found {continue}
            prepared.source=source
            one:=time.tick_now()
            assets_prepare(&prepared,limits,&types,&decoder)
            if prepared.kind==.Scene && prepared.ok {
                _,view_error:=asset.scene_view(&prepared.file,&types)
                testing.expect_value(t,view_error,asset.Error.None)
            }
            spent:=bench_ms(one)
            testing.expectf(t,prepared.ok || prepared.problem==.Wrong_Kind,"%s: %v %v",file.path,prepared.problem,prepared.detail)
            if prepared.problem!=.Wrong_Kind {
                kinds[prepared.kind].count+=1
                kinds[prepared.kind].ms+=spent
                kinds[prepared.kind].bytes+=file.size
            }
            assets_prepared_free(&prepared)
        }
        fmt.printfln("prepared all: %.1f ms",bench_ms(all))
        for k,kind in kinds {
            if k.count>0 {fmt.printfln("  %v: %d in %.1f ms, %.1f MB",kind,k.count,k.ms,f64(k.bytes)/1e6)}
        }
    }
}
