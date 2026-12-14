package upgrade

import "mirai:asset"

// Both axes reference rows by index. Keep those indices while flattening the sizes.
@(private)
UI_Size_20 :: struct {kind:enum u8 {Fit,Grow,Fixed,Percent},value,min,max:f32}
@(private)
UI_Grid_20 :: struct {count:u8,columns:[12]UI_Size_20}
@(private)
UI_Grid_21 :: struct {first,count:u32}

@(private)
ui_20 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    table,found:=asset.document_table(doc,asset.UI_TABLE_GRID_TRACKS)
    if !found {return .None}
    old:=make([dynamic]UI_Grid_20,context.temp_allocator)
    asset.document_rows(doc,c.types,asset.UI_TABLE_GRID_TRACKS,&old) or_return
    if len(old)>int(max(u16)) {return .Invalid}
    rows:=make([dynamic]UI_Grid_21,context.temp_allocator)
    sizes:=make([dynamic]UI_Size_20,context.temp_allocator)
    for &grid in old {
        if grid.count==0 || int(grid.count)>len(grid.columns) {return .Invalid}
        row:=UI_Grid_21{u32(len(sizes)),u32(grid.count)}
        if _,err:=append(&rows,row);err!=nil {return .Out_Of_Memory}
        if _,err:=append(&sizes,..grid.columns[:grid.count]);err!=nil {return .Out_Of_Memory}
    }
    asset.document_table_remove(doc,table)
    asset.document_put(doc,c.types,asset.UI_TABLE_GRID_TRACKS,rows[:]) or_return
    asset.document_put(doc,c.types,asset.UI_TABLE_GRID_SIZES,sizes[:]) or_return
    return .None
}
