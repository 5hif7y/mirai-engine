package kai_assets

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "mirai:asset"
import vcs "mirai:kai"
import "mirai:kai/client"
import "mirai:std/base"
import "mirai:std/serial"

// An asset in conflict and in a diff, by its rows and fields: what the host of
// a Mirai project adds to the client of Kai (host).

// The fields in conflict of an asset (client.Host.fields); false for a file
// that is not an asset both sides of which read (text, binary), or whose merge
// the driver refused: it resolves whole.
@(private)
asset_fields :: proc(data:rawptr,x:^client.Conflict_Sides,out:^[dynamic]client.Field_Conflict,allocator:runtime.Allocator) -> (is_asset:bool,error:vcs.Error) {
    types:=(^asset.Types)(data)
    if types==nil {return false,.None}
    ours_bytes,origin_bytes,theirs_bytes,has_base:=x.ours,x.base,x.theirs,x.has_base
    ours,origin,theirs:asset.Document
    if ours_bytes==nil || theirs_bytes==nil || asset.document_read(&ours,ours_bytes,allocator)!=.None {return false,.None}
    if asset.document_read(&theirs,theirs_bytes,allocator)!=.None {return false,.None}
    if has_base && asset.document_read(&origin,origin_bytes,allocator)!=.None {return false,.None}
    if ours.kind!=theirs.kind {return false,.None}
    m:asset.Merge
    m.conflicts=make([dynamic]asset.Merge_Conflict,allocator)
    merged:asset.Document
    if asset.document_read(&merged,ours_bytes,allocator)!=.None {return false,.None}
    if asset.scene_merge(&m,types,&merged,has_base?&origin:nil,&theirs)!=.None {return false,.None}
    merged_bytes,e:=asset.document_bytes(&merged,allocator)
    if e!=.None || merge_refused(types,merged_bytes,ours_bytes) {return false,.None}
    for c in m.conflicts {
        row:=client.Field_Conflict{kind=client.Field_Kind(c.kind),path=c.path,table=c.table,key=c.key,ours_has=c.ours,theirs_has=c.theirs}
        if c.kind==.Value {
            row.ours=value_text(&ours,c.path,allocator)
            row.theirs=value_text(&theirs,c.path,allocator)
        }
        row.name=entity_name(&ours,&theirs,c.key,allocator)
        if _,e:=append(out,row);e!=nil {return true,.Out_Of_Memory}
    }
    return true,.None
}

@(private)
value_text :: proc(doc:^asset.Document,path:string,allocator:runtime.Allocator) -> string {
    location,error:=asset.document_locate(doc,path)
    if error!=.None || location.column<0 {return ""}
    w:serial.Writer
    serial.writer_init(&w,allocator=allocator)
    serial.text_write(&w,&doc.schema,location.type,location.bytes,.Line,0,location.is_text)
    return string(serial.writer_bytes(&w))
}

@(private)
entity_name :: proc(ours,theirs:^asset.Document,key:u64,allocator:runtime.Allocator) -> string {
    if key==0 {return ""}
    path:=fmt.tprintf("entities[@0x%016x].name",key)
    for doc in ([]^asset.Document{ours,theirs}) {
        if value,_,error:=asset.document_get(doc,path);error==.None {
            if name,ok:=value.(string);ok && name!="" {return fmt.aprint(name,allocator=allocator)}
        }
    }
    return fmt.aprintf("0x%016x",key,allocator=allocator)
}

// An asset in conflict resolved field by field (client.Host.fields_resolve).
@(private)
asset_fields_resolve :: proc(data:rawptr,x:^client.Conflict_Sides,theirs:[]string,why:^string,allocator:runtime.Allocator) -> (bytes:[]u8,error:vcs.Error) {
    types:=(^asset.Types)(data)
    if types==nil {return nil,.Invalid_Argument}
    path,ours_bytes,origin_bytes,theirs_bytes,has_base:=x.path,x.ours,x.base,x.theirs,x.has_base
    ours,origin,other:asset.Document
    if ours_bytes==nil || theirs_bytes==nil || asset.document_read(&ours,ours_bytes,allocator)!=.None || asset.document_read(&other,theirs_bytes,allocator)!=.None {return nil,.Invalid_Argument}
    if has_base && asset.document_read(&origin,origin_bytes,allocator)!=.None {return nil,.Invalid_Argument}
    m:asset.Merge
    m.conflicts=make([dynamic]asset.Merge_Conflict,allocator)
    if asset.scene_merge(&m,types,&ours,has_base?&origin:nil,&other)!=.None {return nil,.Invalid_Argument}
    for pick in theirs {
        names:=make([dynamic]string,context.temp_allocator)
        for c in m.conflicts {append(&names,c.path)}
        if slice.contains(names[:],pick) {continue}
        if why!=nil {why^=fmt.tprintf("%s has no field %q in conflict: its fields in conflict are %s",path,pick,strings.join(names[:],", ",context.temp_allocator))}
        return nil,.Invalid_Argument
    }
    is_scene:=asset.scene_kind(ours.kind)
    scene:asset.Scene
    if is_scene {
        if asset.scene_from_document(&scene,types,&ours)!=.None {return nil,.Invalid_Argument}
    }
    target:=is_scene?&scene.doc:&ours
    theirs_scene:asset.Scene
    theirs_read:=false
    for c in m.conflicts {
        if !slice.contains(theirs,c.path) {continue}
        switch c.kind {
        case .Value:
            location,locate_error:=asset.document_locate(target,c.path)
            if locate_error!=.None || location.column<0 {continue}
            reader:serial.Text_Reader
            serial.text_reader_init(&reader,value_text(&other,c.path,allocator))
            if serial.text_read(&reader,&target.schema,location.type,location.bytes,location.is_text) {serial.text_end(&reader)}
        case .Removed:
            if !is_scene {continue}
            key:=base.Entity_Id(c.key)
            if c.ours && !c.theirs {
                if c.table==asset.TABLE_ENTITIES {asset.scene_entities_remove(&scene,{key},descendants=false)}
                else if at,found:=asset.scene_component(&scene,c.table);found {asset.scene_component_remove(&scene,at,key)}
            } else if !c.ours && c.theirs {
                if !theirs_read {theirs_read=asset.scene_read(&theirs_scene,types,theirs_bytes,allocator)==.None}
                if theirs_read {scene_restore(&scene,&theirs_scene,key,c.table)}
            }
        case .Table:
            asset.document_table_take(target,&other,c.table)
        }
    }
    e:asset.Error
    if is_scene {bytes,e=asset.scene_bytes(&scene,allocator)} else {bytes,e=asset.document_bytes(&ours,allocator)}
    if e!=.None {return nil,.Invalid_Argument}
    return bytes,.None
}

