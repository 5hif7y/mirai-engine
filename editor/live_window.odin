package editor

import "core:fmt"
import "core:strings"
import "core:time"
import "mirai:asset"
import "mirai:editor/history"
import "mirai:host"
import "mirai:platform"
import "mirai:std/base"
import "mirai:std/subprocess"

// Only data owned outside an App can survive a project replacement.
Editor_Window :: struct {
    platform:^platform.Platform,
    api:^Api_State,
    live:^Live_Open,
    tabs:[]u8,
    failure:[256]u8,
    starts:bool,
    started:subprocess.Process,
}

// The original project still owns all edits until the last frame of the join.
live_flush :: proc(s:^Session) -> string {
    if s.live!=nil {return "Leave the current session before joining"}
    if playing(s) {return "Stop Play before joining"}
    if st:=api_state(s);st!=nil && st.transaction {return "Finish the edit transaction before joining"}
    if s.build!=nil && (build_busy(s.build) || s.build.reload) {return "Wait for Build to finish before joining"}
    if why:=import_busy(s);why!="" {return why}
    if s.app.platform!=nil && platform.dialog_pending(s.app.platform) {return "Close the file dialog before joining"}
    if plugins_git_busy(s) {return "Wait for the plugin operation to finish before joining"}
    if s.settings_project.unsaved {return "Finish editing project settings before joining"}
    if s.settings_unsaved && !settings_save(s,s.settings_layer) {
        s.settings_unsaved=true
        return "Settings could not be saved"
    }
    if why:=live_flush_tab(s,true);why!="" {return why}
    for &tab,index in s.documents {
        if index==s.active_document {continue}
        document_tab_exchange(s,&tab)
        defer document_tab_exchange(s,&tab)
        if why:=live_flush_tab(s,false);why!="" {return why}
    }
    return ""
}

@(private)
live_flush_tab :: proc(s:^Session,active:bool) -> string {
    if !history.edits_commit(s.edits,edited_world(s),s.selection) && s.edits.error!=.No_Change {
        return history.edits_error_text(s.edits.error)
    }
    d:=s.document
    if d.stale || history.edits_scene_state(s.edits)!=d.written {
        if document_file(d)=="" {return "Save the untitled document before joining"}
        if s.app.assets==nil {return document_error_text(.No_Assets)}
    }
    // The active tab writes any held assets before the scenes that refer to them.
    if active {
        if !files_flush(s,true) {return "Finish editing and save the project before joining"}
    } else if why:=document_flush(s);why!=.None {
        return fmt.tprintf("%s: %s",document_title(d),document_error_text(why))
    }
    return ""
}

// A scene file the host flushed along with the sources is also the new base
// on disk. Do not rely on the file watcher having seen the atomic rename.
// kept: the session goes on, so the files it gave this guest stay in memory.
@(private)
live_scene_refresh :: proc(s:^Session,scene:Live_Shared_Scene,kept:=false) -> bool {
    r:=files_registry(s)
    if r==nil {return false}
    if scene.content==0 {return kept || len(r.memory)==0}
    relative:=strings.trim_prefix(scene.path,ASSETS_FOLDER+"/")
    if kept {
        // What the host flushed since is at least as new as the revision's copy.
        if _,held:=asset.registry_memory_find(r,relative);held {return true}
    } else {
        for entry in r.memory {if entry.path!=relative {return false}}
    }
    if _,e:=asset.registry_memory_drop(r,relative);e!=.None {return false}
    if !host.assets_refresh(s.app.assets,{relative}) {return false}
    file,known:=asset.registry_find_path(r,relative)
    if !known || file.id!=scene.id || file.content_hash!=scene.content {return false}
    host.app_asset_changed(s.app,relative)
    host.app_asset_written(s.app,relative)
    return true
}

