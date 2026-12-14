package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "mirai:asset"
import audio "mirai:audio"
import "mirai:cook/build"
import "mirai:cook/upgrade"
import "mirai:editor/api"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:std/subprocess"

// mirai asset: reads and edits binary assets of any kind through the schema
// each file carries. Results go to stdout in forms meant to be parsed; what
// went wrong goes to stderr as "mirai asset <subcommand>: <file>: <reason>".
// Exit codes: 0 done, 1 failed or found differences or problems, 2 misuse.
//
// A scene and a .ui are documents a person or an agent writes as the text of
// mirai scene and mirai ui: dump prints that document, which the author
// program of the engine reads against the project the file is of, and verify
// adds what mirai scene check says of a scene. Neither is unpacked to tables.

Asset_Command :: struct {name,usage,summary:string,run:proc(root:string,args:[]string)->int}

ASSET_COMMANDS :: [?]Asset_Command{
    {"search","search <query> [--kind K] [--field F] [--offset N] [--project P]","Find matching fields, values and paths in project assets",asset_search},
    {"info","info <file>","Header, chunks and tables",asset_info},
    {"ls","ls <folder> [--cache <file>] [--json]","Assets of a folder: id, kind, bytes, dependencies and path",asset_ls},
    {"deps","deps <file> [--root <folder>] [--all|--users]","Dependencies of an asset, or the assets that depend on it",asset_deps},
    {"verify","verify <file>...","Checks the container, hash, tables and the rules of the kind; of a scene, what mirai scene check says",asset_verify},
    {"dump","dump <file> [--schema]","The whole asset as JSON, a scene or a .ui as its document",asset_dump},
    {"get","get <file> <path>","A table, a row or a value as JSON",asset_get},
    {"set","set <file> <path>=<value>...","Changes values and rewrites the file",asset_set},
    {"rm","rm <file> [<table>[row]]","Deletes an asset or one row by index or key",asset_rm},
    {"diff","diff <a> <b>","Differences by row key and field path",asset_diff},
    {"unpack","unpack <file> <folder>","asset.json and one file per bulk column",asset_unpack},
    {"pack","pack <folder> <file>","The binary file of an unpack folder",asset_pack},
    {"repack","repack <file>...","Rewrites files in the store's canonical asset representation",asset_repack},
    {"upgrade","upgrade <folder>","Writes the files of a folder an older engine wrote as this build reads them, as opening a project does of its own",asset_upgrade},
}

cmd_asset :: proc(root:string,args:[]string) -> int {
    if len(args)>0 {
        for command in ASSET_COMMANDS {
            if command.name==args[0] {return command.run(root,args[1:])}
        }
        fmt.eprintfln("mirai asset: unknown subcommand '%s'",args[0])
    }
    fmt.eprintln("Usage: mirai asset <subcommand> [arguments]")
    for command in ASSET_COMMANDS {fmt.eprintfln("  %-52s %s",command.usage,command.summary)}
    return 2
}

@(private="file")
misuse :: proc(command:string) -> int {
    for candidate in ASSET_COMMANDS {
        if candidate.name==command {fmt.eprintfln("Usage: mirai asset %s",candidate.usage)}
    }
    return 2
}

// argument_unknown with the usage of the subcommand.
@(private="file")
unknown :: proc(command,arg:string) -> int {
    argument_refuse(fmt.tprintf("asset %s",command),arg)
    return misuse(command)
}

@(private="file")
positionals :: proc(command:string,args:[]string) -> int {
    for arg in args {
        if !positional(arg) {return unknown(command,arg)}
    }
    return 0
}

@(private="file")
failed :: proc(command,file,reason:string,args:..any) -> int {
    fmt.eprintf("mirai asset %s: %s: ",command,file)
    fmt.eprintfln(reason,..args)
    return 1
}

@(private="file")
print :: proc(w:^serial.Writer) {
    bytes:=serial.writer_bytes(w)
    for len(bytes)>0 {
        count,error:=os.write(os.stdout,bytes)
        if error!=nil || count<=0 {break}
        bytes=bytes[count:]
    }
}

