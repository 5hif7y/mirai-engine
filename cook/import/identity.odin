package importer

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "mirai:asset"
import "mirai:cook/textures"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

// Which asset each part of a source is and where it is written. Every part is
// a file of the folder of the outputs (Import_Options.documents and the folder
// of the import under it), named after what the source calls it. The file an
// import of the same source wrote there before for a part of that kind and
// name (its Import_Info) is that part: importing the source again writes over
// it and keeps its id and whether it is a part of the prefab; a part without
// one gets a new file and a random id. Each part is written to the scratch
// folder of the import first and moved over its file once whole; a failure
// gives back every file it wrote over and removes those it made.

// What an import writes, before its file and id are known.
@(private)
Part :: struct {
    kind:asset.Fourcc,
    name:string,      // in the source: the mesh, the material, the image
    index:int,        // among those of its kind in the source
    extension:string,
    only:bool,        // the one of its kind of the import, named after it (the prefab and the clips of a model)
    content:u64,      // of a texture, what it is built from and how (texture_content); 0: none
    origin:string,    // the file it is made from apart from the source (an image file, path_key); "": the source
    output:int,       // what the import lists for it (Writer.outputs)
    given:bool,       // an output this import gave before (Writer.given), written then
    decided:bool,     // an import of the source wrote it before: part says whether it is a part of the root
    part:bool,
    id:base.Asset_Id,
    owner:base.Asset_Id,
    path:string,      // where it is written, in the scratch folder of the import
    target:string,    // its file in the folder of the outputs
}

// What the import gives: an asset of the source.
@(private)
Output :: struct {
    kind:asset.Fourcc,
    name:string,
    index:int,
    id:base.Asset_Id,
    content:u64,  // Part.content
    written:bool, // a texture whose file this import wrote or kept (model_take)
}

// Starts the import of the source at path: the folder of its outputs
// (options.documents, and folder under it: where the outputs of the import
// go, "" in it), the scratch folder its parts are written in and the assets
// of the root the clips it writes find their skeletons among.
@(private)
writer_source :: proc(w:^Writer,path,folder:string) -> bool {
    w.path=path
    w.keep=context.temp_allocator
    w.origin=path_key(path)
    w.source=filepath.base(w.origin)
    w.outputs.allocator=context.temp_allocator
    w.targets.allocator=context.temp_allocator
    w.paths.allocator=context.temp_allocator
    w.origins.allocator=context.temp_allocator
    w.backups=document_backups_begin()
    documents:=w.options.documents
    if documents=="" {return writer_fail(w,.Write,"%s: an import writes its assets in a folder of the assets of a project: give it one (Import_Options.documents)",path)}
    w.folder=documents if folder=="" else fmt.tprintf("%s/%s",documents,folder)
    w.registry=w.options.registry
    if w.registry==nil && w.options.root!="" {
        w.registry=new(asset.Registry,context.temp_allocator)
        asset.registry_init(w.registry,project.folder_path(w.options.root,.Assets,context.temp_allocator),"",context.temp_allocator)
        asset.registry_scan(w.registry)
    }
    // Beside the outputs, on their volume: a part moves over its file without being copied.
    under:=""
    if w.options.root!="" {
        under=project.path(w.options.root,".mirai/tmp",allocator=context.temp_allocator)
        if os.make_directory_all(under)!=nil {under=""}
    }
    scratch,scratch_error:=os.make_directory_temp(under,"import-*",w.keep)
    if scratch_error!=nil {return writer_fail(w,.Write,"%s: the folder its parts are written in before they move to the assets could not be made: %v",path,scratch_error)}
    w.scratch=scratch
    return true
}

// The file a part is written to before it moves to its file.
@(private)
scratch_path :: proc(w:^Writer,id:base.Asset_Id,extension:string) -> string {
    text:[base.ASSET_ID_TEXT]u8
    return fmt.tprintf("%s/%s%s",w.scratch,base.asset_id_format(id,text[:]),extension)
}

// Gives each part its asset and its files (part_target). What the import
// gives is listed in w.outputs. A part of the kind, name and origin of one of
// the first w.given outputs, or of the kind, name and index of a later one,
// is that one (given): an output is listed once however many times it is
// asked for. So is a texture of the content of one listed before, whatever
// its name: the models of an import that share an image share its texture.
@(private)
parts_plan :: proc(w:^Writer,parts:[]Part) {
    each: for &p in parts {
        if !p.only {
            for output,at in w.outputs {
                same:=p.content!=0 && output.content==p.content && output.kind==p.kind
                if !same && (output.kind!=p.kind || output.name!=p.name || at<w.given && w.origins[at]!=p.origin || at>=w.given && output.index!=p.index) {continue}
                p.id,p.output,p.path,p.target,p.given=output.id,at,w.paths[at],w.targets[at],true
                continue each
            }
        }
        p.id=writer_id(w)
        p.target=part_target(w,&p)
        p.path=scratch_path(w,p.id,p.extension)
        p.output=len(w.outputs)
        append(&w.outputs,Output{kind=p.kind,name=strings.clone(p.name,w.keep),index=p.index,id=p.id,content=p.content})
        append(&w.paths,strings.clone(p.path,w.keep))
        append(&w.targets,strings.clone(p.target,w.keep))
        append(&w.origins,strings.clone(p.origin,w.keep))
    }
}

