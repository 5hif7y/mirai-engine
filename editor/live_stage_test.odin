package editor

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:std/base"
import "mirai:store"

@(private="file")
stage_test_write :: proc(t:^testing.T,root,path,text:string) {
    full:=fmt.tprintf("%s/%s",root,path)
    _=os.make_directory_all(filepath.dir(full))
    testing.expect(t,os.write_entire_file(full,transmute([]u8)text)==nil)
}

@(private="file")
stage_test_read :: proc(root,path:string) -> string {
    data,error:=os.read_entire_file(fmt.tprintf("%s/%s",root,path),context.temp_allocator)
    return string(data) if error==nil else "<missing>"
}

@(test)
a_stage_path_names_a_file_of_the_project_only :: proc(t:^testing.T) {
    cases:=[]struct {path:string,valid:bool}{
        {"game/player.odin",true},{"assets/props/rock (2).mesh",true},
        {"",false},{"/etc/passwd",false},{"game//a.odin",false},{"../outside.odin",false},
        {"game/./a.odin",false},{"game/../../a.odin",false},{"c:/game/a.odin",false},
        {`game\a.odin`,false},{"game/a\x00.odin",false},{"game/",false},
    }
    for c in cases {
        testing.expectf(t,live_stage_path_valid(c.path)==c.valid,"%q valid: %v",c.path,c.valid)
    }
    code:=[]struct {path:string,kept:bool}{
        {"game/player.odin",true},{"editor/tools/paint.odin",true},{"game/notes.md",false},
        {"plugins/x/runtime/a.odin",false},{"gameplay/a.odin",false},{"a.odin",false},
    }
    for c in code {
        testing.expectf(t,live_task_path(c.path)==c.kept,"%q proposed as code: %v",c.path,c.kept)
    }
    root:=base.test_folder(t,"live-stage-link");if root=="" {return}
    stage_test_write(t,root,"outside/file.odin","package game\n")
    if os.symlink(fmt.tprintf("%s/outside",root),fmt.tprintf("%s/game",root))==nil {
        paths:=make([dynamic]string,context.temp_allocator)
        for walk in Live_Walk {
            testing.expect(t,!live_walk(root,"game",walk,&paths) && len(paths)==0)
        }
    }
}

// What an agent writes in its stage is proposed by content: the files it
// changed or added, with what each one held; the project is not touched.
@(test)
a_code_stage_proposes_what_differs_and_leaves_the_project :: proc(t:^testing.T) {
    root:=base.test_folder(t,"live-stage-code");if root=="" {return}
    stages:=base.test_folder(t,"live-stage-code-stages");if stages=="" {return}
    stage_test_write(t,root,"game/player.odin","package game // before\n")
    stage_test_write(t,root,"game/same.odin","package game // same\n")
    stage_test_write(t,root,"editor/tool.odin","package editor_game\n")
    stage_test_write(t,root,"game/notes.txt","not code")
    stage_test_write(t,root,"assets/scene.scene","not code")
    stage:Live_Stage
    defer live_stage_close(&stage)
    if !testing.expect(t,live_stage_open(&stage,stages,"turn-*")) {return}
    for path in ([]string{"game/player.odin","game/same.odin","editor/tool.odin","game/notes.txt","assets/scene.scene"}) {
        stage_test_write(t,stage.folder,path,stage_test_read(root,path))
    }
    testing.expect_value(t,live_stage_index(&stage),"")
    testing.expect_value(t,len(stage.before),4)
    testing.expect(t,"assets/scene.scene" not_in stage.before)
    stage_test_write(t,stage.folder,"assets/scene.scene","edited live elsewhere")
    testing.expect(t,"game/notes.txt" in stage.before)

    stage_test_write(t,stage.folder,"game/player.odin","package game // after\n")
    stage_test_write(t,stage.folder,"game/jump.odin","package game // new\n")
    stage_test_write(t,stage.folder,"game/readme.md","not proposed")
    stage_test_write(t,stage.folder,"shaders/x.slang","not proposed")
    stage_test_write(t,stage.folder,"project.mirai","unshared")
    stage_test_write(t,stage.folder,"plugins/x/feature.odin","unshared")
    stage_test_write(t,stage.folder,"game/worlds_gen_test.odin","generated")
    stage_test_write(t,stage.folder,".hidden/x.odin","not seen")
    testing.expect(t,os.remove(fmt.tprintf("%s/editor/tool.odin",stage.folder))==nil)
    when ODIN_OS!=.Windows {stage_test_write(t,stage.folder,`game/a\b.odin`,"not proposed")}

    changes,skipped,removed,problem:=live_stage_changes(&stage,live_task_path)
    defer live_stage_changes_free(&changes)
    testing.expect_value(t,problem,"")
    testing.expect_value(t,removed,1)
    testing.expect_value(t,skipped,5 when ODIN_OS!=.Windows else 4)
    if !testing.expect_value(t,len(changes),2) {return}
    testing.expect_value(t,changes[0].path,"game/jump.odin")
    testing.expect(t,changes[0].before=={},"A new file replaces nothing")
    testing.expect_value(t,string(changes[0].data),"package game // new\n")
    testing.expect_value(t,changes[1].path,"game/player.odin")
    testing.expect(t,changes[1].before==store.address_of_bytes(transmute([]u8)string("package game // before\n")),"A changed file names what it replaces")
    testing.expect_value(t,stage_test_read(root,"game/player.odin"),"package game // before\n")
    testing.expect_value(t,stage_test_read(root,"game/jump.odin"),"<missing>")
    testing.expect_value(t,stage_test_read(root,"editor/tool.odin"),"package editor_game\n")

    folder:=strings.clone(stage.folder,context.temp_allocator)
    live_stage_close(&stage)
    testing.expect(t,!os.exists(folder),"The stage goes once closed")
}