@(private="file")
locate_text :: proc(location:asset.Location,error:asset.Locate_Error) -> string {
    switch error {
    case .None: return ""
    case .Syntax: return "malformed path"
    case .Unknown_Table: return "no table has that name"
    case .Unknown_Column: return "the table has no such column"
    case .Missing_Row: return "the table has several rows: add [row] or [@key]"
    case .Row_Out_Of_Range: return "the table has no such row"
    case .Invalid_Key: return "that is not a key of the table"
    case .Unknown_Key: return "no row has that key"
    case .Value:
        switch location.value_error {
        case .None: return ""
        case .Syntax: return "malformed path"
        case .Unknown_Field: return "the type has no such field"
        case .Not_A_Struct: return "that has no fields"
        case .Not_An_Array: return "that is not an array"
        case .Out_Of_Range: return "index outside the array, or a number that does not fit the field"
        case .Not_A_Value: return "the path ends at a struct, an array or a row, not at a value"
        case .Wrong_Type: return "the value is not of the type of the field"
        case .Unknown_Member: return "the enum or bit set has no such member"
        case .Too_Long: return "the text does not fit the field"
        case .Not_A_Type: return "the type is not in the schema"
        }
    }
    return "invalid path"
}

@(private="file")
rule_text :: proc(rule:asset.Text_Rule) -> string {
    switch rule {
    case .None: return ""
    case .Not_An_Asset: return "\"mirai_asset\" is missing: this is not the text of an asset"
    case .Version: return "a text version this build does not read"
    case .Kind: return "\"kind\" is four characters, or a number"
    case .Id: return "\"id\" is 32 hexadecimal digits"
    case .Unknown_Flag: return "unknown flag"
    case .Number_Out_Of_Range: return "number out of range"
    case .Schema_First: return "\"schema\" goes before \"tables\", only once"
    case .Kind_First: return "in a type, \"kind\" goes before \"fields\", \"named\" and \"choices\", and \"named\" before \"by_name\""
    case .Unknown_Type_Kind: return "unknown type kind"
    case .Too_Many_Types: return "too many types"
    case .Schema_Invalid: return "the types of the schema contradict each other"
    case .Table_Name: return "table name missing, invalid or repeated"
    case .Columns_Order: return "in a table, \"name\" goes before \"columns\", only once"
    case .Data_Order: return "in a table, \"columns\" goes before \"data\", only once"
    case .Column: return "a column with an invalid name, type or alignment"
    case .Unknown_Column: return "the table has no such column"
    case .Unknown_Ref: return "\"ref\" names a table that does not exist"
    case .Key: return "\"key\" is not a column of the table"
    case .Rows: return "\"rows\" does not match the rows of \"data\""
    case .Bulk_File: return "a bulk column needs its file, of rows*size bytes"
    case .Tables_Invalid: return "the tables contradict each other"
    case .Out_Of_Memory: return "out of memory"
    }
    return "invalid text"
}

@(private="file")
load :: proc(command,path:string,doc:^asset.Document) -> bool {
    if error:=asset.document_load(doc,path);error!=.None {
        failed(command,path,asset.error_text(error))
        return false
    }
    return true
}

@(private="file")
write_id :: proc(w:^serial.Writer,id:base.Asset_Id) {serial.text_write_asset_id(w,id)}

@(private="file")
write_kind :: proc(w:^serial.Writer,kind:asset.Fourcc) {
    buffer:[4]u8
    serial.text_write_raw(w,asset.fourcc_text(kind,&buffer))
}

asset_info :: proc(_:string,args:[]string) -> int {
    if code:=positionals("info",args);code!=0 {return code}
    if len(args)!=1 {return misuse("info")}
    a:asset.Asset
    if error:=asset.asset_load(&a,args[0]);error!=.None {return failed("info",args[0],asset.error_text(error))}
    defer asset.asset_close(&a)
    w:serial.Writer;serial.writer_init(&w)
    header:=a.blob.header
    serial.text_write_raw(&w,"kind: ");write_kind(&w,header.kind)
    if known,found:=asset.kind_info(header.kind);found {
        serial.text_write_raw(&w," (");serial.text_write_raw(&w,known.name);serial.text_write_raw(&w,")")
    }
    serial.text_write_raw(&w,"\nkind_version: ");serial.text_write_uint(&w,u64(header.kind_version))
    serial.text_write_raw(&w,"\nid: ");write_id(&w,header.id)
    if header.owner!={} {serial.text_write_raw(&w,"\nowner: ");write_id(&w,header.owner)}
    serial.text_write_raw(&w,"\nflags:")
    for flag in asset.Header_Flag {
        if flag in header.flags {serial.text_write_raw(&w,fmt.tprintf(" %v",flag))}
    }
    serial.text_write_raw(&w,fmt.tprintf("\nsize: %d\nalignment: %d\nhash: %016x %s\n",header.total_size,header.alignment,header.content_hash,asset.blob_verify_hash(&a.blob)?"ok":"MISMATCH"))
    serial.text_write_raw(&w,fmt.tprintf("dependencies: %d\n",len(a.dependencies)))
    for id in a.dependencies {serial.text_write_raw(&w,"  ");write_id(&w,id);serial.write_u8(&w,'\n')}
    serial.text_write_raw(&w,fmt.tprintf("chunks: %d\n",header.chunk_count))
    for at in 0..<int(header.chunk_count) {
        entry:=asset.blob_chunk(&a.blob,at)
        serial.text_write_raw(&w,"  ");write_kind(&w,entry.tag)
        serial.text_write_raw(&w,fmt.tprintf(" index %d offset %d stored %d size %d alignment %d %v\n",entry.index,entry.offset,entry.size,entry.uncompressed_size,1<<entry.alignment_log2,entry.compression))
    }
    serial.text_write_raw(&w,fmt.tprintf("tables: %d\n",len(a.tables)))
    for table in a.tables {
        serial.text_write_raw(&w,fmt.tprintf("  %s rows %d",table.name,table.rows))
        for flag in asset.Table_Flag {
            if flag in table.flags {serial.text_write_raw(&w,fmt.tprintf(" %v",flag))}
        }
        if table.key>=0 {serial.text_write_raw(&w,fmt.tprintf(" key %s",table.columns[table.key].name))}
        serial.write_u8(&w,'\n')
        for column in table.columns {
            type:=a.schema.types[column.type]
            serial.text_write_raw(&w,fmt.tprintf("    %s: %s %v, %d bytes",column.name==""?"(row)":column.name,type.name==""?"-":type.name,type.kind,column.size))
            if column.ref>=0 {serial.text_write_raw(&w,fmt.tprintf(", row of %s",a.tables[column.ref].name))}
            serial.write_u8(&w,'\n')
        }
    }
    print(&w)
    return 0
}