// Updates virtual store backing (when store-backed) or refreshes the shared
// scene on disk after an in-place guest revision reload. Preserves r.memory
// overrides when kept is true so ongoing live edits stay intact.
@(private)
live_assets_refresh :: proc(s:^Session,next:^Live_Open,kept:=false) -> bool {
    r:=files_registry(s)
    if r==nil {return false}
    if r.store!=nil && len(next.asset_changes)>0 {
        entries,err:=live_tree_asset_entries(r.store,next.revision,ASSETS_FOLDER,context.temp_allocator)
        if err!=.None || asset.registry_store_set(r,r.store,entries)!=.None {return false}
        // What the revision holds as the session gave it is the revision's now: memory
        // keeps only what still differs, which neither leaks nor hides a revert.
        if _,e:=asset.registry_store_settle(r);e!=.None {return false}
        scene_rel:=strings.trim_prefix(next.scene.path,ASSETS_FOLDER+"/") if next.scene.content!=0 else ""
        scene_held:=false
        if next.scene.content!=0 {
            if kept {
                _,scene_held=asset.registry_memory_find(r,scene_rel)
            } else {
                for entry in r.memory {if entry.path!=scene_rel {return false}}
                if _,e:=asset.registry_memory_drop(r,scene_rel);e!=.None {return false}
            }
        } else if !kept && len(r.memory)>0 {
            return false
        }
        if next.scene.content!=0 && !scene_held {
            file,known:=asset.registry_find_path(r,scene_rel)
            if !known || file.id!=next.scene.id || file.content_hash!=next.scene.content {return false}
        }
        for rel in next.asset_changes {
            if kept {
                if _,held:=asset.registry_memory_find(r,rel);held {continue}
            }
            host.app_asset_changed(s.app,rel)
        }
        host.content_refresh(s.app)
        return true
    }
    return live_scene_refresh(s,next.scene,kept)
}

// Commands or API calls in the same frame may have changed the document.
@(private)
live_replace :: proc(s:^Session,owner:^Editor_Window) -> bool {
    if s.live!=nil {
        next:=s.live_next
        st:=collab_state(s)
        // A full project switch and a library reload keep the same client id.
        if st!=nil {next.outbox=st.live.outbox}
        if !next.in_place || st==nil {return true}
        if library_busy(s) {return false}
        began:=time.tick_now()
        // The session goes on only over the World layout its operations are of.
        // Any other library takes the snapshot of a new connection.
        different:=next.world!=st.world
        kept:=!different && st.kept && st.phase==.Joined && collab_layout_hash(&next.library.info)==st.layout
        if engine_stamp_here(s,context.temp_allocator)!=s.engine_stamp ||
           library_stamp_here(s,context.temp_allocator)!=next.stamp ||
           !live_assets_refresh(s,next,kept) ||
           library_take(s,&next.library,next.stamp,different)!=.Reloaded {return true}
        s.build.sources=next.sources
        next.timing.reloaded=true
        s.live_next=nil
        if kept {
            // The session's transport points at this checkout's socket.
            live_switched(s,st,next,began)
            return false
        }
        collab_destroy(s)
        live_dispose(s.live,next)
        owner.live,s.live=next,next
        live_opened(s)
        return false
    }
    // An agent may have started while the host project was being prepared.
    why:=ai_working_count(s)>0?collab_error_text(.Agents):live_flush(s)
    if why=="" {
        data,ok:=documents_snapshot(s,context.allocator)
        if ok {owner.tabs=data;return true}
        why="The document tabs could not be kept"
    }
    base.text_set(collab_of(s).failure[:],why)
    notify(s,why)
    live_dispose(s.live_next)
    s.live_next=nil
    return false
}

// The checkout and its connection are gone when the next collab.status arrives.
@(private)
live_return_reason :: proc(s:^Session,owner:^Editor_Window) {
    c:=collab_of(s)
    owner.failure=c.failure
    if c.failure[0]==0 && c.state!=nil && c.state.phase==.Ended {
        base.text_set(owner.failure[:],c.state.reason)
    }
}