// The file of a part in the folder of the outputs: its name there, then its
// name with " (2)" and on before the extension, the first that no part of
// this import took and that no other file holds. A file there that an import
// of this source wrote for a part of this kind and name is the part, and
// gives it its id and whether it is a part of the root.
@(private)
part_target :: proc(w:^Writer,p:^Part) -> string {
    file:=fmt.tprintf("%s%s",asset.safe_path(p.name),p.extension)
    slash:=strings.last_index_byte(file,'/')
    under,last:=file[:slash+1],file[slash+1:]
    stem,extension:=filepath.stem(last),filepath.ext(last)
    for at:=1;;at+=1 {
        name:=fmt.tprintf("%s%s%s",under,stem,extension) if at==1 else fmt.tprintf("%s%s (%d)%s",under,stem,at,extension)
        key:=strings.to_lower(name,context.temp_allocator)
        if w.names[key] {continue}
        joined,_:=filepath.join({w.folder,name},context.temp_allocator)
        candidate,_:=strings.replace_all(joined,"\\","/",context.temp_allocator)
        if os.exists(candidate) {
            header,info,imported,error:=asset.import_peek(candidate,&w.types)
            if error!=.None || !imported || header.kind!=p.kind || !text_is(info.source[:],w.source) || !text_is(info.name[:],p.name) {continue}
            p.id,p.decided,p.part=header.id,true,header.owner!={}
        }
        if w.names==nil {w.names=make(map[string]bool,w.keep)}
        w.names[strings.clone(key,w.keep)]=true
        if folder:=filepath.dir(candidate);!os.is_dir(folder) {_=os.make_directory_all(folder)}
        return candidate
    }
}

// Whether a text field holds text, as text_set would write it there. The field
// is cut the same way: a file may hold a text that fills it, without a NUL.
@(private)
text_is :: proc(field:[]u8,text:string) -> bool {
    held,written:[260]u8
    base.text_set(held[:len(field)],base.text_get(field))
    base.text_set(written[:len(field)],text)
    return held==written
}

// The id, the scratch file and the output of the root of an import: the
// asset of kind an import of the source wrote before as name, else a new one.
@(private)
root_take :: proc(w:^Writer,kind:asset.Fourcc,name,extension:string) -> (id:base.Asset_Id,path:string,output:int) {
    parts:=[1]Part{{kind=kind,name=name,extension=extension,only=true}}
    parts_plan(w,parts[:])
    return parts[0].id,parts[0].path,parts[0].output
}

// Compare in chunks so reimporting a large mesh needs no second copy in memory.
@(private="file")
output_unchanged :: proc(file,target:string) -> bool {
    old,error:=serial.file_open_read(target)
    if error!=.None {return false}
    defer serial.file_close(old)
    staged,opened:=serial.file_open_read(file)
    if opened!=.None {return false}
    defer serial.file_close(staged)
    size,known:=serial.file_size(old)
    length,sized:=serial.file_size(staged)
    if !known || !sized || size!=length {return false}
    a,b:[16384]u8
    for at:=i64(0);at<size;at+=len(a) {
        n:=min(size-at,i64(len(a)))
        if !serial.file_read_at(old,at,a[:n]) || !serial.file_read_at(staged,at,b[:n]) ||
           mem.compare(a[:n],b[:n])!=0 {return false}
    }
    return true
}