Asset_Listing :: struct {
    assets:[]Asset_List_File,
    broken:[]string,
    duplicates:[]Asset_List_Duplicate,
    missing:[]Asset_List_Missing,
}
Asset_List_File :: struct {id,kind:string,size:i64,dependency_count:u32,path:string}
Asset_List_Duplicate :: struct {id,first,second:string}
Asset_List_Missing :: struct {id,path:string}

@(private="file")
asset_id_string :: proc(id:base.Asset_Id) -> string {
    buffer:[32]u8
    return strings.clone(base.asset_id_format(id,buffer[:]),context.temp_allocator)
}

asset_listing :: proc(r:^asset.Registry,under:string) -> Asset_Listing {
    files:=make([dynamic]Asset_List_File,context.temp_allocator)
    broken:=make([dynamic]string,context.temp_allocator)
    duplicates:=make([dynamic]Asset_List_Duplicate,context.temp_allocator)
    missing:=make([dynamic]Asset_List_Missing,context.temp_allocator)
    for &file in r.files {
        if !path_under(file.path,under) {continue}
        switch file.state {
        case .Asset:
            buffer:[4]u8
            kind:=strings.clone(asset.fourcc_text(file.kind,&buffer),context.temp_allocator)
            append(&files,{asset_id_string(file.id),kind,file.size,file.dependency_count,file.path})
        case .Broken: append(&broken,file.path)
        case .Other:
        }
    }
    for entry in r.duplicates {
        first,second:=r.files[entry.first].path,r.files[entry.second].path
        if path_under(first,under) || path_under(second,under) {
            append(&duplicates,{asset_id_string(entry.id),first,second})
        }
    }
    entries:=make([dynamic]asset.Registry_Missing,context.temp_allocator)
    asset.registry_missing(r,&entries)
    for entry in entries {
        path:=r.files[entry.file].path
        if path_under(path,under) {append(&missing,{asset_id_string(entry.id),path})}
    }
    return {files[:],broken[:],duplicates[:],missing[:]}
}

asset_ls :: proc(_:string,args:[]string) -> int {
    folder,cache:="",""
    as_json:=false
    for i:=0;i<len(args);i+=1 {
        switch {
        case args[i]=="--cache" && i+1<len(args): i+=1;cache=args[i]
        case args[i]=="--json": as_json=true
        case !positional(args[i]): return unknown("ls",args[i])
        case folder=="": folder=args[i]
        case: return misuse("ls")
        }
    }
    if folder=="" {return misuse("ls")}
    root,under:=assets_root_of(folder)
    r:asset.Registry
    asset.registry_init(&r,root,cache)
    defer asset.registry_destroy(&r)
    if error:=asset.registry_scan(&r);error!=.None {return failed("ls",folder,asset.error_text(error))}
    listed:=asset_listing(&r,under)
    if as_json {
        data,error:=json.marshal(listed,allocator=context.temp_allocator)
        if error!=nil {return failed("ls",folder,"could not encode the listing: %v",error)}
        fmt.println(string(data))
    } else {
        w:serial.Writer
        serial.writer_init(&w,0,context.temp_allocator)
        for file in listed.assets {
            serial.text_write_raw(&w,fmt.tprintf("%s %s %d %d %s\n",
                file.id,file.kind,file.size,file.dependency_count,file.path))
        }
        for path in listed.broken {serial.text_write_raw(&w,fmt.tprintf("! broken %s\n",path))}
        for entry in listed.duplicates {
            serial.text_write_raw(&w,fmt.tprintf("! duplicate %s %s %s\n",entry.id,entry.first,entry.second))
        }
        for entry in listed.missing {
            serial.text_write_raw(&w,fmt.tprintf("! missing %s %s\n",entry.id,entry.path))
        }
        print(&w)
    }
    return int(len(listed.broken)+len(listed.duplicates)+len(listed.missing)>0)
}

