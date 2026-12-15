package importer

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "mirai:asset"
import anim "mirai:std/anim"
import "mirai:std/base"
import "mirai:std/serial"

// The documents of an import (materials, skeletons, clips, scenes) are edited
// in the project after it. Each import writes them as the source gives them,
// their baseline: the first time as they are, and every later time followed
// onto the file there: the file keeps what was changed in it after the last
// import. A material keeps the fields changed over what its source gave, its
// overlays and hidden names; a skeleton keeps the body parts set by hand and
// the sockets added to it on bones it still has; a clip keeps the root set by
// hand while its bone is still in its skeleton. Any document keeps the owner
// its file has, so one taken out of its prefab stays out. Any other document,
// and what of a skeleton or a clip is not kept, is written over.

Document_Backups :: struct {
    entries:[dynamic]Document_Backup,
    seen:map[string]bool,
    folders:map[string]string,
}

@(private="file")
Document_Backup :: struct {path,backup:string}

document_backups_begin :: proc() -> Document_Backups {
    return {
        entries=make([dynamic]Document_Backup,context.temp_allocator),
        seen=make(map[string]bool,context.temp_allocator),
        folders=make(map[string]string,context.temp_allocator),
    }
}

// Keeps what path holds before it is written over, or that it was not there,
// for document_backups_finish. move: the file is replaced whole and moves
// aside instead of being copied.
document_backup :: proc(b:^Document_Backups,path:string,move:=false) -> asset.Error {
    if b==nil {return .None}
    if b.seen[path] {return .None}
    allocator:=b.entries.allocator
    if reserve(&b.seen,len(b.seen)+1)!=nil {return .Out_Of_Memory}
    backup:string
    _,stat_error:=os.stat(path,context.temp_allocator)
    if stat_error==nil {
        parent:=filepath.dir(path)
        folder:=b.folders[parent]
        if folder=="" {
            if reserve(&b.folders,len(b.folders)+1)!=nil {return .Out_Of_Memory}
            dir,dir_error:=os.make_directory_temp(parent,".mirai-restore-",allocator)
            if dir_error!=nil {return .IO}
            folder=dir
            b.folders[strings.clone(parent,allocator)]=dir
        }
        backup=fmt.aprintf("%s/%d",folder,len(b.entries),allocator=allocator)
        if !move || os.rename(path,backup)!=nil {
            if os.copy_file(backup,path)!=nil {return .IO}
        }
    } else if stat_error!=.Not_Exist {return .IO}
    kept:=strings.clone(path,allocator)
    if _,error:=append(&b.entries,Document_Backup{kept,backup});error!=nil {return .Out_Of_Memory}
    b.seen[kept]=true
    return .None
}

// On a failed restore, keep the backup for recovery and report where it is.
document_backups_finish :: proc(b:^Document_Backups,committed:bool) -> (path,backup:string) {
    if !committed {
        for at:=len(b.entries)-1;at>=0;at-=1 {
            entry:=b.entries[at]
            if entry.backup!="" {
                if os.rename(entry.backup,entry.path)==nil {continue}
            } else {
                error:=os.remove(entry.path)
                if error==nil || error==.Not_Exist {continue}
            }
            if path=="" {path,backup=entry.path,entry.backup}
        }
    }
    if path=="" {
        for _,folder in b.folders {_=os.remove_all(folder)}
    }
    return
}

// An explicit reimport preserves ownership even if the old rows cannot be read.
@(private)
previous_document :: proc(previous:^asset.Asset,target:string,owner:base.Asset_Id,decided:bool) -> (base.Asset_Id,asset.Error) {
    error:=asset.asset_load(previous,target,context.temp_allocator)
    if !decided {
        if error==.None {return previous.blob.header.owner,error}
        if error==.Version {
            if header,e:=asset.header_load(target);e==.None {return header.owner,error}
        }
    }
    return owner,error
}

// Writes the material the import gives as given to target, or follows the
// material target holds (document_follow).
@(private)
material_follow_save :: proc(types:^asset.Types,given:asset.Material_Desc,target:string,decided:=false) -> asset.Error {
    previous:asset.Asset
    desc:=given
    loaded:asset.Error
    desc.owner,loaded=previous_document(&previous,target,given.owner,decided)
    defer if loaded==.None {asset.asset_close(&previous)}
    if loaded==.None && previous.blob.header.id==given.id {
        if kept,kept_error:=asset.material_view(&previous,types);kept_error==.None {
            desc.info=asset.material_follow(types,kept,given.imported^ if given.imported!=nil else given.info)
            desc.parameters=asset.material_parameters_follow(kept,given.imported_parameters,context.temp_allocator)
            desc.overlays,desc.hidden=kept.overlays,kept.hidden
        }
    }
    return asset.material_save(target,types,desc)
}

