package destruct

import "mirai:asset"
import "mirai:host"
import "mirai:std/geom"

@(private)
prepare_authored :: proc(p:^Prepared,types:^asset.Types) -> bool {
    file:asset.Asset
    if host.assets_source_open(&p.authored,&file)!=.None {return false}
    defer asset.asset_close(&file)
    view,error:=fracture_view(&file,types)
    if error!=.None {return false}
    if view.info.source_mesh!={} && view.info.source_mesh!=p.key.mesh {return false}
    f:=&p.fracture
    if fracture_geometry(view,f,p.key.scale,&p.tangents)!=.None {return false}
    if reserve(&p.anchors,len(view.pieces))!=nil || reserve(&p.connection_strength,len(view.connections))!=nil {return false}
    for piece in view.pieces {append(&p.anchors,piece.anchor)}
    for connection in view.connections {append(&p.connection_strength,connection.strength)}
    p.desc.lo,p.desc.hi=geom.mesh_bounds(f.mesh.positions[:])
    return true
}