asset_deps :: proc(_:string,args:[]string) -> int {
    file,folder:="",""
    all,users:=false,false
    for i:=0;i<len(args);i+=1 {
        switch {
        case args[i]=="--root" && i+1<len(args): i+=1;folder=args[i]
        case args[i]=="--all": all=true
        case args[i]=="--users": users=true
        case !positional(args[i]): return unknown("deps",args[i])
        case file=="": file=args[i]
        case: return misuse("deps")
        }
    }
    if file=="" || (all || users) && folder=="" || all && users {return misuse("deps")}
    a:asset.Asset
    if error:=asset.asset_load(&a,file);error!=.None {return failed("deps",file,asset.error_text(error))}
    w:serial.Writer;serial.writer_init(&w)
    if folder=="" {
        for id in a.dependencies {write_id(&w,id);serial.write_u8(&w,'\n')}
        print(&w)
        return 0
    }
    r:asset.Registry
    asset.registry_init(&r,folder)
    if error:=asset.registry_scan(&r);error!=.None {return failed("deps",folder,asset.error_text(error))}
    id:=a.blob.header.id
    missing:=0
    switch {
    case users:
        for at in asset.registry_dependents(&r,id) {write_id(&w,r.files[at].id);serial.text_write_raw(&w,fmt.tprintf(" %s\n",r.files[at].path))}
    case all:
        if _,known:=asset.registry_find(&r,id);!known {return failed("deps",file,"is not in %s",folder)}
        found:[dynamic]u32
        asset.registry_closure(&r,id,&found)
        for at in found {write_id(&w,r.files[at].id);serial.text_write_raw(&w,fmt.tprintf(" %s\n",r.files[at].path))}
    case:
        for dependency in a.dependencies {
            write_id(&w,dependency)
            if target,known:=asset.registry_find(&r,dependency);known {serial.text_write_raw(&w,fmt.tprintf(" %s\n",target.path))}
            else {missing+=1;serial.text_write_raw(&w," MISSING\n")}
        }
    }
    print(&w)
    return missing==0?0:1
}

// Everything that can be checked of a file without knowing who will use it:
// the rules of its kind (asset.verify), then what the editor checks of a
// value against its schema and the sample rate the mixer plays.
@(private)
verify :: proc(path:string,types:^asset.Types) -> string {
    a:asset.Asset
    if error:=asset.asset_load(&a,path);error!=.None {return asset.error_text(error)}
    defer asset.asset_close(&a)
    if reason:=asset.verify(&a,types,path);reason!="" {return reason}
    for table in a.tables {
        for column in table.columns {
            if !schema_limits(&a.schema,column.type) {continue}
            for row in 0..<table.rows {
                path:=fmt.tprintf("%s[%d]",table.name,row)
                if message,ok:=api.value_check(&a.schema,column.type,column.data[row*column.size:][:column.size],path,context.temp_allocator);!ok {return fmt.tprintf("a value outside its schema: %s",message)}
            }
        }
    }
    if a.blob.header.kind==asset.KIND_SOUND {
        view,_:=asset.sound_view(&a,types)
        if view.info.encoding==.Lossless && view.info.sample_rate!=audio.MIXER_RATE {return fmt.tprintf("sound: coded at %d Hz, not the %d Hz the mixer plays: import its source again with mirai import",view.info.sample_rate,audio.MIXER_RATE)}
    }
    return ""
}

// Whether a value of the type can be outside its schema: integers alone, as
// the bytes of an image are, take any value.
@(private="file")
schema_limits :: proc(s:^serial.Schema,type:serial.Type_Index) -> bool {
    info:=serial.schema_type(s,type)
    #partial switch info.kind {
    case .Bool,.Int,.Uint,.Entity,.Entity_Id,.Asset: return false
    case .Array: return schema_limits(s,info.elem)
    }
    return true
}

