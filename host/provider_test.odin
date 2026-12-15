package host

import "core:log"
import "core:strings"
import "core:testing"
import "mirai:core"
import "mirai:std/base"

@(test)
provider_storage_reports_extra_fields_before_calling_the_default :: proc(t:^testing.T) {
    Hook :: struct {n:int}
    Good :: struct {hook:Hook}
    Extra :: struct {state:int,hook:Hook}
    Other :: struct {state:int,active:bool}
    report :: proc(data:rawptr,level:log.Level,text:string,options:log.Options,location:=#caller_location) {
        if level==.Error {base.text_set((^[512]u8)(data)[:],text)}
    }
    for id in ([]typeid{Good,Extra,Other}) {
        storage:=core.Storage_Info{name="Test",library="game",place=.Editor,info=type_info_of(id),
            default=proc(dst:rawptr) {}}
        buffer:[512]u8
        matched:bool
        {
            context.logger=log.Logger{report,&buffer,.Debug,nil}
            matched=provider_is(&storage,.Editor,Hook)
        }
        message:=base.text_get(buffer[:])
        testing.expect_value(t,matched,id==Good)
        testing.expect_value(t,message!="",id==Extra)
        if id==Extra {testing.expect(t,strings.contains(message,"game.Test") && strings.contains(message,"only field"),message)}
    }
}
