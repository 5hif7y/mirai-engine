package upgrade

import "mirai:asset"
import "mirai:std/base"
import "mirai:std/serial"

// The reader fills absent page links and choice names with zero by field name.
// A gradient upgraded from Right or Down already has an angle in its style,
// but its old key set still owns only Gradient. Without the angle key, extends
// replaces that angle on the next edit. Native v14 styles can inherit it separately.
@(private)
ui_14 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    table,found:=asset.document_table(doc,asset.UI_TABLE_STYLE_INFOS)
    if !found {return .None}
    infos:=&doc.tables[table]
    if len(infos.columns)!=1 {return .Invalid}
    col:=&infos.columns[0]
    s:=&doc.schema
    sets:=serial.schema_field(s,col.type,base.name_hash("sets"))
    if sets==nil {return .None}
    keys:=serial.schema_type(s,sets.type)
    if keys==nil || keys.kind!=.Bit_Set || keys.size!=8 {return .Invalid}
    choices:=serial.schema_choices(s,sets.type)
    gradient,angle:=-1,0
    for key in choices {
        if key.name=="Gradient_Angle" {return .None}
        if key.name=="Gradient" {gradient=int(key.value)}
        angle=max(angle,int(key.value)+1)
    }
    if gradient<0 {return .None}
    stride,offset:=col.size,int(sets.offset)
    if angle>=64 || offset+8>stride || u64(infos.rows)*u64(stride)!=u64(len(col.data)) {return .Invalid}
    changed:=false
    for row in 0..<infos.rows {
        bits:=col.data[row*stride+offset:][:8]
        if bits[gradient/8]&(1<<uint(gradient%8))==0 {continue}
        bits[angle/8]|=1<<uint(angle%8)
        changed=true
    }
    if !changed {return .None}
    expanded,error:=make([]serial.Choice,len(choices)+1,doc.allocator)
    if error!=nil {return .Out_Of_Memory}
    defer delete(expanded,doc.allocator)
    copy(expanded,choices)
    expanded[len(choices)]={"Gradient_Angle",i64(angle)}
    index,ok:=serial.schema_type_add(s,{kind=.Bit_Set,size=8,align=keys.align},choices=expanded)
    if !ok {return .Out_Of_Memory}
    old:=serial.schema_fields(s,col.type)
    fields,copy_error:=make([]serial.Field,len(old),doc.allocator)
    if copy_error!=nil {return .Out_Of_Memory}
    defer delete(fields,doc.allocator)
    copy(fields,old)
    for &field in fields {if field.name=="sets" {field.type=index}}
    col.type,ok=serial.schema_type_add(s,s.types[col.type],fields)
    if !ok {return .Out_Of_Memory}
    if !serial.schema_hashes_update(s,&doc.hashes) {return .Out_Of_Memory}
    return .None
}