// The scenes that pass are then checked by mirai scene check against the game
// of their project: whether their documents write them back, and the
// components they store otherwise than the game reads them.
asset_verify :: proc(root:string,args:[]string) -> int {
    if code:=positionals("verify",args);code!=0 {return code}
    if len(args)==0 {return misuse("verify")}
    types:asset.Types
    asset.types_init(&types)
    bad:=0
    scenes:=make([dynamic]string,context.temp_allocator)
    for path in args {
        if reason:=verify(path,&types);reason!="" {
            bad+=1
            fmt.printfln("FAIL %s: %s",path,reason)
        } else {
            fmt.printfln("ok %s",path)
            if strings.has_suffix(path,".scene") {append(&scenes,path)}
        }
    }
    if len(scenes)>0 {
        code,out,errors,problem:=author_files(root,"scene","check",scenes[:],true)
        if problem!="" {
            fmt.printfln("note: the components of the scenes were not checked against a game: %s",problem)
        } else {
            fmt.print(out)
            fmt.eprint(errors)
            if code!=0 {bad+=1}
        }
    }
    return bad==0?0:1
}

// The projects a file may be of, the likeliest first: the one it is in, the
// one the current folder is in and, when neither is, those of the folders
// under the current one (a checkout of the engine holds several).
@(private="file")
file_projects :: proc(file:string) -> []string {
    found:=make([dynamic]string,context.temp_allocator)
    add :: proc(found:^[dynamic]string,folder:string) {
        if folder!="" && !slice.contains(found[:],folder) {append(found,folder)}
    }
    add(&found,project_of(os.dir(project.path_absolute(file,context.temp_allocator))))
    here,_:=os.get_working_directory(context.temp_allocator)
    add(&found,project_of(here))
    if len(found)>0 {return found[:]}
    for pattern in ([]string{"*/"+project.PROJECT_FILE,"*/*/"+project.PROJECT_FILE}) {
        matches,_:=filepath.glob(join(here,pattern),context.temp_allocator)
        for match in matches {add(&found,project.path_absolute(os.dir(match),context.temp_allocator))}
    }
    return found[:]
}

// Runs the author program of the engine on files of a kind of document
// ("scene" or "ui") against the projects they may be of, and gives what it
// printed. Without build the engine is never built: git does not wait on a
// build to show a diff. problem: why the program did not run.
@(private="file")
author_files :: proc(root,kind,verb:string,files:[]string,build_engine:bool) -> (code:int,out,errors,problem:string) {
    projects:=file_projects(files[0])
    if len(projects)==0 {return 1,"","",fmt.tprintf("%s is in no project, and the current folder has none in it or above it: run it from the folder of the project",files[0])}
    mode:=build.engine_mode_resolve(root,.Dev)
    if build_engine && author_engine(root,"asset",mode)!=0 {return 1,"","","the engine did not build"}
    program:=build.engine_paths(root,mode,context.temp_allocator).author_program
    if !os.is_file(program) {return 1,"","",fmt.tprintf("the engine is not built, and its author program reads %s documents: mirai build engine builds it",kind)}
    command:=make([dynamic]string,context.temp_allocator)
    append(&command,program)
    for folder in projects {append(&command,"--project",folder)}
    append(&command,"--engine",root,kind,verb)
    append(&command,..files)
    state,stdout,stderr,error:=subprocess.exec({command=command[:]},context.temp_allocator)
    if error!=nil {return 1,"","",fmt.tprintf("%s could not run",program)}
    return state.exit_code,string(stdout),string(stderr),""
}

asset_dump :: proc(root:string,args:[]string) -> int {
    file:=""
    options:asset.Text_Options
    for arg in args {
        switch {
        case arg=="--schema": options.schema=true
        case !positional(arg): return unknown("dump",arg)
        case file=="": file=arg
        case: return misuse("dump")
        }
    }
    if file=="" {return misuse("dump")}
    doc:asset.Document
    if !load("dump",file,&doc) {return 1}
    if kind,authored:=authored_kind(doc.kind);authored {
        if options.schema {return failed("dump",file,"a %s is dumped as its document, which has no schema: mirai asset info lists its tables",kind)}
        code,out,errors,problem:=author_files(root,kind,"read",{file},true)
        switch {
        case problem=="" && code==0:
            fmt.print(out)
            return 0
        case problem!="":
            return failed("dump",file,problem)
        }
        fmt.eprint(errors)
        return 1
    }
    w:serial.Writer;serial.writer_init(&w)
    if error:=asset.document_text_write(&doc,&w,options);error!=.None {return failed("dump",file,asset.error_text(error))}
    print(&w)
    return 0
}

