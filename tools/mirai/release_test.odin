package main

import "core:fmt"
import "core:os"
import "core:testing"
import ka "mirai:cook/kai"
import "mirai:kai/hub"
import "mirai:project"
import "mirai:std/base"

@(test)
release_local_game :: proc(t:^testing.T) {
    a:=context.temp_allocator
    folder:=base.test_folder(t,"local-release")
    owner:=project.path(folder,"project",allocator=a)
    ship:=project.path(folder,"ship",allocator=a)
    machine:=project.path(folder,"store",allocator=a)
    install:=project.path(folder,"installed",allocator=a)
    m:=project.manifest_default("Pilot")
    for dir in ([]string{owner,ship}) {
        testing.expect(t,os.make_directory_all(dir)==nil)
        path:=project.path(dir,project.PROJECT_FILE,allocator=a)
        testing.expect(t,project.manifest_write(path,&m).code==.None)
    }
    sv:hub.Server
    why,started:=hub.server_start(&sv,{host="127.0.0.1",port=-1,open=true,
        root=project.path(folder,"server",allocator=a)})
    if !testing.expectf(t,started,"%s",why) {return}
    defer hub.server_stop(&sv)
    server:=hub.server_name(&sv,fmt.tprintf("127.0.0.1:%d",sv.port))
    exe:="Pilot"+project.EXECUTABLE_SUFFIX
    bin:=project.path(ship,exe,allocator=a)
    testing.expect(t,os.write_entire_file(bin,"one",os.perm(0o755))==nil)
    run :: proc(t:^testing.T,owner,machine:string,args:..string) -> Release_Result {
        options:=make([dynamic]string,context.temp_allocator)
        append(&options,..args)
        append(&options,"--project",owner)
        verb,dir,_,p,ok:=release_parse(options[:])
        if !testing.expect(t,ok && dir==owner) {return {}}
        r,why:=release_run("",owner,machine,verb,p)
        testing.expectf(t,why=="","%s: %s",verb,why)
        return r
    }
    first:=run(t,owner,machine,"publish","--shipped",ship,"--server",server,"--visibility","public")
    if !testing.expect(t,len(first.game_id)==32 && first.can_play) {return}
    status:=run(t,owner,machine,"status")
    testing.expect(t,status.action=="Play Build" && !status.update_needed)
    bindings:=project.path(owner,"game","shaders",allocator=a)
    testing.expect(t,os.make_directory_all(bindings)==nil)
    generated:=project.path(bindings,"shaders_gen.odin",allocator=a)
    testing.expect(t,os.write_entire_file(generated,"generated")==nil)
    testing.expect(t,!run(t,owner,machine,"status").update_needed)
    leak:=project.path(ship,"private.odin",allocator=a)
    testing.expect(t,os.write_entire_file(leak,"source")==nil)
    _,rejected:=release_run("",owner,machine,"publish",{shipped=ship})
    testing.expect(t,rejected!="" && run(t,owner,machine,"list").release_id==first.release_id)
    testing.expect(t,os.remove(leak)==nil)
    testing.expect(t,os.write_entire_file(bin,"two")==nil)
    changed:=run(t,owner,machine,"status")
    testing.expect(t,changed.action=="Update Game" && changed.can_play)
    second:=run(t,owner,machine,"publish","--shipped",ship)
    testing.expect(t,second.game_id==first.game_id && second.release_id!=first.release_id)
    testing.expect(t,os.write_entire_file(bin,"unpublished")==nil)
    play:=run(t,owner,machine,"play","--install-root",install,"--no-launch")
    if !testing.expect(t,play.release_id==second.release_id && os.is_dir(play.saves_dir)) {return}
    installed:=project.path(play.installed_dir,exe,allocator=a)
    bytes,e:=os.read_entire_file(installed,a)
    testing.expect(t,e==nil && string(bytes)=="two")
    again:=run(t,owner,machine,"play","--install-root",install,"--no-launch")
    testing.expect_value(t,again.installed_dir,play.installed_dir)
    testing.expect(t,os.write_entire_file(installed,"tampered")==nil)
    _,bad:=release_run("",owner,machine,"play",{install_root=install,no_launch=true})
    testing.expect(t,bad!="")
    back:=run(t,owner,machine,"rollback",first.release_id)
    testing.expect(t,back.release_id==first.release_id && back.update_needed)
    list:=run(t,owner,machine,"list")
    testing.expect(t,list.release_id==first.release_id && len(list.releases)==2)
    testing.expect(t,!ka.project_exists(owner))
}