// A guest's import finds what earlier imports of its source wrote and keeps
// the other names taken; writing over one of those is no proposal.
@(test)
an_import_stage_keeps_names_and_refuses_what_it_did_not_copy :: proc(t:^testing.T) {
    root:=base.test_folder(t,"live-stage-import");if root=="" {return}
    stages:=base.test_folder(t,"live-stage-import-stages");if stages=="" {return}
    stage_test_write(t,root,"assets/props/rock.mesh","another source's mesh")
    stage_test_write(t,root,"assets/props/deep/leaf.tex","another source's texture")
    stage_test_write(t,root,"assets/other/far.mesh","outside the folder")
    stage:Live_Stage
    defer live_stage_close(&stage)
    if !testing.expect(t,live_stage_open(&stage,stages,"import-*")) {return}
    r:asset.Registry
    defer asset.registry_destroy(&r)
    taken:Live_Stage_Assets
    if !testing.expect(t,live_stage_registry(&r,fmt.tprintf("%s/assets",root),&taken,nil)) {return}
    testing.expect_value(t,live_stage_copy_imported(&stage,&r,"props","rock.glb"),"")
    testing.expect_value(t,len(stage.before),2)
    testing.expect_value(t,stage_test_read(stage.folder,"assets/props/rock.mesh"),"")
    testing.expect_value(t,stage_test_read(stage.folder,"assets/props/deep/leaf.tex"),"")
    testing.expect_value(t,stage_test_read(stage.folder,"assets/other/far.mesh"),"<missing>")

    stage_test_write(t,stage.folder,"assets/props/rock (2).mesh","the import's mesh")
    stage_test_write(t,stage.folder,"shaders/rock.slang","a program")
    changes,skipped,removed,problem:=live_stage_changes(&stage,import_stage_asset)
    testing.expect_value(t,problem,"")
    testing.expect_value(t,skipped,1)
    testing.expect_value(t,removed,0)
    if testing.expect_value(t,len(changes),1) {
        testing.expect_value(t,changes[0].path,"assets/props/rock (2).mesh")
        testing.expect(t,changes[0].before=={})
    }
    live_stage_changes_free(&changes)

    stage_test_write(t,stage.folder,"assets/props/rock.mesh","written over")
    changes,_,_,problem=live_stage_changes(&stage,import_stage_asset)
    testing.expect(t,problem!="" && len(changes)==0,"A stand-in written over is no proposal")
    live_stage_changes_free(&changes)
    testing.expect_value(t,stage_test_read(root,"assets/props/rock.mesh"),"another source's mesh")
}