// An entity, or one component of it, as theirs has it.
@(private)
scene_restore :: proc(scene,theirs:^asset.Scene,key:base.Entity_Id,table:string) {
    row,found:=asset.scene_entity_find(theirs,key)
    if !found {return}
    if table==asset.TABLE_ENTITIES {
        if _,has:=asset.scene_entity_find(scene,key);!has {
            record:=asset.scene_entity(theirs,row)
            parent:=record.parent
            if _,known:=asset.scene_entity_find(scene,parent);!known {parent=0}
            if _,error:=asset.scene_entity_add(scene,key,parent,record.name);error!=.None {return}
        }
    }
    for &source,at in theirs.doc.tables {
        component:=at>0 && len(source.columns)==2 && source.columns[0].name==asset.COLUMN_ENTITY && source.columns[0].ref==0 && source.columns[1].name==asset.COLUMN_VALUE
        if !component || table!=asset.TABLE_ENTITIES && source.name!=table {continue}
        image,has:=asset.scene_component_get(theirs,at,key)
        if !has {continue}
        target,_:=asset.scene_component(scene,source.name)
        if target<0 {
            added,error:=asset.scene_component_add(scene,source.name,&theirs.doc.schema,source.columns[1].type)
            if error!=.None {continue}
            target=added
        }
        asset.scene_component_set(scene,target,key,image)
    }
}

// What a commit did to an asset, as the rows and fields the structural driver
// tells apart (client.Host.detail).
@(private)
asset_detail :: proc(sides:[2][]u8,out:^client.File_Detail,allocator:runtime.Allocator) -> bool {
    docs:[2]asset.Document
    present:[2]bool
    for side,k in sides {
        if side==nil {continue}
        if asset.document_read(&docs[k],side,context.temp_allocator)!=.None {return false}
        present[k]=true
    }
    if !present[0] && !present[1] {return false}
    // A side that is not there is an asset of the same kind with no tables.
    for k in 0..<2 {
        if present[k] {continue}
        other:=&docs[1-k]
        docs[k]={kind=other.kind,kind_version=other.kind_version,id=other.id,owner=other.owner,flags=other.flags,allocator=context.temp_allocator}
    }
    if present[0] && present[1] && docs[0].kind!=docs[1].kind {return false}
    w:serial.Writer
    serial.writer_init(&w,allocator=context.temp_allocator)
    if _,e:=asset.document_diff(&docs[0],&docs[1],&w);e!=.None {return false}
    out.kind=.Asset
    text:=string(serial.writer_bytes(&w))
    count:=strings.count(text,"\n")
    kept:=min(count,client.DETAIL_ROWS)
    out.rows=make([]client.Detail_Row,kept,allocator)
    out.cut=count-kept
    named:=&docs[present[1]?1:0]
    i:=0
    for line in strings.split_lines_iterator(&text) {
        if len(line)<3 {continue}
        kind:client.Detail_Row_Kind
        switch line[0] {
        case '+':
            kind=.Added
            out.added+=1
        case '-':
            kind=.Removed
            out.removed+=1
        case:
            kind=.Changed
            out.changed+=1
        }
        if i>=kept {continue}
        row:=client.Detail_Row{kind=kind,text=client.detail_line(line[2:],client.DETAIL_LINE,allocator)}
        if at:=strings.index(line,"[@0x");at>=0 && at+20<=len(line) {
            if key,ok:=strconv.parse_u64_of_base(line[at+4:at+20],16);ok {
                row.key=key
                row.name=entity_name(named,&docs[present[0]?0:1],key,allocator)
            }
        }
        out.rows[i]=row
        i+=1
    }
    out.rows=out.rows[:i]
    return true
}
