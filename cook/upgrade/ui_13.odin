package upgrade

import "core:mem"
import "mirai:asset"
import "mirai:std/base"
import "mirai:std/serial"
import uf "mirai:std/ui_format"

// UI 12 to 13: Image, View, Particles and image-bearing containers draw
// style.fill literally ({0,0,0,0} is transparent instead of opaque white).
// Any style row with zero fill used by those nodes becomes {255,255,255,255};
// style 0 or any style shared with non-image nodes is cloned so non-image
// nodes keep their original transparent fill.
@(private)
ui_12 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    nodes_idx,has_nodes:=asset.document_table(doc,asset.UI_TABLE_NODES)
    if !has_nodes || doc.tables[nodes_idx].rows==0 {return .None}
    nodes_table:=&doc.tables[nodes_idx]
    if len(nodes_table.columns)!=1 {return .Invalid}
    node_col:=&nodes_table.columns[0]
    node_type:=serial.schema_type(&doc.schema,node_col.type)
    if node_type==nil || node_type.kind!=.Struct || node_type.size==0 {return .Invalid}
    if u64(nodes_table.rows)*u64(node_type.size)!=u64(len(node_col.data)) {return .Invalid}
    kind_f:=serial.schema_field(&doc.schema,node_col.type,base.name_hash("kind"))
    style_f:=serial.schema_field(&doc.schema,node_col.type,base.name_hash("style"))
    image_f:=serial.schema_field(&doc.schema,node_col.type,base.name_hash("image"))
    if kind_f==nil || style_f==nil || image_f==nil {return .Invalid}
    if u64(kind_f.offset)+1>u64(node_type.size) || u64(style_f.offset)+2>u64(node_type.size) || u64(image_f.offset)+2>u64(node_type.size) {return .Invalid}

    styles_idx,has_styles:=asset.document_table(doc,asset.UI_TABLE_STYLES)
    style_count:=doc.tables[styles_idx].rows if has_styles else 0
    style_stride:=u32(0)
    fill_off:=u32(0)
    if has_styles && style_count>0 {
        styles_table:=&doc.tables[styles_idx]
        if len(styles_table.columns)!=1 {return .Invalid}
        style_col:=&styles_table.columns[0]
        st:=serial.schema_type(&doc.schema,style_col.type)
        if st==nil || st.kind!=.Struct || st.size==0 {return .Invalid}
        if u64(style_count)*u64(st.size)!=u64(len(style_col.data)) {return .Invalid}
        ff:=serial.schema_field(&doc.schema,style_col.type,base.name_hash("fill"))
        if ff==nil || u64(ff.offset)+4>u64(st.size) {return .Invalid}
        style_stride,fill_off=st.size,ff.offset
    }

    allocator:=doc.allocator
    slots:=max(style_count,1)
    used_image,e1:=make([]bool,slots,allocator);defer delete(used_image,allocator)
    used_other,e2:=make([]bool,slots,allocator);defer delete(used_other,allocator)
    if e1!=nil || e2!=nil {return .Out_Of_Memory}

    is_image_node :: proc(kind:uf.Node_Kind,image:u16) -> bool {
        if kind==.Image || kind==.View || kind==.Particles {return true}
        return image!=0 && uf.node_kind_holds(kind) && kind!=.Button
    }

    node_stride:=int(node_type.size)
    for row in 0..<nodes_table.rows {
        base_at:=row*node_stride
        kind:=uf.Node_Kind(node_col.data[base_at+int(kind_f.offset)])
        if kind==.Component {continue}
        style:=int((^u16)(&node_col.data[base_at+int(style_f.offset)])^)
        image:=(^u16)(&node_col.data[base_at+int(image_f.offset)])^
        if style>=slots {return .Invalid}
        if is_image_node(kind,image) {used_image[style]=true} else {used_other[style]=true}
    }

    // Conservatively treat styles referenced by overrides as shared so non-image overrides stay untouched.
    if over_idx,has_over:=asset.document_table(doc,asset.UI_TABLE_OVERRIDES);has_over && doc.tables[over_idx].rows>0 {
        ot:=&doc.tables[over_idx]
        if len(ot.columns)==1 {
            oc:=&ot.columns[0]
            ost:=serial.schema_type(&doc.schema,oc.type)
            val_f:=serial.schema_field(&doc.schema,oc.type,base.name_hash("values"))
            if ost!=nil && ost.kind==.Struct && val_f!=nil && u64(ot.rows)*u64(ost.size)==u64(len(oc.data)) {
                ov_style_f:=serial.schema_field(&doc.schema,val_f.type,base.name_hash("style"))
                if ov_style_f!=nil && u64(val_f.offset)+u64(ov_style_f.offset)+2<=u64(ost.size) {
                    for row in 0..<ot.rows {
                        s:=int((^u16)(&oc.data[row*int(ost.size)+int(val_f.offset+ov_style_f.offset)])^)
                        if s<slots {used_other[s]=true}
                    }
                }
            }
        }
    }

    fill_zero :: proc(data:[]u8,row,stride,off:int) -> bool {
        at:=row*stride+off
        return data[at]==0 && data[at+1]==0 && data[at+2]==0 && data[at+3]==0
    }
    fill_white :: proc(data:[]u8,row,stride,off:int) {
        at:=row*stride+off
        data[at],data[at+1],data[at+2],data[at+3]=255,255,255,255
    }

    need_work:=false
    for s in 0..<slots {
        if !used_image[s] {continue}
        if style_count==0 || fill_zero(doc.tables[styles_idx].columns[0].data,s,int(style_stride),int(fill_off)) {
            need_work=true
            break
        }
    }
    if !need_work {return .None}

    // Special case: file had no styles table at all, yet an image node used style 0.
    if !has_styles || style_count==0 {
        Style_12 :: struct {fill:[4]u8}
        rows:=[2]Style_12{{},{fill={255,255,255,255}}}
        asset.document_put(doc,c.types,asset.UI_TABLE_STYLES,rows[:]) or_return
        // Re-fetch node column slice after document_put may have reallocated doc.tables.
        nodes_table=&doc.tables[nodes_idx]
        node_col=&nodes_table.columns[0]
        for row in 0..<nodes_table.rows {
            base_at:=row*node_stride
            kind:=uf.Node_Kind(node_col.data[base_at+int(kind_f.offset)])
            if kind==.Component {continue}
            image:=(^u16)(&node_col.data[base_at+int(image_f.offset)])^
            style_ptr:=(^u16)(&node_col.data[base_at+int(style_f.offset)])
            if is_image_node(kind,image) && style_ptr^==0 {style_ptr^=1}
        }
        return .None
    }

    // Build style updates: image-only styles > 0 are updated in place; style 0
    // or styles shared with non-image nodes are cloned with white fill.
    remap,e3:=make([]i32,style_count,allocator);defer delete(remap,allocator)
    updated_in_place,e4:=make([]bool,style_count,allocator);defer delete(updated_in_place,allocator)
    if e3!=nil || e4!=nil {return .Out_Of_Memory}
    for &r in remap {r=-1}

    extra_styles,e5:=make([dynamic]u8,allocator);defer delete(extra_styles)
    if e5!=nil {return .Out_Of_Memory}
    next_style:=style_count
    style_data:=doc.tables[styles_idx].columns[0].data
    for s in 0..<style_count {
        if !used_image[s] || !fill_zero(style_data,s,int(style_stride),int(fill_off)) {continue}
        if s>0 && !used_other[s] {
            fill_white(style_data,s,int(style_stride),int(fill_off))
            updated_in_place[s]=true
        } else {
            if next_style>int(max(u16)) {return .Invalid}
            src:=style_data[s*int(style_stride):][:int(style_stride)]
            at:=len(extra_styles)
            if _,err:=append(&extra_styles,..src);err!=nil {return .Out_Of_Memory}
            fill_white(extra_styles[at:],0,int(style_stride),int(fill_off))
            remap[s]=i32(next_style)
            next_style+=1
        }
    }

    if len(extra_styles)>0 {
        grown,gerr:=make([]u8,len(style_data)+len(extra_styles),allocator)
        if gerr!=nil {return .Out_Of_Memory}
        copy(grown,style_data)
        copy(grown[len(style_data):],extra_styles[:])
        delete(doc.tables[styles_idx].columns[0].data,allocator)
        doc.tables[styles_idx].columns[0].data=grown
        doc.tables[styles_idx].rows=next_style
        for row in 0..<nodes_table.rows {
            base_at:=row*node_stride
            kind:=uf.Node_Kind(node_col.data[base_at+int(kind_f.offset)])
            if kind==.Component {continue}
            image:=(^u16)(&node_col.data[base_at+int(image_f.offset)])^
            if !is_image_node(kind,image) {continue}
            style_ptr:=(^u16)(&node_col.data[base_at+int(style_f.offset)])
            if int(style_ptr^)<len(remap) && remap[style_ptr^]>=0 {style_ptr^=u16(remap[style_ptr^])}
        }
    }

    // Variants: update zero-fill Fill patches on image-only styles, and clone
    // rules for any cloned styles so state/variant looks keep working.
    if var_idx,has_var:=asset.document_table(doc,asset.UI_TABLE_VARIANTS);has_var && doc.tables[var_idx].rows>0 {
        vt:=&doc.tables[var_idx]
        if len(vt.columns)!=1 {return .Invalid}
        vc:=&vt.columns[0]
        vst:=serial.schema_type(&doc.schema,vc.type)
        if vst==nil || vst.kind!=.Struct || u64(vt.rows)*u64(vst.size)!=u64(len(vc.data)) {return .Invalid}
        vs_f:=serial.schema_field(&doc.schema,vc.type,base.name_hash("style"))
        vp_f:=serial.schema_field(&doc.schema,vc.type,base.name_hash("patch"))
        if vs_f!=nil && vp_f!=nil && u64(vs_f.offset)+2<=u64(vst.size) {
            pf_f:=serial.schema_field(&doc.schema,vp_f.type,base.name_hash("fields"))
            pv_f:=serial.schema_field(&doc.schema,vp_f.type,base.name_hash("values"))
            fill_bit:=u32(1) // Style_Field.Fill is bit 0
            if pf_f!=nil {
                for ch in serial.schema_choices(&doc.schema,pf_f.type) {
                    if ch.name=="Fill" {fill_bit=u32(1)<<u32(ch.value);break}
                }
            }
            vfill_off:=-1
            vfields_off:=-1
            if pf_f!=nil && pv_f!=nil {
                if vf_f:=serial.schema_field(&doc.schema,pv_f.type,base.name_hash("fill"));vf_f!=nil {
                    f_off:=int(vp_f.offset+pf_f.offset)
                    c_off:=int(vp_f.offset+pv_f.offset+vf_f.offset)
                    if f_off+4<=int(vst.size) && c_off+4<=int(vst.size) {vfields_off,vfill_off=f_off,c_off}
                }
            }
            extra_vars,verr:=make([dynamic]u8,allocator);defer delete(extra_vars)
            if verr!=nil {return .Out_Of_Memory}
            vstride:=int(vst.size)
            for row in 0..<vt.rows {
                base_at:=row*vstride
                s:=int((^u16)(&vc.data[base_at+int(vs_f.offset)])^)
                if s>=style_count {continue}
                if updated_in_place[s] && vfields_off>=0 {
                    fields:=(^u32)(&vc.data[base_at+vfields_off])^
                    if fields&fill_bit!=0 && fill_zero(vc.data,row,vstride,vfill_off) {
                        fill_white(vc.data,row,vstride,vfill_off)
                    }
                } else if remap[s]>=0 {
                    at:=len(extra_vars)
                    if _,err:=append(&extra_vars,..vc.data[base_at:][:vstride]);err!=nil {return .Out_Of_Memory}
                    (^u16)(&extra_vars[at+int(vs_f.offset)])^=u16(remap[s])
                    if vfields_off>=0 {
                        fields:=(^u32)(&extra_vars[at+vfields_off])^
                        if fields&fill_bit!=0 && fill_zero(extra_vars[at:],0,vstride,vfill_off) {
                            fill_white(extra_vars[at:],0,vstride,vfill_off)
                        }
                    }
                }
            }
            if len(extra_vars)>0 {
                grown,gerr:=make([]u8,len(vc.data)+len(extra_vars),allocator)
                if gerr!=nil {return .Out_Of_Memory}
                copy(grown,vc.data)
                copy(grown[len(vc.data):],extra_vars[:])
                delete(vc.data,allocator)
                vc.data=grown
                vt.rows+=len(extra_vars)/vstride
            }
        }
    }
    return .None
}