asset_get :: proc(_:string,args:[]string) -> int {
    if code:=positionals("get",args);code!=0 {return code}
    if len(args)!=2 {return misuse("get")}
    doc:asset.Document
    if !load("get",args[0],&doc) {return 1}
    location,error:=asset.document_locate(&doc,args[1])
    if error!=.None {return failed("get",args[0],"%s: %s (column %d)",args[1],locate_text(location,error),location.at+1)}
    w:serial.Writer;serial.writer_init(&w)
    switch {
    case location.row<0: asset.document_rows_write(&doc,&w,location.table,0)
    case location.column<0: asset.document_row_write(&doc,&w,location.table,location.row)
    case location.bit>=0: serial.text_write_raw(&w,location.bytes[location.bit>>3]&(1<<uint(location.bit&7))!=0?"true":"false")
    case: serial.text_write(&w,&doc.schema,location.type,location.bytes,.Pretty,0,location.is_text)
    }
    serial.write_u8(&w,'\n')
    print(&w)
    return 0
}

// A value typed in a shell: text, enum members and ids need no quotes.
@(private="file")
value_json :: proc(doc:^asset.Document,location:asset.Location,value:string) -> string {
    if len(value)>0 && (value[0]=='"' || value[0]=='[' || value[0]=='{') {return value}
    quote:=location.is_text
    #partial switch doc.schema.types[location.type].kind {
    case .Enum: quote=len(value)==0 || !(value[0]=='-' || value[0]>='0' && value[0]<='9')
    case .Asset: quote=true
    case .Entity,.Entity_Id: quote=strings.has_prefix(value,"0x") || strings.has_prefix(value,"0X")
    }
    if !quote {return value}
    w:serial.Writer;serial.writer_init(&w)
    serial.text_write_string(&w,value)
    return string(serial.writer_bytes(&w))
}

asset_set :: proc(_:string,args:[]string) -> int {
    if code:=positionals("set",args);code!=0 {return code}
    if len(args)<2 {return misuse("set")}
    doc:asset.Document
    if !load("set",args[0],&doc) {return 1}
    for assignment in args[1:] {
        equals:=strings.index_byte(assignment,'=')
        if equals<=0 {return failed("set",args[0],"%s: expected <path>=<value>",assignment)}
        path,value:=assignment[:equals],assignment[equals+1:]
        location,error:=asset.document_locate(&doc,path)
        if error!=.None {return failed("set",args[0],"%s: %s (column %d)",path,locate_text(location,error),location.at+1)}
        if location.row<0 || location.column<0 {return failed("set",args[0],"%s: the path names a table or a row; set changes values inside a column",path)}
        if location.bit>=0 {
            switch value {
            case "true": location.bytes[location.bit>>3]|=1<<uint(location.bit&7)
            case "false": location.bytes[location.bit>>3]&~=1<<uint(location.bit&7)
            case: return failed("set",args[0],"%s: expected true or false",path)
            }
            continue
        }
        text:=value_json(&doc,location,value)
        reader:serial.Text_Reader
        serial.text_reader_init(&reader,text)
        if serial.text_read(&reader,&doc.schema,location.type,location.bytes,location.is_text) {serial.text_end(&reader)}
        if reader.error.code!=.None {return failed("set",args[0],"%s: %s in '%s' (column %d)",path,serial.text_error_words(reader.error.code),text,reader.error.offset+1)}
    }
    if error:=asset.document_save(&doc,args[0]);error!=.None {return failed("set",args[0],asset.error_text(error))}
    return 0
}

asset_rm :: proc(_:string,args:[]string) -> int {
    if code:=positionals("rm",args);code!=0 {return code}
    if len(args)<1 || len(args)>2 {return misuse("rm")}
    file:=args[0]
    if len(args)==1 {return asset_rm_file(file)}
    path:=args[1]
    doc:asset.Document
    if !load("rm",file,&doc) {return 1}
    defer asset.document_destroy(&doc)
    location,error:=asset.document_locate(&doc,path)
    if error!=.None {return failed("rm",file,"%s: %s",path,locate_text(location,error))}
    if location.row<0 || !strings.contains_rune(path,'[') || strings.index_byte(path,']')!=len(path)-1 {
        return failed("rm",file,"%s: name one row as table[row] or table[@key]",path)
    }
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    bytes:[]u8
    changed:asset.Error
    if doc.kind==asset.KIND_SCENE {
        bytes,changed=asset_rm_scene_row(&doc,&types,location)
    } else {
        changed=asset.document_row_remove(&doc,location.table,location.row)
        if changed==.None {bytes,changed=asset.document_bytes(&doc,context.temp_allocator)}
    }
    if changed!=.None {return failed("rm",file,"%s: %s",path,asset.error_text(changed))}
    a:asset.Asset
    if open:=asset.asset_open(&a,bytes,context.temp_allocator);open!=.None {return failed("rm",file,asset.error_text(open))}
    defer asset.asset_close(&a)
    if problem:=asset.verify(&a,&types,"");problem!="" {return failed("rm",file,"%s: %s",path,problem)}
    if serial.file_write_atomic(file,bytes)!=.None {return failed("rm",file,"could not be written")}
    return 0
}