// A guest's assets are the store's, with no folder on disk: an import and a
// re-import stage what earlier imports of their source wrote from the objects
// and from what memory holds over them, keep the ids for the clips to find
// their skeletons, and keep every other name taken.
@(test)
an_import_stages_from_a_virtual_store_with_no_assets_on_disk :: proc(t:^testing.T) {
    root:=base.test_folder(t,"live-stage-virtual");if root=="" {return}
    db,opened:=store.open(fmt.tprintf("%s/store",root))
    if !testing.expect_value(t,opened,store.Error.None) {return}
    defer store.close(&db)
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    material :: proc(t:^testing.T,types:^asset.Types,id:base.Asset_Id,source:string,roughness:f32) -> []u8 {
        info:=asset.MATERIAL_DEFAULTS
        info.roughness=roughness
        imported:=asset.Import_Info{source_hash=7}
        base.text_set(imported.source[:],source)
        bytes,e:=asset.material_bytes(types,{id=id,info=info,source=&imported},context.temp_allocator)
        testing.expect_value(t,e,asset.Error.None)
        return bytes
    }
    rock:=material(t,&types,{1,1},"rock.glb",0.5)
    detail:=material(t,&types,{1,2},"rock.glb",0.5)
    edited:=material(t,&types,{1,2},"rock.glb",0.9)
    again:=material(t,&types,{1,3},"rock.glb",0.5)
    Placed :: struct {path:string,bytes:[]u8}
    entries:=make([dynamic]asset.Registry_Store_Entry,context.temp_allocator)
    for placed in ([]Placed{
        {"props/rock.mat",rock},{"props/deep/detail.mat",detail},
        {"props/tree.mat",material(t,&types,{2,1},"tree.glb",0.5)},
        {"props/gone.mat",material(t,&types,{1,4},"rock.glb",0.5)},
        {"other/far.mat",material(t,&types,{1,5},"rock.glb",0.5)},
    }) {
        address,e:=asset.object_put(&db,placed.bytes)
        testing.expect_value(t,e,asset.Error.None)
        append(&entries,asset.Registry_Store_Entry{path=placed.path,address=address})
    }
    // The store keeps the file as its object writes it again.
    stored,read:=asset.object_file(&db,entries[0].address,context.temp_allocator)
    if !testing.expect_value(t,read,asset.Error.None) {return}
    assets:=fmt.tprintf("%s/assets",root)
    guest:asset.Registry
    if !testing.expect(t,asset.registry_init(&guest,assets)) {return}
    defer asset.registry_destroy(&guest)
    if !testing.expect_value(t,asset.registry_store_set(&guest,&db,entries[:]),asset.Error.None) {return}
    testing.expect_value(t,asset.registry_memory_set(&guest,"props/deep/detail.mat",edited),asset.Error.None)
    testing.expect_value(t,asset.registry_memory_remove(&guest,"props/gone.mat"),asset.Error.None)
    Want :: struct {path,text:string}
    for pass in 0..<2 {
        if pass==1 {
            // What the first import proposed came back from the host as memory.
            testing.expect_value(t,asset.registry_memory_set(&guest,"props/rock (2).mat",again),asset.Error.None)
        }
        testing.expect(t,!os.exists(assets),"no assets on disk")
        taken,ok:=live_stage_assets_take(&guest)
        if !testing.expect(t,ok) {return}
        defer live_stage_assets_free(&taken)
        r:asset.Registry
        defer asset.registry_destroy(&r)
        if !testing.expect(t,live_stage_registry(&r,assets,&taken,&db)) {return}
        stage:Live_Stage
        defer live_stage_close(&stage)
        if !testing.expect(t,live_stage_open(&stage,root,"import-*")) {return}
        testing.expect_value(t,live_stage_copy_imported(&stage,&r,"props","rock.glb"),"")
        for want in ([]Want{
            {"assets/props/rock.mat",string(stored)},{"assets/props/deep/detail.mat",string(edited)},
            {"assets/props/tree.mat",""},{"assets/props/gone.mat","<missing>"},
            {"assets/other/far.mat","<missing>"},
            {"assets/props/rock (2).mat",string(again) if pass==1 else "<missing>"},
        }) {
            testing.expectf(t,stage_test_read(stage.folder,want.path)==want.text,"pass %d: %s",pass,want.path)
        }
        testing.expect_value(t,len(stage.before),3+pass)
        for id in ([]base.Asset_Id{{1,1},{1,2},{2,1}}) {
            _,found:=asset.registry_find(&r,id)
            testing.expectf(t,found,"pass %d: the import resolves %v",pass,id)
        }
        _,found:=asset.registry_find(&r,{1,4})
        testing.expect(t,!found,"what memory removed is not there")
    }
}

// No personal copy is ever used as a substitute for an unready guest.
@(test)
a_guest_turn_works_in_a_stage_and_reverts_no_file :: proc(t:^testing.T) {
    root:=base.test_folder(t,"live-stage-turn");if root=="" {return}
    stage_test_write(t,root,"game/player.odin","package game // before\n")
    m:=new(Ai);defer free(m)
    defer ai_code_free(m)
    m.task_count=1
    task:=&m.tasks[0];task.id=1
    defer ai_review_free(&task.review)
    guest:Live_Open
    s:=Session{ai=m,project_root=root,live=&guest}
    testing.expect(t,ai_code_begin(&s,m,task)!="","The task cannot open while a guest has no verified session")
    testing.expect(t,task.work==nil)
    testing.expect_value(t,len(task.review.transactions),0)
    testing.expect_value(t,stage_test_read(root,"game/player.odin"),"package game // before\n")
    s.mode=.Edit
    testing.expect_value(t,ai_review_file_revert(&s,m,task,"game/player.odin"),AI_GUEST_FILES)
}