// Moves the output written at file to its file: a document (a material, a
// skeleton, clips, a prefab) follows the file it replaces (document_follow),
// keeping what was changed in it after the last import; any other asset
// takes its place. False, with the writer failed, when it cannot be written.
@(private)
writer_put :: proc(w:^Writer,output:int,file:string) -> bool {
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,block_size=64<<10,out_band_size=64<<10)
    defer mem.dynamic_arena_destroy(&scratch)
    context.temp_allocator=mem.dynamic_arena_allocator(&scratch)
    o:=w.outputs[output]
    target:=w.targets[output]
    if !followed(o.kind) && output_unchanged(file,target) {
        _=os.remove(file)
        return true
    }
    writer_backup(w,output) or_return
    if !followed(o.kind) {
        if os.rename(file,target)!=nil {
            data,read_error:=serial.file_read(file,context.temp_allocator)
            if read_error!=.None || serial.file_write_atomic(target,data)!=.None {return writer_fail(w,.Write,"%s could not be written",target)}
            _=os.remove(file)
        }
        return true
    }
    baseline,read_error:=asset.asset_file_read(file,context.temp_allocator)
    if read_error!=.None {return writer_fail(w,.Write,"%s could not be read: %v",file,read_error)}
    warning,follow_error:=document_follow(&w.types,o.kind,baseline,target,w.followed,w.registry,decided=w.report.settings.parts!=.Auto)
    if follow_error!=.None {return save_failed(w,follow_error,target)}
    if warning!="" {writer_warn(w,"%s",warning)}
    if o.kind==asset.KIND_SKELETON {w.followed[o.id]=target}
    _=os.remove(file)
    return true
}

// writer_put of a material given as desc, followed onto its file without a file of its own first.
@(private)
writer_put_material :: proc(w:^Writer,output:int,desc:asset.Material_Desc) -> bool {
    writer_backup(w,output) or_return
    target:=w.targets[output]
    if error:=material_follow_save(&w.types,desc,target,decided=w.report.settings.parts!=.Auto);error!=.None {return save_failed(w,error,target)}
    return true
}

// Keeps what the file of output holds, to give it back if the import fails.
@(private)
writer_backup :: proc(w:^Writer,output:int) -> bool {
    target:=w.targets[output]
    if error:=document_backup(&w.backups,target,move=!followed(w.outputs[output].kind));error!=.None {return writer_fail(w,.Write,"%s could not be kept before writing over it: %v",target,error)}
    return true
}

// Whether a kind is a document the import follows (document_follow): what
// people and agents edit after it (materials, skeletons, clips, prefabs,
// texts, prompts). Meshes, textures, sounds and fonts are made again whole.
followed :: proc "contextless" (kind:asset.Fourcc) -> bool {
    return kind!=asset.KIND_MESH && kind!=asset.KIND_TEXTURE && kind!=asset.KIND_SOUND && kind!=asset.KIND_FONT
}

// Keeps what the import wrote: the files it wrote over are let go.
@(private)
writer_finish :: proc(w:^Writer) -> bool {
    path,backup:=document_backups_finish(&w.backups,true)
    if path!="" {return writer_fail(w,.Write,"%s was written, and what it held before is still at %s",path,backup)}
    return true
}

// Gives back every file the import wrote over and removes those it made.
@(private)
writer_rollback :: proc(w:^Writer) {
    if path,backup:=document_backups_finish(&w.backups,false);path!="" {
        writer_warn(w,"%s could not be given back what it held before the import: it is at %s",path,backup)
    }
}

// Lets the writer go: its types and its scratch folder.
@(private)
writer_close :: proc(w:^Writer) {
    for name in w.programs {delete(name,w.allocator)}
    for name,path in w.helpers {delete(name,w.allocator);delete(path,w.allocator)}
    delete(w.programs)
    delete(w.helpers)
    textures.gpu_context_destroy(&w.gpu)
    if w.scratch!="" {_=os.remove_all(w.scratch)}
    asset.types_destroy(&w.types)
}

@(private)
writer_id :: proc(w:^Writer) -> base.Asset_Id {return base.asset_id_random(&w.rng)}

// An absolute path with forward slashes: how files are compared.
path_key :: proc(path:string) -> string {
    absolute,error:=filepath.abs(path,context.temp_allocator)
    if error!=nil {absolute=path}
    cleaned,_:=filepath.clean(absolute,context.temp_allocator)
    slashed,_:=strings.replace_all(cleaned,"\\","/",context.temp_allocator)
    return strings.clone(slashed,context.temp_allocator)
}

// The project or the plugin whose assets folder has the file at path: the
// folder that holds the nearest assets folder above it. False for a file in
// no assets folder.
source_root :: proc(path:string,allocator:=context.allocator) -> (root:string,ok:bool) {
    names:=project.FOLDER_NAMES
    folder:=project.path_absolute(path,context.temp_allocator)
    for {
        parent:=filepath.dir(folder)
        if parent==folder {return}
        if filepath.base(parent)==names[.Assets] {return strings.clone(filepath.dir(parent),allocator),true}
        folder=parent
    }
}

@(private)
kind_name :: proc(kind:asset.Fourcc) -> string {
    if info,found:=asset.kind_info(kind);found {return info.name}
    return "asset"
}
