package asset

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

@(private)
VERIFY_CHARACTER_KIND :: Fourcc(u32('C')|u32('H')<<8|u32('A')<<16|u32('R')<<24)

// Whether an asset holds what its kind allows: its hash, chunks that decode,
// tables that agree with each other, the dependencies its values name and,
// of a kind the engine defines, its version and the rules of the kind, as
// rows of one table that name rows of another. "" when it does, else why not,
// in temp memory. path: the file of the asset, where the source of one of a
// version this build does not read is looked for; "" for one in memory, which
// looks for nothing. A value against the limits of its schema is the caller's
// to check, on the columns this leaves decoded.
verify :: proc(a:^Asset,types:^Types,path:string) -> string {
    header:=a.blob.header
    if info,mismatch:=kind_mismatch(header.kind,header.kind_version);mismatch {
        if path=="" {return version_mismatch(info.name,info.version,header.kind_version)}
        return version_message(a,types,path,allocator=context.temp_allocator)
    }
    if path!="" && !scene_path_matches(path,header.kind) {return "expected a .scene for a level or a .prefab for a prefab"}
    if !blob_verify_hash(&a.blob) {return error_text(.Hash)}
    for &table in a.tables {
        for _,column in table.columns {
            if _,error:=asset_column_data(a,&table,column);error!=.None {
                if error==.Version {return error_text(error)}
                return fmt.tprintf("table %s: a chunk cannot be decompressed",table.name)
            }
        }
    }
    doc:Document
    if error:=document_from_asset(&doc,a);error!=.None {return error_text(error)}
    defer document_destroy(&doc)
    if document_check(&doc)!=.None {return "the tables contradict each other"}
    derived:[dynamic]base.Asset_Id
    defer delete(derived)
    if document_dependencies(&doc,&derived)!=.None {return "a row has too many references"}
    same:=len(derived)==len(a.dependencies)
    for id,at in derived {same&&=at<len(a.dependencies) && a.dependencies[at]==id}
    if !same {return "the stored dependencies are not the ones its values name"}
    switch a.blob.header.kind {
    case KIND_MESH:
        view,error:=mesh_view(a,types)
        if error==.Version {return error_text(error)}
        if error!=.None {return "mesh: counts or ranges outside their tables"}
        if !mesh_check_indices(view) {return "mesh: an index, slot, weight or position out of range"}
    case KIND_TEXTURE:
        if _,error:=texture_view(a,types);error!=.None {return "texture: inconsistent size, format, layers or levels"}
    case KIND_MATERIAL:
        if _,error:=material_view(a,types);error!=.None {return "material: a value out of range or an invalid name"}
    case KIND_SCENE,KIND_PREFAB:
        view,error:=scene_view(a,types)
        if error!=.None {return "scene: a component table names rows that do not exist or are out of order"}
        if scene_view_check(view)!=.None {return "scene: repeated ids, missing or cyclic parents, or prefab records without an entity"}
        roots:=0
        for parent in view.parents {roots+=int(parent==0)}
        if asset_prefab(a) && roots!=1 {return fmt.tprintf("scene: a prefab with %d roots: put its entities under one in the editor, or make it a scene there",roots)}
    case KIND_ANIMATION:
        view,error:=animation_view(a,types)
        if error!=.None {return "animation: an invalid range, key or name"}
        if path!="" {
            if reason:=verify_animation_skeletons(view,types,path);reason!="" {return reason}
        }
    case KIND_SKELETON:
        if _,error:=skeleton_view(a,types);error!=.None {return "skeleton: an invalid hierarchy, transform or bone reference"}
    case KIND_SOUND:
        if _,error:=sound_view(a,types);error!=.None {return "sound: inconsistent channels, sample rate, loop start, lossless data or file"}
    case KIND_UI:
        if !ui_check(a,types) {return "interface: nodes out of preorder or without a box, or a style, image, animation, track or key that does not exist"}
    case KIND_FONT:
        if _,error:=font_view(a,types);error!=.None {return "font: the file is not a TrueType or OpenType font with the outlines it declares"}
    case KIND_STRINGS:
        if _,error:=strings_view(a,types);error!=.None {return "strings: an empty or repeated language or key, or an entry out of order, repeated, or outside the text or the UTF-8"}
    case KIND_PROMPTS:
        if _,error:=prompts_view(a,types);error!=.None {return "prompts: a family or an entry that does not exist, a key too many or too few, a part outside its texture, or a repeated entry"}
    case KIND_RECORDS:
        if _,error:=records_view(a,types);error!=.None {return "records: no type of rows, columns that are not valid (a name that is not a word or is there twice, options that do not fit its kind) or that a table of rows of another's type has, no defaults, a row with the id 0, a repeated id or name, or a name that is not a word"}
    case VERIFY_CHARACTER_KIND:
        if path!="" {
            if assets_dir,found:=verify_assets_root(path);found {
                registry:Registry
                if registry_init(&registry,assets_dir,"",context.temp_allocator) {
                    defer registry_destroy(&registry)
                    if registry_scan(&registry)==.None {
                        if reason:=verify_character_bindings(a,types,&registry);reason!="" {return reason}
                    }
                }
            }
        }
    }
    return ""
}