@(private="file")
asset_rm_scene_row :: proc(doc:^asset.Document,types:^asset.Types,location:asset.Location) -> (bytes:[]u8,error:asset.Error) {
    name:=strings.clone(doc.tables[location.table].name,context.temp_allocator)
    scene:asset.Scene
    asset.scene_from_document(&scene,types,doc) or_return
    defer asset.scene_destroy(&scene)
    if name==asset.TABLE_ENTITIES {
        ids:=[1]base.Entity_Id{asset.scene_entity(&scene,location.row).id}
        asset.scene_entities_remove(&scene,ids[:]) or_return
    } else {
        table,component:=asset.scene_component(&scene,name)
        if !component {return nil,.Invalid}
        row:=mem.slice_data_cast([]u32,scene.doc.tables[table].columns[0].data)[location.row]
        entity:=asset.scene_entity(&scene,int(row)).id
        if !asset.scene_component_remove(&scene,table,entity) {return nil,.Invalid}
        if asset.scene_entity_instance(&scene,entity)!=0 {
            asset.scene_override_add(&scene,entity,base.name_hash(name),"",.Removed) or_return
        }
    }
    return asset.scene_bytes(&scene,context.temp_allocator)
}

@(private="file")
asset_rm_file :: proc(file:string) -> int {
    a:asset.Asset
    if error:=asset.asset_load_front(&a,file);error!=.None {return failed("rm",file,asset.error_text(error))}
    id:=a.blob.header.id
    asset.asset_close(&a)
    root,_:=assets_root_of(os.dir(project.path_absolute(file,context.temp_allocator)))
    r:asset.Registry
    asset.registry_init(&r,root)
    defer asset.registry_destroy(&r)
    if error:=asset.registry_scan(&r);error!=.None {return failed("rm",file,asset.error_text(error))}
    for at in asset.registry_dependents(&r,id) {
        dependent:=r.files[at].path
        full:=asset.registry_file_path(&r,dependent,context.temp_allocator)
        if !project.path_same(project.path_absolute(file),project.path_absolute(full)) {
            return failed("rm",file,"referenced by %s",dependent)
        }
    }
    if error:=os.remove(file);error!=nil {return failed("rm",file,"could not be removed: %v",error)}
    return 0
}

asset_diff :: proc(_:string,args:[]string) -> int {
    if code:=positionals("diff",args);code!=0 {return code}
    if len(args)!=2 {return misuse("diff")}
    a,b:asset.Document
    if !load("diff",args[0],&a) || !load("diff",args[1],&b) {return 2}
    w:serial.Writer;serial.writer_init(&w)
    count,error:=asset.document_diff(&a,&b,&w)
    if error!=.None {fmt.eprintfln("mirai asset diff: %v",error);return 2}
    print(&w)
    return count==0?0:1
}

// The kinds whose text is the document of mirai scene and mirai ui, by the
// name of that command.
@(private="file")
authored_kind :: proc(kind:asset.Fourcc) -> (name:string,authored:bool) {
    switch kind {
    case asset.KIND_SCENE: return "scene",true
    case asset.KIND_UI:    return "ui",true
    }
    return "",false
}

@(private="file")
authored_refusal :: proc(kind:string) -> string {
    return fmt.tprintf("a %s is not edited as tables: mirai %s read <asset> --out <file> gives its document, and mirai %s write <asset> <file> writes it back",kind,kind,kind)
}

MANIFEST :: "asset.json"

asset_unpack :: proc(_:string,args:[]string) -> int {
    if code:=positionals("unpack",args);code!=0 {return code}
    if len(args)!=2 {return misuse("unpack")}
    doc:asset.Document
    if !load("unpack",args[0],&doc) {return 1}
    if kind,authored:=authored_kind(doc.kind);authored {return failed("unpack",args[0],authored_refusal(kind))}
    if os.make_directory_all(args[1])!=nil && !os.is_dir(args[1]) {return failed("unpack",args[1],"the folder could not be created")}
    w:serial.Writer;serial.writer_init(&w)
    if error:=asset.document_text_write(&doc,&w,{schema=true,bulk=.Files});error!=.None {return failed("unpack",args[0],asset.error_text(error))}
    if serial.file_write_atomic(join(args[1],MANIFEST),serial.writer_bytes(&w))!=.None {return failed("unpack",join(args[1],MANIFEST),"could not be written")}
    for table in doc.tables {
        if .Bulk not_in table.flags {continue}
        for column in table.columns {
            target:=join(args[1],asset.bulk_file_name(table.name,column.name))
            if serial.file_write_atomic(target,column.data)!=.None {return failed("unpack",target,"could not be written")}
        }
    }
    return 0
}

