package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "mirai:asset"
import "mirai:std/base"

// The ids of what the imports of the demo wrote. An import gives a part a
// random id the first time and keeps it every time after, in the file it
// writes beside its source, which records the source and the name of what it
// took (asset.Import_Info): the demo reads them from there.

// The asset of kind that the import of source (relative to the demo) wrote for
// what the source names name.
@(private)
imported_id :: proc(o:^Out,source:string,kind:asset.Fourcc,name:string) -> base.Asset_Id {
    from:=filepath.base(source)
    w:=os.walker_create(filepath.dir(path(o,source),context.temp_allocator))
    defer os.walker_destroy(&w)
    for info in os.walker_walk(&w) {
        if info.type!=.Regular {continue}
        header,imported,found,error:=asset.import_peek(info.fullpath,&o.w.types)
        if error!=.None || !found || header.kind!=kind {continue}
        if base.text_get(imported.source[:])==from && base.text_get(imported.name[:])==name {return header.id}
    }
    known,_:=asset.kind_info(kind)
    fmt.eprintfln("demo_content: the import of %s wrote no %s named %s",source,known.name,name)
    o.w.failed=true
    return {}
}
