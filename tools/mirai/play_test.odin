package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mirai:editor/api"
import "mirai:project"

PLAY_TEST_USAGE :: "play test [project] [scenario...] [--rollback] [--timeout S] [--release] [--store folder]"

// The folder and extension of the scenarios of a project, as the editor reads
// them (editor/api_play_scenario.odin).
PLAY_SCENARIO_FOLDER :: "tests/scenarios"
PLAY_SCENARIO_EXTENSION :: ".mirai"

// mirai play test: plays the scenarios of a project, gameplay tests written as
// files, in a headless editor: the session of the project (mirai session), or
// one it opens for them and closes. A scenario is named by its name in
// tests/scenarios or by its path; none: all of tests/scenarios. Prints a line
// per scenario and, for one that fails, the step and what its method
// answered. Exit 0 when all pass, 1 when one fails, 2 when they cannot run.
cmd_play_test :: proc(root:string,args:[]string) -> int {
    mode,rest:=build_mode_take(args)
    store_root,taken:=store_root_take(&rest,"play test")
    if !taken {return 2}
    remaining,timeout,timeout_problem:=play_timeout_take(rest)
    if timeout_problem!="" {fmt.eprintfln("mirai play test: %s",timeout_problem);return 2}
    folder:="."
    names:=make([dynamic]string,context.temp_allocator)
    rollback,first:=false,true
    for arg in remaining {
        if arg=="--rollback" {rollback=true;continue}
        if !positional(arg) {return argument_unknown("play test",arg)}
        if first {
            first=false
            if os.is_file(project.path(arg,project.PROJECT_FILE,allocator=context.temp_allocator)) {folder=arg;continue}
        }
        append(&names,arg)
    }
    if !os.is_file(project.path(folder,project.PROJECT_FILE,allocator=context.temp_allocator)) {
        fmt.eprintfln("mirai play test: %s is not a project (%s is missing); give the project first",folder,project.PROJECT_FILE)
        return 2
    }
    folder=project.path_absolute(folder)
    files,problem:=play_scenario_files(folder,names[:])
    if problem!="" {fmt.eprintfln("mirai play test: %s",problem);return 2}

    file,reused,code:=session_borrow(root,folder,mode,"play test",store_root,timeout.startup)
    if code!=0 {return code}
    defer if !reused {session_close(folder,file,true)}

    Step :: struct {method,name:string,passed:bool,tick:u64,result:json.Value,error:string}
    Report :: struct {path:string,passed:bool,failure:string,tick,rollback_ticks:u64,steps:int,ran:[]Step}
    Result :: struct {scenarios:[]Report}
    failed:=0
    for path in files {
        params,_:=json.marshal(struct{path:string,rollback:bool}{path,rollback},allocator=context.temp_allocator)
        response,err,called:=api.rpc_call(file.port,"play.scenario.run",string(params),1,timeout.rpc_ms,context.allocator)
        if !called {
            fmt.eprintfln("mirai play test: %s: %s",path,api.error_text(err,context.temp_allocator))
            return 2
        }
        result:Result
        if json.unmarshal_string(response,&result,allocator=context.temp_allocator)!=nil || len(result.scenarios)!=1 {
            fmt.eprintfln("mirai play test: %s: the editor answered %s",path,response)
            return 2
        }
        report:=result.scenarios[0]
        if report.passed {
            detail:=rollback?fmt.tprintf(", %d rollback ticks",report.rollback_ticks):""
            fmt.printfln("PASS %s (%d steps, tick %d%s)",report.path,report.steps,report.tick,detail)
            continue
        }
        failed+=1
        fmt.printfln("FAIL %s: %s",report.path,report.failure)
        if len(report.ran)>0 {
            last:=report.ran[len(report.ran)-1]
            if last.error!="" {continue}
            if fields,object:=last.result.(json.Object);object {
                if failure,ok:=fields["failure"].(json.String);ok && failure!="" {continue}
            }
            answer,_:=json.marshal(last.result,allocator=context.temp_allocator)
            fmt.printfln("  %s answered %s",last.method,string(answer))
        }
    }
    fmt.printfln("%d of %d scenarios passed.",len(files)-failed,len(files))
    return failed>0?1:0
}