// Whether clip clip_index of anim_view binds at least one bone track to a bone
// of skel_view. Clips that contain only non-bone tracks (morphs, curves or
// component fields) are allowed.
verify_clip_skeleton_binding :: proc(anim_view:Animation_View,clip_index:int,skel_view:Skeleton_View) -> bool {
    if clip_index<0 || clip_index>=len(anim_view.clips) {return false}
    clip:=anim_view.clips[clip_index]
    if u64(clip.first_track)+u64(clip.track_count)>u64(len(anim_view.tracks)) {return false}
    tracks:=anim_view.tracks[clip.first_track:][:clip.track_count]
    bone_tracks,matched,other_tracks:=0,0,0
    for &track in tracks {
        target:=base.text_get(track.target[:])
        is_bone:=(track.property==.Position || track.property==.Rotation || track.property==.Scale) &&
            !strings.contains(target,ANIMATION_MORPH_PATH) && !strings.contains(target,ANIMATION_FIELD_PATH)
        if !is_bone {other_tracks+=1;continue}
        bone_tracks+=1
        if skeleton_bone_index(skel_view.bones,track.target)>=0 {matched+=1}
    }
    if bone_tracks==0 && other_tracks>0 {return true}
    return matched>0
}

// Verifies a .character asset's clip references against its .anim libraries in
// registry and, when the target .skeleton (explicit skeleton or clip.skeleton)
// is present in registry, checks that at least one bone track of each
// referenced clip matches a bone in that skeleton. Returns "" when valid, or an
// error description in temp memory.
verify_character_bindings :: proc(a:^Asset,types:^Types,registry:^Registry,skeleton:base.Asset_Id={},library_override:base.Asset_Id={}) -> string {
    if a==nil || types==nil || registry==nil || a.blob.header.kind!=VERIFY_CHARACTER_KIND {return ""}
    scratch:=context.temp_allocator
    Clip_Ref :: struct {library:base.Asset_Id,clip,source:string}
    refs:=make([dynamic]Clip_Ref,scratch)
    default_anim:base.Asset_Id
    if data,type,stride,rows,ok:=verify_table_rows(a,"info");ok && rows>0 {
        if id,got:=verify_field_asset(&a.schema,type,data[:stride],"animation");got {default_anim=id}
    }
    if library_override!={} {default_anim=library_override}
    alt_libs:=make([dynamic]base.Asset_Id,scratch)
    if data,type,stride,rows,ok:=verify_table_rows(a,"libraries");ok {
        for r in 0..<rows {
            row:=data[r*stride:][:stride]
            if id,got:=verify_field_asset(&a.schema,type,row,"animation");got && id!={} {append(&alt_libs,id)}
        }
    }
    add_ref :: proc(refs:^[dynamic]Clip_Ref,lib:base.Asset_Id,clip,source:string) {
        if clip!="" {append(refs,Clip_Ref{lib,clip,source})}
    }
    if data,type,stride,rows,ok:=verify_table_rows(a,"clips");ok {
        blends:=make([dynamic]string,scratch)
        for r in 0..<rows {
            row:=data[r*stride:][:stride]
            row_lib,_:=verify_field_asset(&a.schema,type,row,"animation")
            effective:=row_lib if row_lib!={} else default_anim
            clip,_:=verify_field_text(&a.schema,type,row,"clip")
            clear(&blends)
            verify_field_texts(&a.schema,type,row,"blend",&blends)
            add_ref(&refs,effective,clip,"clips")
            for b in blends {add_ref(&refs,effective,b,"clips.blend")}
            if row_lib=={} && library_override=={} {
                for alt in alt_libs {
                    add_ref(&refs,alt,clip,"libraries")
                    for b in blends {add_ref(&refs,alt,b,"libraries")}
                }
            }
        }
    }
    if data,type,stride,rows,ok:=verify_table_rows(a,"chooser");ok {
        for r in 0..<rows {
            row:=data[r*stride:][:stride]
            row_lib,_:=verify_field_asset(&a.schema,type,row,"library")
            effective:=row_lib if row_lib!={} else default_anim
            clip,_:=verify_field_text(&a.schema,type,row,"clip")
            add_ref(&refs,effective,clip,"chooser")
        }
    }
    if data,type,stride,rows,ok:=verify_table_rows(a,"layers");ok {
        for r in 0..<rows {
            row:=data[r*stride:][:stride]
            row_lib,_:=verify_field_asset(&a.schema,type,row,"animation")
            effective:=row_lib if row_lib!={} else default_anim
            if clip,got:=verify_field_text(&a.schema,type,row,"clip");got {add_ref(&refs,effective,clip,"layers")}
            if ref_clip,got:=verify_field_text(&a.schema,type,row,"reference_clip");got {add_ref(&refs,effective,ref_clip,"layers.reference_clip")}
        }
    }
    if data,type,stride,rows,ok:=verify_table_rows(a,"actions");ok {
        for r in 0..<rows {
            row:=data[r*stride:][:stride]
            row_lib,_:=verify_field_asset(&a.schema,type,row,"animation")
            effective:=row_lib if row_lib!={} else default_anim
            clip,_:=verify_field_text(&a.schema,type,row,"clip")
            add_ref(&refs,effective,clip,"actions")
        }
    }
    if data,type,stride,rows,ok:=verify_table_rows(a,"space_samples");ok {
        for r in 0..<rows {
            row:=data[r*stride:][:stride]
            row_lib,_:=verify_field_asset(&a.schema,type,row,"animation")
            effective:=row_lib if row_lib!={} else default_anim
            clip,_:=verify_field_text(&a.schema,type,row,"clip")
            add_ref(&refs,effective,clip,"space_samples")
        }
    }
    if len(refs)==0 {return ""}

    Cached_Anim :: struct {file:Asset,view:Animation_View,path:string,reason:string,ok:bool}
    Cached_Skeleton :: struct {file:Asset,view:Skeleton_View,path:string,ok:bool}
    anims:=make(map[base.Asset_Id]Cached_Anim,scratch)
    skels:=make(map[base.Asset_Id]Cached_Skeleton,scratch)
    defer {
        for _,&entry in anims {if entry.ok {asset_close(&entry.file)}}
        for _,&entry in skels {if entry.ok {asset_close(&entry.file)}}
    }

    load_anim :: proc(anims:^map[base.Asset_Id]Cached_Anim,types:^Types,registry:^Registry,id:base.Asset_Id) -> ^Cached_Anim {
        if existing,seen:=&anims[id];seen {return existing}
        entry:Cached_Anim
        record,found:=registry_find(registry,id)
        if !found {
            id_text:[base.ASSET_ID_TEXT]u8
            entry.reason=fmt.tprintf("missing .anim library %s",base.asset_id_format(id,id_text[:]))
        } else if record.state!=.Asset || record.kind!=KIND_ANIMATION {
            entry.reason=fmt.tprintf("%s is not a valid .anim asset",record.path)
        } else if bytes,read_err:=registry_read(registry,record.path,context.temp_allocator);read_err!=.None {
            entry.reason=fmt.tprintf("%s could not be read (%s)",record.path,error_text(read_err))
        } else if open_err:=asset_open(&entry.file,bytes,context.temp_allocator);open_err!=.None {
            entry.reason=fmt.tprintf("%s failed to open (%s)",record.path,error_text(open_err))
        } else if view,view_err:=animation_view(&entry.file,types);view_err!=.None {
            asset_close(&entry.file)
            entry.reason=fmt.tprintf("%s is not a valid .anim (%s)",record.path,error_text(view_err))
        } else {
            entry.view,entry.path,entry.ok=view,record.path,true
        }
        anims[id]=entry
        return &anims[id]
    }

    load_skel :: proc(skels:^map[base.Asset_Id]Cached_Skeleton,types:^Types,registry:^Registry,id:base.Asset_Id) -> ^Cached_Skeleton {
        if existing,seen:=&skels[id];seen {return existing}
        entry:Cached_Skeleton
        if record,found:=registry_find(registry,id);found && record.state==.Asset && record.kind==KIND_SKELETON {
            if bytes,read_err:=registry_read(registry,record.path,context.temp_allocator);read_err==.None {
                if asset_open(&entry.file,bytes,context.temp_allocator)==.None {
                    if view,view_err:=skeleton_view(&entry.file,types);view_err==.None {
                        entry.view,entry.path,entry.ok=view,record.path,true
                    } else {
                        asset_close(&entry.file)
                    }
                }
            }
        }
        skels[id]=entry
        return &skels[id]
    }

    for ref in refs {
        if ref.library=={} {
            return fmt.tprintf("character: %s references clip '%s' with no .anim library",ref.source,ref.clip)
        }
        loaded:=load_anim(&anims,types,registry,ref.library)
        if !loaded.ok {
            return fmt.tprintf("character: %s references clip '%s' in %s",ref.source,ref.clip,loaded.reason)
        }
        clip_idx:=-1
        for &c,i in loaded.view.clips {
            if base.text_get(c.name[:])==ref.clip {clip_idx=i;break}
        }
        if clip_idx<0 {
            return fmt.tprintf("character: %s references clip '%s', which does not exist in %s",ref.source,ref.clip,loaded.path)
        }
        target_skel:=skeleton if skeleton!={} else loaded.view.clips[clip_idx].skeleton
        if target_skel!={} {
            skel:=load_skel(&skels,types,registry,target_skel)
            if skel.ok && !verify_clip_skeleton_binding(loaded.view,clip_idx,skel.view) {
                return fmt.tprintf("character: clip '%s' in %s has no bone tracks matching skeleton %s",ref.clip,loaded.path,skel.path)
            }
        }
    }
    return ""
}

