package build

import "core:fmt"
import "core:os"
import "core:strings"
import ka "mirai:cook/kai"
import "mirai:kai"
import "mirai:kai/remote"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/blake3"

release_target :: proc() -> kai.Release_Target {
    when ODIN_OS==.Windows {return .Windows_X86_64}
    else when ODIN_OS==.Darwin {return .Darwin_Arm64}
    else {return .Linux_X86_64}
}

Release_Install :: struct {
    game_id,release_id,visibility,server,publisher,installed_dir,saves_dir,exe:string,
}

release_default_root :: proc() -> string {
    root,_:=project.user_data_folder(project.USER_ORGANIZATION,"Games",context.temp_allocator)
    return root
}

// The launcher and CLI verify the same immutable files on every launch.
release_install :: proc(l:^remote.Session,m:^kai.Release_Manifest,install_root:string) -> (
    r:Release_Install,why:string,
) {
    a:=context.temp_allocator
    if l==nil || m==nil || kai.release_manifest_verify(m)!=.None {return {},"Invalid signed manifest"}
    target:=release_target()
    item:^kai.Release_Artifact
    for &x in m.artifacts[:m.artifact_count] {if x.target==target {item=&x}}
    if item==nil {return {},fmt.tprintf("This release has no build for %v",target)}
    r.game_id,r.release_id=ka.hex(m.game_id[:]),ka.hex(m.release_id[:])
    r.publisher=ka.hex(m.publisher[:])
    r.server=strings.clone(l.server,a)
    r.visibility=m.visibility==.Public?"public":"private"
    root:=install_root
    if root=="" {
        root=release_default_root()
        if root=="" {return {},"Pass --install-root with a writable folder"}
    }
    dir:=release_install_dir(root,r.game_id,r.release_id,a)
    saves:=release_saves_dir(root,r.game_id,a)
    if dir=="" || saves=="" {return {},"Invalid installation path"}
    entry:=base.text_get(item.entry[:])
    expected:=blake3.Hash(item.digest)
    if item.archive_hash!=item.digest {return {},"Manifest archive digest mismatch"}
    if _,e:=os.lstat(dir,a);e==.Not_Exist {
        if os.make_directory_all(root)!=nil && !os.is_dir(root) {return {},"Cannot create install root"}
        stage,se:=os.make_directory_temp(root,"download-*",a)
        if se!=nil {return {},"Cannot stage game archive"}
        defer os.remove_all(stage)
        archive:=project.path(stage,"game.mrel",allocator=a)
        if err:=remote.release_download_to_file(l,m,target,archive,kai.RELEASE_BYTES_MAX);
           err!=.None {return {},kai.error_text(err)}
        if verify:=release_verify_archive(archive,expected);verify!=.None {
            return {},fmt.tprintf("Archive verification failed: %v",verify)
        }
        if extract:=release_extract_safe(archive,expected,dir,i64(item.size),1000000);
           extract!=.None {return {},fmt.tprintf("Cannot install game: %v",extract)}
    }
    // Recreate the exact signed stream, including the executable bit and entry index.
    if digest,ok:=release_inputs_fingerprint(dir,entry);!ok || digest!=expected {
        return {},fmt.tprintf("Installed files failed verification. Move %s aside and retry.",dir)
    }
    if os.make_directory_all(saves)!=nil && !os.is_dir(saves) {return {},"Cannot create saves folder"}
    r.installed_dir,r.saves_dir=dir,saves
    r.exe=project.path(dir,entry,allocator=a)
    return r,""
}