// The scenario files of names: a name of tests/scenarios (with or without
// its extension) or a path; none: every file of tests/scenarios, by name.
play_scenario_files :: proc(folder:string,names:[]string) -> (files:[]string,problem:string) {
    scenarios:=project.path(folder,PLAY_SCENARIO_FOLDER,allocator=context.temp_allocator)
    list:=make([dynamic]string,context.temp_allocator)
    if len(names)==0 {
        entries,error:=os.read_all_directory_by_path(scenarios,context.temp_allocator)
        if error!=nil {return nil,fmt.tprintf("%s has no scenarios: write them as %s files there",scenarios,PLAY_SCENARIO_EXTENSION)}
        for entry in entries {
            if entry.type!=.Directory && strings.has_suffix(entry.name,PLAY_SCENARIO_EXTENSION) {append(&list,project.path(scenarios,entry.name,allocator=context.temp_allocator))}
        }
        if len(list)==0 {return nil,fmt.tprintf("%s has no scenarios: write them as %s files there",scenarios,PLAY_SCENARIO_EXTENSION)}
        slice.sort(list[:])
        return list[:],""
    }
    for name in names {
        path:=name
        if !strings.contains_any(name,"/\\") {
            path=project.path(scenarios,strings.has_suffix(name,PLAY_SCENARIO_EXTENSION)?name:strings.concatenate({name,PLAY_SCENARIO_EXTENSION},context.temp_allocator),allocator=context.temp_allocator)
        }
        path=project.path_absolute(path,context.temp_allocator)
        if !os.is_file(path) {return nil,fmt.tprintf("%s: %s is not there",name,path)}
        append(&list,path)
    }
    return list[:],""
}

@(test)
play_commands_share_timeout_parsing :: proc(t:^testing.T) {
    remaining,timeout,problem:=play_timeout_take({"demo","--timeout","42","scenario"})
    testing.expect_value(t,problem,"")
    testing.expect(t,slice.equal(remaining,[]string{"demo","scenario"}))
    testing.expect_value(t,timeout,Play_Timeout{42,42000})
    remaining,timeout,problem=play_timeout_take({"--timeout=42","demo","--explore"})
    testing.expect_value(t,problem,"")
    testing.expect_value(t,timeout,Play_Timeout{42,42000})
    audit,audit_problem:=play_audit_options(remaining)
    testing.expect_value(t,audit_problem,"")
    testing.expect(t,audit.explore && audit.folder=="demo")
    for args in ([][]string{{"--timeout"},{"--timeout","0"},{"--timeout=-1"},{"--timeout=9999999999"},{"--timeout=2","--timeout=3"}}) {
        _,_,problem=play_timeout_take(args)
        testing.expect(t,problem!="")
    }
}

@(test)
play_audit_uses_the_report_verdict_and_uncapped_counts :: proc(t:^testing.T) {
    report:Play_Audit_Report
    text:=`{"passed":false,"flags":[{"severity":"Warn"}],"total_errors":1,"total_warnings":70,"truncated":7}`
    if !testing.expect(t,json.unmarshal_string(text,&report,allocator=context.temp_allocator)==nil) {return}
    summary,passed:=play_audit_summary(&report,"demo",0,0)
    testing.expect(t,!passed && strings.has_prefix(summary,"FAIL demo: 1 error, 70 warnings (+7 truncated)"),summary)
    report={passed=true,total_warnings=2}
    summary,passed=play_audit_summary(&report,"demo",0,1)
    testing.expect(t,passed && strings.has_prefix(summary,"PASS demo: 0 errors, 3 warnings;"),summary)
    summary,passed=play_audit_summary(&report,"demo",1,0)
    testing.expect(t,!passed && strings.has_prefix(summary,"FAIL demo: 1 error, 2 warnings;"),summary)
}

@(test)
capture_and_audit_request_the_same_graphics_presets :: proc(t:^testing.T) {
    for preset in ([]string{"Low","Medium","High","Ultra"}) {
        options,problem:=play_audit_options({"demo","--preset",preset,"--ticks","10"})
        testing.expect(t,problem=="" && options.preset==preset && options.ticks==10,problem)
        for of in ([]string{"Scene","Game"}) {
            request:=capture_request(of,"image.png",1440,900,0,preset)
            testing.expect(t,request.preset==preset && request.width==1440 && request.height==900)
        }
    }
    for args in ([][]string{{"--preset"},{"--preset","Custom"},{"--preset","Low","--preset","High"}}) {
        _,problem:=play_audit_options(args)
        testing.expect(t,problem!="")
        testing.expect_value(t,cmd_capture("",args),2)
    }
}