@(private="file")
verify_animation_skeletons :: proc(view:Animation_View,types:^Types,path:string) -> string {
    has_skel:=false
    for &clip in view.clips {if clip.skeleton!={} {has_skel=true;break}}
    if !has_skel {return ""}
    assets_dir,found:=verify_assets_root(path)
    if !found {return ""}
    registry:Registry
    if !registry_init(&registry,assets_dir,"",context.temp_allocator) {return ""}
    defer registry_destroy(&registry)
    if registry_scan(&registry)!=.None {return ""}
    Cached_Skeleton :: struct {file:Asset,view:Skeleton_View,path:string,ok:bool}
    skels:=make(map[base.Asset_Id]Cached_Skeleton,context.temp_allocator)
    defer for _,&entry in skels {if entry.ok {asset_close(&entry.file)}}
    for &clip,i in view.clips {
        if clip.skeleton=={} {continue}
        entry,seen:=&skels[clip.skeleton]
        if !seen {
            loaded:Cached_Skeleton
            if record,ok:=registry_find(&registry,clip.skeleton);ok && record.state==.Asset && record.kind==KIND_SKELETON {
                if bytes,read_err:=registry_read(&registry,record.path,context.temp_allocator);read_err==.None {
                    if asset_open(&loaded.file,bytes,context.temp_allocator)==.None {
                        if sv,sv_err:=skeleton_view(&loaded.file,types);sv_err==.None {
                            loaded.view,loaded.path,loaded.ok=sv,record.path,true
                        } else {
                            asset_close(&loaded.file)
                        }
                    }
                }
            }
            skels[clip.skeleton]=loaded
            entry=&skels[clip.skeleton]
        }
        if entry.ok && !verify_clip_skeleton_binding(view,i,entry.view) {
            return fmt.tprintf("animation: clip '%s' has no bone tracks matching skeleton %s",base.text_get(clip.name[:]),entry.path)
        }
    }
    return ""
}

