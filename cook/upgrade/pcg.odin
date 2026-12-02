package upgrade

import "core:mem"
import "mirai:asset"
import "mirai:std/base"
import mm "mirai:std/math"
import "mirai:std/serial"

PCG_KIND :: asset.Fourcc(u32('P')|u32('C')<<8|u32('G')<<16|u32('G')<<24)

// .pcg 2 to 3: authored points move off Scatter layers onto first-class
// Pcg_Layer_Kind.Authored layers.
//   - A density-0 Scatter layer holding authored points (and no field_expr)
//     becomes an Authored layer in place.
//   - A Scatter layer that both scatters (density > 0 or field_expr) and holds
//     authored points keeps its scatter layer and moves its authored points to
//     a new Authored layer with the next id.
//   - Layers without authored points stay as they were, rewritten with the v3
//     Pcg_Layer_Kind enum schema.
//   - A point of a layer the file does not have, or of one that takes none by
//     hand, was drawn by nothing: it goes (Left.Pcg_Points), and its cell
//     holds the points that stay.
@(private)
pcg_2 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    Pcg_Tier :: enum u8 {Macro,Meso,Micro}
    Pcg_Layer_Kind :: enum u8 {Scatter,Cascade,Grammar,Authored}
    Pcg_Info :: struct {
        seed:u32,
        cell_size:f32 `mirai:"min=4,max=256,unit=m"`,
        next_layer:u32,
        next_point:u32,
        ecotopes:u32 `mirai:"max=8"`,
        revision:u32,
    }
    Pcg_Ground_Rule :: struct {
        enabled:bool,
        slope:[2]f32 `mirai:"angle"`,
        height:[2]f32 `mirai:"unit=m"`,
        layers:[4]base.Asset_Id,
        weight:f32 `mirai:"min=0,max=1"`,
        whole:bool,
    }
    Pcg_Layer_Params :: struct {
        id:u32,
        tier:Pcg_Tier,
        kind:Pcg_Layer_Kind,
        parent_layer:u32,
        channel:u32 `mirai:"max=7"`,
        asset:base.Asset_Id,
        density:f32 `mirai:"min=0"`,
        radius:f32 `mirai:"min=0,unit=m"`,
        scale:[2]f32 `mirai:"min=0"`,
        height:[2]f32 `mirai:"min=0"`,
        yaw:f32 `mirai:"angle"`,
        tilt:f32 `mirai:"angle"`,
        align:f32 `mirai:"min=0,max=1"`,
        offset:[2]f32 `mirai:"unit=m"`,
        cull_distance:f32 `mirai:"min=0,unit=m"`,
        fade_distance:f32 `mirai:"min=0,unit=m"`,
        impostor_distance:f32 `mirai:"min=0,unit=m"`,
        filler:bool,
        collides:bool,
        dither_group:u16,
        ground_rule:Pcg_Ground_Rule,
    }
    Pcg_Layer_Row :: struct {
        params:Pcg_Layer_Params,
        field_first,field_count:u32,
        grammar_first,grammar_count:u32,
        symbol_first,symbol_count:u32,
    }
    Pcg_Point :: struct {
        position:[3]f32,
        rotation:mm.Quat,
        scale:[3]f32,
        layer:u32,
        point:u32,
    }
    Pcg_Cell_Row :: struct {
        coord:[2]i32,
        density_first,density_count:u32,
        ecotope_first,ecotope_count:u32,
        point_first,point_count:u32,
    }

    LAYERS_MAX :: 256
    allocator:=doc.allocator

    read_table :: proc(doc:^asset.Document,types:^asset.Types,name:string,$T:typeid,allocator:mem.Allocator) -> (out:[dynamic]T,found:bool,err:asset.Error) {
        idx,has:=asset.document_table(doc,name)
        if !has {return nil,false,.None}
        tbl:=&doc.tables[idx]
        if len(tbl.columns)!=1 {return nil,true,.Invalid}
        out_err:mem.Allocator_Error
        if out,out_err=make([dynamic]T,tbl.rows,allocator);out_err!=nil {return nil,true,.Out_Of_Memory}
        if tbl.rows==0 {return out,true,.None}
        target,known:=asset.types_index(types,T)
        if !known {delete(out);return nil,true,.Out_Of_Memory}
        migration:serial.Migration
        m_err:=serial.migration_init(&migration,&doc.schema,tbl.columns[0].type,&types.schema,target,allocator)
        defer serial.migration_destroy(&migration)
        if m_err!=.None {delete(out);return nil,true,m_err==.Out_Of_Memory?.Out_Of_Memory:.Invalid}
        serial.value_read(&migration,raw_data(out),tbl.columns[0].data,tbl.rows)
        return out,true,.None
    }

    infos,has_info,e0:=read_table(doc,c.types,"pcg",Pcg_Info,allocator)
    defer delete(infos)
    if e0!=.None {return e0}
    if !has_info || len(infos)!=1 {return .Invalid}
    info:=infos[0]

    layers,has_layers,e1:=read_table(doc,c.types,"layers",Pcg_Layer_Row,allocator)
    defer delete(layers)
    if e1!=.None {return e1}

    points,has_points,e2:=read_table(doc,c.types,"points",Pcg_Point,allocator)
    defer delete(points)
    if e2!=.None {return e2}

    text_len,symbol_len:=u32(0),u32(0)
    if t_idx,has_t:=asset.document_table(doc,"text");has_t {text_len=u32(doc.tables[t_idx].rows)}
    if s_idx,has_s:=asset.document_table(doc,"symbols");has_s {symbol_len=u32(doc.tables[s_idx].rows)}

    if has_points && len(points)>0 {
        GONE :: max(u32)
        remap:=make(map[u32]u32,allocator)
        defer delete(remap)
        gone:=0
        for &pt in points {
            mapped,seen:=remap[pt.layer]
            if !seen {
                at:=-1
                for &l,i in layers {if l.params.id==pt.layer {at=i;break}}
                mapped=GONE
                if at>=0 && layers[at].params.kind==.Scatter && layers[at].params.tier!=.Micro {
                    l:=&layers[at]
                    has_cascade:=false
                    for other in layers {if other.params.kind==.Cascade && other.params.parent_layer==l.params.id {has_cascade=true;break}}
                    if l.params.density==0 && l.field_count==0 && l.params.dither_group==0 && !has_cascade {
                        l.params.kind=.Authored
                        l.params.parent_layer=0
                        mapped=l.params.id
                    } else {
                        if len(layers)>=LAYERS_MAX || info.next_layer==0 || info.next_layer==max(u32) {return .Invalid}
                        mapped=info.next_layer
                        info.next_layer+=1
                        created:=l^
                        created.params.id=mapped
                        created.params.kind=.Authored
                        created.params.density=0
                        created.params.parent_layer=0
                        created.params.dither_group=0
                        created.params.ground_rule.enabled=false
                        created.field_first,created.field_count=text_len,0
                        created.grammar_first,created.grammar_count=text_len,0
                        created.symbol_first,created.symbol_count=symbol_len,0
                        if _,app_err:=append(&layers,created);app_err!=nil {return .Out_Of_Memory}
                    }
                }
                if _,no_room:=map_insert(&remap,pt.layer,mapped);no_room!=nil {return .Out_Of_Memory}
            }
            pt.layer=mapped
            if mapped==GONE {gone+=1}
        }
        kept:=len(points)
        if gone>0 {
            // The cells hold the points one after another: each keeps those of its own that stay.
            cells,_,e3:=read_table(doc,c.types,"cells",Pcg_Cell_Row,allocator)
            defer delete(cells)
            if e3!=.None {return e3}
            kept=0
            next:=0
            for &cell in cells {
                if int(cell.point_first)!=next || int(cell.point_count)>len(points)-next {return .Invalid}
                first:=kept
                for pt in points[next:][:cell.point_count] {
                    if pt.layer==GONE {continue}
                    points[kept]=pt
                    kept+=1
                }
                next+=int(cell.point_count)
                cell.point_first,cell.point_count=u32(first),u32(kept-first)
            }
            if next!=len(points) {return .Invalid}
            if idx,ok:=asset.document_table(doc,"cells");ok {asset.document_table_remove(doc,idx)}
            asset.document_put(doc,c.types,"cells",cells[:]) or_return
            c.left+={.Pcg_Points}
        }
        if idx,ok:=asset.document_table(doc,"points");ok {asset.document_table_remove(doc,idx)}
        if kept>0 {asset.document_put(doc,c.types,"points",points[:kept],{.Bulk}) or_return}
    }
    if idx,ok:=asset.document_table(doc,"pcg");ok {asset.document_table_remove(doc,idx)}
    asset.document_put_row(doc,c.types,"pcg",&info) or_return
    if has_layers {
        if idx,ok:=asset.document_table(doc,"layers");ok {asset.document_table_remove(doc,idx)}
        asset.document_put(doc,c.types,"layers",layers[:]) or_return
    }
    return .None
}
