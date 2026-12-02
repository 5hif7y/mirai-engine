package editor

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:cook/textures"
import "mirai:project"
import "mirai:rhi/shared_device"
import "mirai:std/base"

// Importing a source from outside the project writes its texture into the
// folder of the assets given and leaves the source as it was. Moving it
// moves its file, and deleting it takes the file out of the assets; the
// source outside stays.
@(test)
a_source_from_outside_is_written_moved_and_deleted_in_the_assets :: proc(t:^testing.T) {
    device:=shared_device.take_or_skip(t)
    if device==nil {return}
    l:=new(Import_Test,context.temp_allocator)
    top:=base.test_folder(t,"editor-import")
    if top=="" || !import_test_open(t,l,"editor-import-game",fmt.tprintf("%s/store",top)) {return}
    defer import_test_close(l)
    if !testing.expect_value(t,textures.gpu_context_init(&l.s.import_gpu,device,""),
        textures.Error.None) {return}
    s:=&l.s
    r:=&l.assets.registry
    source:=import_test_source(t,top)
    before,_:=os.read_entire_file(source,context.temp_allocator)

    if !testing.expect(t,import_file(s,source,"props"),string(s.importer.message[:s.importer.message_length])) || !import_test_end(t,l) {return}
    file,found:=asset.registry_find_path(r,"props/sign.tex")
    if !testing.expect(t,found,"the texture is written in the folder given") {return}
    id:=file.id
    testing.expect(t,os.is_file(project.path(l.root,"assets","props/sign.tex",allocator=context.temp_allocator)))
    after,_:=os.read_entire_file(source,context.temp_allocator)
    testing.expect(t,string(before)==string(after),"the source is as it was")

    path,message:=asset_move(s,id,"textures","")
    testing.expectf(t,message=="" && strings.has_prefix(path,"textures/"),"%s %s",path,message)
    moved,_:=asset.registry_find(r,id)
    testing.expect(t,moved!=nil && moved.path==path)

    gone,refused:=asset_delete(s,id)
    testing.expectf(t,refused=="" && len(gone)==1 && gone[0]==path,"%v %s",gone,refused)
    _,kept:=asset.registry_find(r,id)
    testing.expect(t,!kept,"it left the project")
    testing.expect(t,os.is_file(source),"the source outside the project stays")

    testing.expect(t,!import_file(s,fmt.tprintf("%s/none.png",top),""))
    testing.expect(t,strings.contains(string(s.importer.message[:s.importer.message_length]),"does not exist"))
}