@(private="file")
verify_assets_root :: proc(path:string) -> (assets_dir:string,found:bool) {
    if path=="" {return}
    abs:=project.path_absolute(path,context.temp_allocator)
    for at:=os.dir(abs);at!=""; {
        if os.is_file(project.path(at,project.PROJECT_FILE,allocator=context.temp_allocator)) {
            assets:=project.folder_path(at,.Assets,context.temp_allocator)
            if os.is_dir(assets) {return assets,true}
            return "",false
        }
        parent:=os.dir(at)
        if parent==at || parent=="" {break}
        at=parent
    }
    return "",false
}

@(private="file")
verify_table_rows :: proc(a:^Asset,name:string) -> (data:[]u8,type:serial.Type_Index,stride,rows:int,ok:bool) {
    table,found:=asset_table(a,name)
    if !found || table.rows<=0 || len(table.columns)==0 {return}
    col:=&table.columns[0]
    if col.size<=0 {return}
    bytes,err:=asset_column_data(a,table,0)
    if err!=.None || len(bytes)<table.rows*col.size {return}
    return bytes,col.type,col.size,table.rows,true
}

@(private="file")
verify_struct_field :: proc(s:^serial.Schema,type:serial.Type_Index,name:string) -> (field:serial.Field,found:bool) {
    if int(type)>=len(s.types) {return}
    t:=s.types[type]
    if t.kind!=.Struct || u64(t.first)+u64(t.count)>u64(len(s.fields)) {return}
    for &f in s.fields[t.first:][:t.count] {
        if f.name==name {return f,true}
    }
    return
}