asset_pack :: proc(_:string,args:[]string) -> int {
    if code:=positionals("pack",args);code!=0 {return code}
    if len(args)!=2 {return misuse("pack")}
    manifest:=join(args[0],MANIFEST)
    text,read_error:=serial.file_read(manifest)
    if read_error!=.None {return failed("pack",manifest,read_error==.Not_Found?"does not exist":"could not be read")}
    folder:=args[0]
    loader:=asset.Bulk_Loader{proc(user:rawptr,name:string,allocator:mem.Allocator) -> ([]u8,bool) {
        // A name, never a path: a manifest reads nothing outside its folder.
        if name=="" || name[0]=='.' || strings.contains_any(name,"/\\:") {return nil,false}
        data,error:=serial.file_read(join((^string)(user)^,name),allocator)
        return data,error==.None
    },&folder}
    doc:asset.Document
    problem,ok:=asset.document_text_read(&doc,string(text),loader)
    if !ok {
        line,column:=serial.text_position(string(text),problem.offset)
        reason:=problem.code!=.None?serial.text_error_words(problem.code):rule_text(problem.rule)
        fmt.eprintfln("mirai asset pack: %s:%d:%d: %s",manifest,line,column,reason)
        return 1
    }
    if kind,authored:=authored_kind(doc.kind);authored {return failed("pack",manifest,authored_refusal(kind))}
    if error:=asset.document_save(&doc,args[1]);error!=.None {return failed("pack",args[1],asset.error_text(error))}
    return 0
}

@(private="file")
// The assets folder of a project that folder is in, or folder itself outside one, and the
// path of folder under it with '/' ("" for the whole root).
assets_root_of :: proc(folder:string) -> (root,under:string) {
    absolute:=project.path_absolute(folder,context.temp_allocator)
    names:=project.FOLDER_NAMES
    for at:=absolute;;at=os.dir(at) {
        if os.base(at)==names[.Assets] {
            rest,_:=strings.replace_all(strings.trim_left(absolute[len(at):],"/\\"),"\\","/",context.temp_allocator)
            return at,rest
        }
        if os.dir(at)==at || os.dir(at)=="" {return folder,""}
    }
}

// Whether a path of a registry is under the folder under ("" is the whole root).
path_under :: proc(path,under:string) -> bool {
    return under=="" || path==under || strings.has_prefix(path,under) && len(path)>len(under) && path[len(under)]=='/'
}

// Brings the files of a folder to the versions the build reads (cook/upgrade):
// what opening a project does of its assets, for a folder that is of none.
asset_upgrade :: proc(root:string,args:[]string) -> int {
    if code:=positionals("upgrade",args);code!=0 {return code}
    if len(args)!=1 {return misuse("upgrade")}
    r:asset.Registry
    asset.registry_init(&r,args[0])
    defer asset.registry_destroy(&r)
    if error:=asset.registry_scan(&r);error!=.None {return failed("upgrade",args[0],asset.error_text(error))}
    report:=upgrade.registry(&r,upgrade.steps())
    defer upgrade.report_destroy(&report)
    if text:=upgrade.report_text(&report,context.temp_allocator);text!="" {fmt.println(text)}
    for note in report.notes {fmt.println(note)}
    for failure in report.failures {fmt.eprintfln("mirai asset upgrade: %s",failure)}
    return len(report.failures)==0?0:1
}

// Writes each asset in the store's canonical representation (Codecs.None).
asset_repack :: proc(root:string,args:[]string) -> int {
    if code:=positionals("repack",args);code!=0 {return code}
    if len(args)==0 {return misuse("repack")}
    bad,written:=0,0
    for path in args {
        defer free_all(context.temp_allocator)
        data,error:=asset.asset_file_read(path,context.temp_allocator)
        repacked:[]u8
        if error==.None {repacked,error=asset.document_written_as(data,.None,context.temp_allocator)}
        if error!=.None {
            bad+=failed("repack",path,asset.error_text(error))
            continue
        }
        if string(repacked)==string(data) {continue}
        if serial.file_write_atomic(path,repacked)!=.None {
            bad+=failed("repack",path,asset.error_text(.IO))
            continue
        }
        written+=1
        fmt.println(path)
    }
    fmt.printfln("%d of %d files written again",written,len(args))
    return bad==0?0:1
}
