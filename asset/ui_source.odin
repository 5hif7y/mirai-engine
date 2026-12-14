package asset

import "core:strings"
import "core:unicode/utf8"
import "mirai:std/base"
import "mirai:std/serial"

@(private)
ui_source_prefix :: proc(bytes:[]u8) -> bool {
    text:=strings.trim_left_space(string(bytes))
    return text=="" || text[0]=='{'
}

// A scan has no path index yet. Keep the names until all mounts have supplied their ids.
ui_source_probe :: proc(file:^Registry_File,bytes:[]u8) -> Error {
    file.state=.Broken
    text:=strings.trim_space(string(bytes))
    if text=="" || text[0]!='{' || !utf8.valid_string(text) {return .Invalid}
    Source :: struct {id:base.Asset_Id,paths:serial.Writer}
    source:Source
    serial.writer_init(&source.paths,0,context.temp_allocator)
    visit :: proc(user:rawptr,depth:int,parent,key,value:string) -> bool {
        src:=(^Source)(user)
        kinds:string
        switch key {
        case "id":
            if depth!=1 {return true}
            if src.id!={} {return false}
            src.id=base.asset_id_parse(value) or_return
            return src.id!={}
        case "use": if depth!=2 {return true};kinds=".ui"
        case "texture": kinds=".tex"
        case "particle": kinds=".particle"
        case "font":
            if value=="regular" || value=="medium" || value=="semibold" {return true}
            kinds=".font"
        case:
            if parent!="sounds" {return true}
            kinds=".sound"
        }
        serial.write_string(&src.paths,kinds)
        serial.write_string(&src.paths,value)
        return true
    }
    reader:serial.Text_Reader
    serial.text_reader_init(&reader,text,context.temp_allocator)
    if !serial.text_skip(&reader,0,visit,&source) || !serial.text_end(&reader) || source.id=={} {return .Invalid}
    if source.paths.overflow!=0 {return .Out_Of_Memory}
    file.id,file.state,file.kind,file.kind_version=source.id,.Asset,KIND_UI,UI_VERSION
    file.ui_source,file.content_hash=true,base.hash64(bytes)
    file.ui_paths=string(serial.writer_bytes(&source.paths))
    return .None
}

registry_assets :: proc(registry:^Registry) -> serial.Text_Assets {
    return {user=registry,resolve=proc(user:rawptr,name,kinds:string) -> (id:base.Asset_Id,problem:string) {
        return registry_resolve((^Registry)(user),name,kinds)
    }}
}
