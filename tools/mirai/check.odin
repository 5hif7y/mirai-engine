package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "mirai:cook/build"
import "mirai:cook/workspace"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/jobs"
import "mirai:std/subprocess"

// Include new packages before git add. The demo and the templates are checked as projects (checkout_projects).
checkout_sources :: proc(root:string,native_tests:=false) -> ([]string,bool) {
    pattern:="*_test.odin" if native_tests else "*.odin"
    state,out,err,error:=subprocess.exec({working_dir=root,
        command={"git","ls-files","-z","-co","--exclude-standard","--",pattern,
                 ":!third_party/",":!templates/",":!demo/tools/"},
    },context.temp_allocator)
    if error!=nil || state.exit_code!=0 || len(out)<2 || out[len(out)-1]!=0 {
        fmt.eprintfln("mirai: could not list Odin sources (%v): %s",error,string(err))
        return nil,false
    }
    paths:=make([dynamic]string,context.temp_allocator)
    rest:=string(out[:len(out)-1])
    for path in strings.split_iterator(&rest,"\x00") {
        file:=project.path(root,path,allocator=context.temp_allocator)
        if _,err:=os.stat(file,context.temp_allocator);err!=nil {
            if err==.Not_Exist {continue}
            fmt.eprintfln("mirai: could not stat %s (%v)",path,err)
            return nil,false
        }
        if native_tests {
            data,err:=os.read_entire_file(file,context.temp_allocator)
            if err!=nil {fmt.eprintfln("mirai: could not read %s (%v)",path,err);return nil,false}
            if !native_test_file(os.base(path),string(data)) {continue}
        }
        append(&paths,path)
    }
    if len(paths)==0 {fmt.eprintln("mirai: no matching Odin sources");return nil,false}
    return paths[:],true
}

Check_Batch :: struct {root:string,folders:[]string,clean:[]bool}

cmd_check :: proc(root:string,args:[]string) -> int {
    if len(args)==0 {
        if owner:=project_of(project.path_absolute(".",context.temp_allocator));owner!="" {return check_project(root,owner)}
        fmt.eprintln("Usage: mirai check <package...|--all> [-flag...] | check [project]")
        return 2
    }
    if len(args)==1 && os.is_file(join(args[0],project.PROJECT_FILE)) {return check_project(root,project.path_absolute(args[0],context.temp_allocator))}
    result:=check_packages(root,args)
    if len(args)==1 && args[0]=="--all" {
        // A project compiles against the declarations of a built engine, which a check does not build.
        if !base.is_folder(build.engine_paths(root,.Dev,context.temp_allocator).decl) {
            fmt.eprintln("mirai check: the demo and the templates are left out: mirai build engine first")
            return result
        }
        for folder in checkout_projects(root) {
            if code:=check_project(root,folder);code!=0 {
                fmt.eprintfln("mirai check: the project %s does not compile",folder)
                result=code
            }
        }
    }
    return result
}

// The projects of a checkout: their games and content tools import what only a project has.
@(private="file")
checkout_projects :: proc(root:string) -> []string {
    folders:=make([dynamic]string,context.temp_allocator)
    append(&folders,project.path(root,"demo",allocator=context.temp_allocator))
    entries,_:=os.read_all_directory_by_path(project.path(root,"templates",allocator=context.temp_allocator),context.temp_allocator)
    for entry in entries {
        if entry.type==.Directory {append(&folders,project.path(root,"templates",entry.name,allocator=context.temp_allocator))}
    }
    count:=0
    for folder in folders {if os.is_file(join(folder,project.PROJECT_FILE)) {folders[count]=folder;count+=1}}
    return folders[:count]
}

@(private="file")
check_packages :: proc(root:string,args:[]string) -> int {
    folders:=make([dynamic]string)
    flags:=args
    if args[0]=="--all" {
        paths,ok:=checkout_sources(root)
        if !ok {return 1}
        for path in paths {
            folder:=project.path(root,os.dir(path))
            if !slice.contains(folders[:],folder) {append(&folders,folder)}
        }
        flags=args[1:]
    } else {
        for len(flags)>0 && !strings.has_prefix(flags[0],"-") {
            folder:=package_folder(root,flags[0])
            if folder=="" {fmt.eprintfln("mirai check: no Odin package at %s",flags[0]);return 2}
            if !slice.contains(folders[:],folder) {append(&folders,folder)}
            flags=flags[1:]
        }
    }
    if len(folders)==0 {fmt.eprintln("mirai check: expected a package");return 2}
    lock:=build_lock(root,"check")
    defer workspace.lock_release(&lock)
    if !engine_shaders(root,turn_held=true,backends=target_backends(flags)) {return 1}
    groups:=make(map[string][dynamic]string)
    for folder in folders {
        owner:=project_of(folder)
        if owner not_in groups {groups[owner]=make([dynamic]string)}
        append(&groups[owner],folder)
    }
    if len(folders)>1 {fmt.eprintfln("mirai check: %d packages, workspaces: %d",len(folders),len(groups))}
    result:=0
    for owner,starts in groups {
        if !test_worlds(root,owner,starts[:],nil) {return 1}
        command:=odin_command(root,"check",starts[0],others=starts[1:])
        if len(starts)>1 {append(&command,"-workspace")}
        append(&command,"-no-entry-point","-define:MIRAI_TEST_SHADERS=true","-ignore-unused-defineables")
        package_collections(&command,root,owner,flags)
        append(&command,..flags)
        if code:=run_compiler(root,command[:],"mirai check");code!=0 {result=code}
    }
    batch:=Check_Batch{root,folders[:],make([]bool,len(folders))}
    pool:jobs.Job_System
    limit:=min(len(folders),build.compilers_at_once())
    if !jobs.system_init(&pool,{threads=limit-1}) {fmt.eprintln("mirai check: could not start workers");return 1}
    defer jobs.system_destroy(&pool)
    jobs.parallel_for(&pool,jobs.OWNER,len(folders),1,check_lints,&batch)
    return 1 if slice.contains(batch.clean,false) else result
}

@(private="file")
check_lints :: proc(batch:^Check_Batch,first,last,worker:int) {
    context.allocator=context.temp_allocator
    for i in first..<last {
        folder:=batch.folders[i]
        alloc,solver:=alloc_lint_applies(batch.root,folder),solver_lint_applies(batch.root,folder)
        batch.clean[i]=(!plugin_api_lint_applies(folder) || plugin_api_lint_folder(folder)) &&
            (!(alloc || solver) || lints_run(package_parse(folder),alloc,solver))
    }
}

// Multiple roots share one import walk. Project collections resolve relative to their owner.
test_worlds :: proc(root,owner:string,folders:[]string,reached:^[]string) -> bool {
    stamp:=fmt.tprintf("%s.worlds",build.test_executable(join(root,"bin","tests"),root,folders[0],context.temp_allocator))
    errors:=build.test_worlds_write(root,owner,folders,true,stamp,context.temp_allocator,reached)
    for e in errors {fmt.eprintfln("mirai: %s",e)}
    return len(errors)==0
}