@(private="file")
verify_field_asset :: proc(s:^serial.Schema,type:serial.Type_Index,row:[]u8,name:string) -> (id:base.Asset_Id,ok:bool) {
    f,found:=verify_struct_field(s,type,name)
    if !found || int(f.type)>=len(s.types) {return}
    ft:=s.types[f.type]
    if ft.kind!=.Asset || ft.size!=size_of(base.Asset_Id) || int(f.offset)+size_of(base.Asset_Id)>len(row) {return}
    mem.copy(&id,&row[f.offset],size_of(base.Asset_Id))
    return id,true
}

@(private="file")
verify_field_text :: proc(s:^serial.Schema,type:serial.Type_Index,row:[]u8,name:string) -> (text:string,ok:bool) {
    f,found:=verify_struct_field(s,type,name)
    if !found || int(f.type)>=len(s.types) || !serial.type_is_bytes(s,f.type) {return}
    ft:=s.types[f.type]
    if int(f.offset)+int(ft.size)>len(row) {return}
    return serial.text_field(row[f.offset:][:ft.size]),true
}

@(private="file")
verify_field_texts :: proc(s:^serial.Schema,type:serial.Type_Index,row:[]u8,name:string,out:^[dynamic]string) {
    f,found:=verify_struct_field(s,type,name)
    if !found || int(f.type)>=len(s.types) {return}
    ft:=s.types[f.type]
    if ft.kind!=.Array || int(ft.elem)>=len(s.types) || !serial.type_is_bytes(s,ft.elem) {return}
    et:=s.types[ft.elem]
    if et.size==0 || int(f.offset)+int(ft.size)>len(row) {return}
    for i in 0..<int(ft.count) {
        off:=int(f.offset)+i*int(et.size)
        if off+int(et.size)>len(row) {break}
        if text:=serial.text_field(row[off:][:et.size]);text!="" {append(out,text)}
    }
}

// What an Error means, for a message.
error_text :: proc(error:Error) -> string {
    switch error {
    case .None: return "no error"
    case .Truncated: return "the file is truncated"
    case .Not_An_Asset: return "not a Mirai asset"
    case .Version: return "asset version mismatch: regenerate the asset with this build"
    case .Corrupt: return "the directory, a chunk or a table contradict each other"
    case .Hash: return "the content does not match its hash"
    case .Too_Large: return "needs more memory than the limit"
    case .Schema: return "the schema table is not valid"
    case .Codec_Missing: return "it uses an unsupported compression format: regenerate it with this version of Mirai"
    case .Out_Of_Memory: return "out of memory"
    case .Not_Found: return "does not exist"
    case .IO: return "could not be read or written"
    case .Invalid: return "contains something the format does not allow"
    case .Not_Here: return "a part of it is not in the store yet: fetch it from a peer that has it, or build it again"
    }
    return "unknown error"
}