// Writes the document whose baseline is the file in baseline to target, or
// follows the file target has. skeletons: the baselines the clips of an
// animation may play on, else registry has them. decided: the owner of the
// baseline wins over the one of the file (Import_Settings.parts decides it
// again). The warning, in the temp allocator, says what of the file could not
// be kept.
document_follow :: proc(types:^asset.Types,kind:asset.Fourcc,baseline:[]u8,target:string,skeletons:map[base.Asset_Id]string,registry:^asset.Registry,decided:=false) -> (warning:string,error:asset.Error) {
    given:asset.Asset
    asset.asset_open(&given,baseline,context.temp_allocator) or_return
    defer asset.asset_close(&given)
    if kind==asset.KIND_MATERIAL {
        view:=asset.material_view(&given,types) or_return
        desc:=asset.Material_Desc{id=given.blob.header.id,owner=given.blob.header.owner,info=view.info^,imported=view.imported,parameters=view.parameters,imported_parameters=view.imported_parameters,source=view.source}
        return "",material_follow_save(types,desc,target,decided)
    }
    previous:asset.Asset
    owner,loaded:=previous_document(&previous,target,given.blob.header.owner,decided)
    defer if loaded==.None {asset.asset_close(&previous)}
    id:=given.blob.header.id
    switch kind {
    case asset.KIND_SKELETON:
        view:=asset.skeleton_view(&given,types) or_return
        kept:^asset.Skeleton_View
        kept_view:asset.Skeleton_View
        view_error:=loaded
        if loaded==.None {
            kept_view,view_error=asset.skeleton_view(&previous,types)
            if view_error==.None {kept=&kept_view}
        }
        if view_error==.Version {warning=fmt.tprintf("%s: %s. The body parts, axes and sockets set by hand on it were not kept. Set them again.",target,asset.file_error_text(view_error,target))}
        body:asset.Skeleton_Body
        body_parts:[len(anim.Body_Part)]asset.Skeleton_Body_Part
        count,_:=skeleton_body(kept,view.bones,&body,&body_parts)
        sockets:=make([dynamic]asset.Skeleton_Socket,context.temp_allocator)
        append(&sockets,..view.sockets)
        skeleton_sockets_kept(kept,view.bones,&sockets)
        return warning,asset.skeleton_save(target,types,{id=id,owner=owner,bones=view.bones,sockets=sockets[:],body=&body if count>0 else nil,body_parts=body_parts[:count],source=view.source})
    case asset.KIND_ANIMATION:
        view:=asset.animation_view(&given,types) or_return
        clips,editable:=asset.animation_descs(view,context.temp_allocator)
        if !editable {break}
        view_error:=loaded
        if loaded==.None {
            kept:asset.Animation_View
            kept,view_error=asset.animation_view(&previous,types)
            for &clip in clips {
                for &old in kept.clips {
                    if base.text_get(old.name[:])!=clip.name || !old.root.translation && !old.root.rotation {continue}
                    scratch:mem.Dynamic_Arena
                    mem.dynamic_arena_init(&scratch)
                    defer mem.dynamic_arena_destroy(&scratch)
                    context.temp_allocator=mem.dynamic_arena_allocator(&scratch)
                    bones,found:=skeleton_bones(types,clip.skeleton,skeletons,registry)
                    if !found || asset.skeleton_bone_index(bones,old.root.bone)>=0 {clip.root=old.root}
                    break
                }
            }
        }
        if view_error==.Version {warning=fmt.tprintf("%s: %s. The root bones set by hand on its clips were not kept. Set them again.",target,asset.file_error_text(view_error,target))}
        return warning,asset.animation_save(target,types,{id=id,owner=owner,clips=clips,source=view.source})
    }
    // Any other document is the baseline, with the owner of its file, as a working document is written.
    data:=asset.document_written_as(baseline,asset.WORKING_CODECS,context.temp_allocator) or_return
    if owner!=given.blob.header.owner {asset.header_owner_set(data,owner) or_return}
    if _,write_error:=serial.file_write_changed(target,data);write_error!=.None {return "",.IO}
    return "",.None
}

// The bones of a skeleton written in this import or already in the registry.
// In the temp allocator.
@(private)
skeleton_bones :: proc(types:^asset.Types,id:base.Asset_Id,skeletons:map[base.Asset_Id]string,registry:^asset.Registry) -> (bones:[]asset.Skeleton_Bone,found:bool) {
    a:asset.Asset
    if path:=skeletons[id];path!="" {
        if asset.asset_load(&a,path,context.temp_allocator)!=.None {return}
    } else {
        if registry==nil {return}
        file,known:=asset.registry_find(registry,id)
        if !known {return}
        data,error:=asset.registry_read(registry,file.path,context.temp_allocator)
        if error!=.None || asset.asset_open(&a,data,context.temp_allocator)!=.None {return}
    }
    view,error:=asset.skeleton_view(&a,types)
    if error!=.None {return}
    return view.bones,true
}

// The sockets of the file an import replaces that it does not make again (one a person or an agent
// added, such as where a weapon hangs), on a bone it still has. Those it makes (named by the
// source, bone.*, grips) are made again from the source.
@(private)
skeleton_sockets_kept :: proc(previous:^asset.Skeleton_View,bones:[]asset.Skeleton_Bone,sockets:^[dynamic]asset.Skeleton_Socket) {
    if previous==nil {return}
    made:=len(sockets)
    for &socket in previous.sockets {
        name:=base.text_get(socket.name[:])
        if strings.has_prefix(name,"bone.") {continue}
        again:=false
        for &other in sockets[:made] {if other.name==socket.name {again=true;break}}
        if again {continue}
        for &bone in bones {if bone.path==socket.bone {append(sockets,socket);break}}
    }
}

// The body of an imported skeleton: found on its bones, keeping the parts a
// person set in the file it replaces when their bones are still there.
// Returns how many parts it wrote, 0 for a skeleton without a body, and the map they come from.
@(private)
skeleton_body :: proc(previous_file:^asset.Skeleton_View,bones:[]asset.Skeleton_Bone,body:^asset.Skeleton_Body,parts:^[len(anim.Body_Part)]asset.Skeleton_Body_Part) -> (count:int,map_:anim.Body_Map) {
    previous:=anim.body_map_empty()
    if previous_file!=nil {
        previous=asset.skeleton_body_map(bones,previous_file.body,previous_file.body_parts)
        for part in anim.Body_Part {if part not_in previous.manual {previous.bones[part],previous.confidence[part]=-1,0}}
    }
    found:bool
    map_,found=asset.skeleton_body_detect(bones,previous)
    if !found {return 0,map_}
    count,_=asset.skeleton_body_rows(bones,map_,body,parts)
    return count,map_
}
