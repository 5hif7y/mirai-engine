package build

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mirai:project"
import "mirai:std/base"
import "mirai:store"

// A job that builds the library of the editor of a fixture project.
@(private)
target_job :: proc(p:^project.Project,compiler,prefix:string) -> ^Job {
    job:=plugin_job(p,compiler)
    job.prefix=prefix
    job.published=target_output(p,.Editor,"",context.temp_allocator)
    job.staged=project.path(job.work,strings.concatenate({prefix,project.LIBRARY_SUFFIX},context.temp_allocator))
    job.flags=target_flags(p,.Editor,nil,context.temp_allocator,true)
    job.masked=plugins_folder(p.root,plugins_mode(p,true))
    job.stamp_file=project.path(job.work,"editor.stamp")
    job.sources_file=project.path(job.work,"editor.sources.json")
    job.sources_staged=project.path(job.work,fmt.tprintf("%s.sources.json",job.prefix))
    job.link_file=project.path(job.work,"editor.link")
    return job
}

// The same project in two folders builds its library once: the second
// folder, and a folder that goes back to sources already built, copy it from
// the shared cache with the stamp and the sources of their own paths, and
// with it the libraries of the project, also the one the first folder only
// linked again. Sources nobody built compile, a folder links its own objects
// again when the cache has nothing, and an entry that is not as it was
// written is not taken, goes and is written again by the build that follows.
@(test)
the_library_of_a_project_is_built_once_for_the_folders_with_its_sources :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=slashes(project.path_absolute(#directory+"../.."),context.temp_allocator)
    compiler,found:=compiler_find(root)
    if !testing.expect(t,found,"no Odin compiler") {return}
    folder:=base.test_folder(t,"target-cache")
    if folder=="" {return}
    source :: proc(increment,bonus:int) -> string {
        return fmt.tprintf("package game\n\nBONUS :: %d\n@(component)\nCounter :: struct {{value:i32}}\n\n@(step=\"fixed\")\ntick :: proc(counter:^Counter) {{\n    counter.value+=%d\n}}\n",bonus,increment)
    }
    MAIN :: "package editor\n\nimport \"generated:editor_world\"\n\n@(export)\nframe :: proc() {editor_world.frame()}\n"
    EDITOR :: "package game_editor\n\nimport \"project:game\"\n\nreach :: proc(counter:^game.Counter) {game.tick(counter)}\n"
    WORLD :: "package editor_world\n\nimport \"project:game\"\n\nframe :: proc() -> i32 {\n    counter:game.Counter\n    game.tick(&counter)\n    return counter.value+game.BONUS\n}\n"
    engine,first:=fixture_write(t,folder,[][2]string{
        {"engine/core/data.odin","package core\n"},
        {"game/project.mirai",`{"name":"Shared"}`},
        {"game/editor/editor.odin",EDITOR},
        {"game/.mirai/gen/editor/main.odin",MAIN},
        {"game/.mirai/gen/editor_world/world.odin",WORLD},
        {"copy/project.mirai",`{"name":"Shared"}`},
        {"copy/editor/editor.odin",EDITOR},
        {"copy/.mirai/gen/editor/main.odin",MAIN},
        {"copy/.mirai/gen/editor_world/world.odin",WORLD},
    })
    roots:=[2]string{first,project.path(folder,"copy")}
    projects:[2]project.Project
    for &p,i in projects {
        if !testing.expect(t,base.make_directory_all(project.path(roots[i],"game"))==nil) {return}
        if !testing.expect(t,os.write_entire_file(project.path(roots[i],"game","step.odin"),source(1,3))==nil) {return}
        error:project.Error
        p,error=project.open(roots[i],engine)
        if !testing.expect_value(t,error.code,project.Error_Code.None) {return}
    }
    defer for &p in projects {project.close(&p)}
    if !testing.expect(t,base.make_directory_all(engine_paths(engine,.Dev).decl)==nil) {return}
    testing.expect_value(t,os.write_entire_file(engine_paths(engine,.Dev).stamp,"engine A"),nil)
    cache:=project.path(engine,".mirai","cache",TARGET_CACHE)

    Damage :: enum {None,Library,List,Objects}
    Case :: struct {
        folder:int,          // into projects
        increment,bonus:int, // what its source becomes: inside a procedure, and a constant the world reads
        forget:bool,         // its stamp goes first, as in a folder that never built
        damage:Damage,       // what is damaged first in the entries of the cache
        status:Status,
        restored,relinked:bool,
    }
    cases:=[]Case{
        {0,1,3,false,.None,.Built,false,false},
        {1,1,3,false,.None,.Built,true,false},
        {1,1,3,false,.None,.Up_To_Date,false,false},
        {1,2,3,false,.None,.Built,false,true},
        {0,2,3,false,.None,.Built,true,false},
        {1,2,4,false,.None,.Built,false,false},
        {0,2,4,false,.None,.Built,true,false},
        {1,2,3,false,.None,.Built,true,false},
        {0,1,4,false,.None,.Built,false,true},
        {0,2,4,false,.Library,.Built,false,true},
        {0,2,3,false,.None,.Built,false,false},
        {1,2,3,true,.List,.Built,false,false},
        {0,2,3,true,.Objects,.Built,false,false},
        {1,2,3,true,.None,.Built,true,false},
    }
    // Stand in for an authenticated backing. Deliberately return the bytes even
    // for a different key so the build must check the platform and stamp itself.
    Backing :: struct {key:store.Hash,bytes:[]u8,hits:int}
    backing:Backing
    shared:=Target_Source{
        user=&backing,code={0=1},
        give=proc(user:rawptr,key:store.Hash,bytes:[]u8) {
            b:=(^Backing)(user)
            b.key,b.bytes=key,slice.clone(bytes)
        },
        take=proc(user:rawptr,key:store.Hash,limit:int) -> []u8 {
            b:=(^Backing)(user)
            if len(b.bytes)==0 || len(b.bytes)>limit {return nil}
            b.hits+=1
            return slice.clone(b.bytes)
        },
    }
    published:[2]string
    built_from:[2][2]int
    for c,at in cases {
        p:=&projects[c.folder]
        built_from[c.folder]={c.increment,c.bonus}
        if !testing.expect(t,os.write_entire_file(project.path(p.root,"game","step.odin"),source(c.increment,c.bonus))==nil) {return}
        job:=target_job(p,compiler,fmt.tprintf("editor-test-%d",at))
        defer job_destroy(job)
        if c.forget {testing.expect(t,os.remove(job.stamp_file)==nil)}
        if c.damage!=.None {
            entries,_:=os.read_all_directory_by_path(cache,context.temp_allocator)
            testing.expect(t,len(entries)>0)
            for entry in entries {
                // Not one being removed.
                if strings.contains(entry.name,".") {continue}
                name:=TARGET_CACHE_SOURCES if c.damage==.List else os.base(job.published)
                if c.damage==.Objects {name="objects"}
                data,read_error:=os.read_entire_file(project.path(entry.fullpath,name),context.temp_allocator)
                if !testing.expect(t,read_error==nil && len(data)>64,entry.fullpath) {return}
                if c.damage==.List {data=data[:len(data)-8]} else {data[len(data)/2]~=0xff}
                testing.expect(t,os.write_entire_file(project.path(entry.fullpath,name),data)==nil)
            }
        }
        failure:=job_plugins_plan(job,p,{project=p,target=.Editor,dev=true,engine=.Dev,asset_skip=true})
        if !testing.expectf(t,failure==.None,"step %d: %v: %s",at,failure,job.result.text) {return}
        if at<2 {
            job.targets=shared
            paths:=engine_paths(engine,.Dev)
            job.engine_folder=paths.folder
            testing.expect_value(t,os.write_entire_file(paths.stamp,"engine A"),nil)
            if at==1 {
                if !testing.expect(t,len(backing.bytes)>100 && backing.key!={}) {return}
                current,_:=target_remote_key(job)
                testing.expectf(t,current==backing.key,"wanted %v got %v",current,backing.key)
                if !testing.expect_value(t,os.remove_all(cache),nil) {return}
                for index in ([]int{0,32,len(backing.bytes)-1}) {
                    backing.bytes[index]~=1
                    _,found:=target_cache_find(job)
                    testing.expect(t,!found,"wrong platform, fingerprint or damaged objects")
                    backing.bytes[index]~=1
                }
                testing.expect_value(t,os.write_entire_file(paths.stamp,"engine B"),nil)
                _,found:=target_cache_find(job)
                testing.expect(t,!found,"wrong engine stamp")
                testing.expect_value(t,os.write_entire_file(paths.stamp,"engine A"),nil)
            }
        }
        job_schedule(job)
        result:=job_wait(job)
        if at==1 {testing.expect(t,backing.hits>=5 && result.restored)}
        if !testing.expectf(t,result.status!=.Failed,"step %d: %v: %v %s",at,result.failure,result.diagnostics,result.text) {return}
        testing.expectf(t,result.status==c.status && result.restored==c.restored && result.relinked==c.relinked,
            "step %d: %v, restored %v, relinked %v",at,result.status,result.restored,result.relinked)
        published[c.folder]=job.published
        if !c.restored {continue}
        testing.expect_value(t,result.plugins_built-result.plugins_restored,0)
        hash,output,stamped:=stamp_read(job.stamp_file)
        testing.expectf(t,stamped && output==job.published,"step %d: the stamp names %s",at,output)
        sources,listed:=dependencies_read(job.sources_file,context.temp_allocator)
        if !testing.expectf(t,listed && len(sources)>0,"step %d: no sources",at) {continue}
        current,_:=fingerprint(job.engine_root,job.compiler,job.flags,sources,project_folder=job.root)
        testing.expectf(t,current==hash,"step %d: the stamp is the fingerprint of the sources of the folder",at)
        other:=projects[1-c.folder].root
        record,linked:=link_record_read(job.link_file,context.temp_allocator)
        testing.expect(t,linked && path_under(record.folder,objects_root(job.root)) &&
            os.is_dir(record.folder) && !strings.contains(record.command,other))
        for listed_source in sources {
            testing.expectf(t,!path_under(listed_source,other),"step %d: %s is of the other folder",at,listed_source)
        }
        if built_from[0]!=built_from[1] {continue}
        mine,mine_error:=os.read_entire_file(job.published,context.temp_allocator)
        theirs,theirs_error:=os.read_entire_file(published[1-c.folder],context.temp_allocator)
        testing.expectf(t,mine_error==nil && theirs_error==nil && slice.equal(mine,theirs),"step %d: the library is the one the other folder built",at)
    }

    // A folder that starts from the build state of another (build_state_copy) stands as built.
    fixture_write(t,folder,[][2]string{
        {"seeded/project.mirai",`{"name":"Shared"}`},
        {"seeded/editor/editor.odin",EDITOR},
        {"seeded/game/step.odin",source(2,3)},
    })
    if !testing.expect(t,build_state_copy(projects[0].root,project.path(folder,"seeded"))) {return}
    seeded,seeded_error:=project.open(project.path(folder,"seeded"),engine)
    if !testing.expect_value(t,seeded_error.code,project.Error_Code.None) {return}
    defer project.close(&seeded)
    {
        job:=target_job(&seeded,compiler,"editor-test-seeded")
        defer job_destroy(job)
        testing.expect_value(t,job_plugins_plan(job,&seeded,{project=&seeded,target=.Editor,dev=true,engine=.Dev,asset_skip=true}),Failure.None)
        job_schedule(job)
        result:=job_wait(job)
        testing.expectf(t,result.status==.Up_To_Date && result.plugins_built==0,"the seeded folder: %v, %d plugin libraries built: %s",result.status,result.plugins_built,result.text)
    }

    // What a build is identified by besides its sources keeps the entry of another build away.
    p:=&projects[0]
    planned :: proc(t:^testing.T,p:^project.Project,compiler:string) -> ^Job {
        job:=target_job(p,compiler,"editor-test-find")
        testing.expect_value(t,job_plugins_plan(job,p,{project=p,target=.Editor,dev=true,engine=.Dev,asset_skip=true}),Failure.None)
        return job
    }
    other_compiler:=project.path(folder,"odin")
    testing.expect(t,os.write_entire_file(other_compiler,"another compiler")==nil)
    Miss :: enum {None,Debug,Flag,Compiler,Plugin,File}
    for miss in Miss {
        job:=planned(t,p,compiler)
        defer job_destroy(job)
        added:=project.path(generated_root(p.root),"editor_world","more.odin")
        flags:=slice.clone_to_dynamic(job.flags)
        switch miss {
        case .None:
        case .Debug:    append(&flags,"-debug")
        case .Flag:     append(&flags,"-define:OTHER=1")
        case .Compiler: job.compiler=other_compiler
        case .Plugin:   if testing.expect(t,len(job.plugins)==2) {job.plugins[0].file=strings.concatenate({job.plugins[0].file,"0"})}
        case .File:     testing.expect(t,os.write_entire_file(added,"package editor_world\n")==nil)
        }
        job.flags=flags[:]
        entry,found:=target_cache_find(job)
        testing.expectf(t,found==(miss==.None),"%v: found %v",miss,found)
        _=os.remove(added)
        if miss!=.None {continue}
        // A build that read a source of no folder an entry names is not kept.
        outside:=slice.clone_to_dynamic(entry.sources)
        append(&outside,project.path(folder,"elsewhere","more.odin"))
        target_cache_store(job,1,outside[:])
        target_cache_store(job,2,entry.sources)
        testing.expect(t,!os.exists(project.path(cache,fmt.tprintf("%s%016x",target_cache_prefix(job),1))),"a source elsewhere keeps the build out of the cache")
        testing.expect(t,cache_entry_complete(project.path(cache,fmt.tprintf("%s%016x",target_cache_prefix(job),2))))
    }
}

// An entry names its sources by the folder they are under, the longer first,
// so another folder reads its own. Shared paths resolve under local roots.
// Sources elsewhere or reaching above a folder have no name.
@(test)
the_sources_of_an_entry_are_named_by_the_folder_they_are_under :: proc(t:^testing.T) {
    Case :: struct {
        source,name:string, // "": it has none
    }
    nested:=Target_Roots{folders={"/work/engine/demo","/work/engine"},names={"<project>","<root>"},shared={"/deps","/tools/odin",""}}
    beside:=Target_Roots{folders={"/work/engine","/work/demo"},names={"<root>","<project>"},shared={"/deps","/tools/odin",""}}
    for roots in ([2]Target_Roots{nested,beside}) {
        demo:="/work/engine/demo" if roots.names[0]=="<project>" else "/work/demo"
        for c in ([]Case{
            {strings.concatenate({demo,"/game/game.odin"},context.temp_allocator),"<project>/game/game.odin"},
            {"/work/engine/core/data.odin","<root>/core/data.odin"},
            {"/deps/odin/core/os/os.odin","<shared0>/odin/core/os/os.odin"},
            {"/tools/odin/base/runtime/core.odin","<shared1>/base/runtime/core.odin"},
            {"/work/shared/library.odin",""},
            {"/work/engineer/core/data.odin",""},
            {strings.concatenate({demo,"/../other/game.odin"},context.temp_allocator),""},
            {strings.concatenate({demo,"/game/a\nb.odin"},context.temp_allocator),""},
            {"/work/engine",""},
        }) {
            name,named:=target_source_name(c.source,roots)
            testing.expectf(t,named==(c.name!="") && name==c.name,"%q is named %q, not %q",c.source,name,c.name)
            if !named {continue}
            path,ok:=target_source_path(name,roots)
            testing.expectf(t,ok && path==c.source,"%q names %q, not %q",name,path,c.source)
        }
        for name in ([]string{"<project>/../other/game.odin","<root>","<other>/game.odin","/work/shared/library.odin","game/game.odin",""}) {
            path,ok:=target_source_path(name,roots)
            testing.expectf(t,!ok,"%q names %q",name,path)
        }
    }
}
