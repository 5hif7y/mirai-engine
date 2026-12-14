package author

import "mirai:asset"
import "mirai:host"
import "mirai:std/base"
import "mirai:ui"

// What an agent authors an interface or a scene with: the nested documents
// the API of the editor exchanges (ui.inspect and ui.write, scene.inspect
// with root and scene.write), between their text and the records of an asset,
// with no editor. The editor reads and writes them through this package, and
// so does the program of mirai ui and mirai scene (command.odin).

// The files of a project a document names and reads: the registry that finds
// them, those it holds in memory included, and the types of their tables. Zero: none.
Assets :: struct {
    registry:^asset.Registry,
    types:^asset.Types,
}

assets_of :: proc(a:^host.Assets) -> Assets {
    if a==nil {return {}}
    return {&a.registry,&a.types}
}

// The name of a file of the assets as people read it; missing for one the
// registry does not have.
file_name_of :: proc(a:Assets,id:base.Asset_Id,missing:="") -> string {
    if a.registry==nil || id=={} {return ""}
    return doc_use_name(a,id,missing)
}

// The nodes of a component of data (row plus one); none outside it.
data_template :: proc(data:ui.Tree_Data,component:int) -> []ui.Tree_Node {
    if component<=0 || component>len(data.components) {return nil}
    c:=data.components[component-1]
    if u64(c.first)+u64(c.count)>u64(len(data.component_nodes)) {return nil}
    return data.component_nodes[c.first:][:c.count]
}

// The nodes a node of the tree counts as when its components are expanded.
tree_node_count :: proc(data:ui.Tree_Data,node:ui.Tree_Node,depth:int) -> int {
    if node.kind!=.Component {return 1}
    if node.component==0 || int(node.component)>len(data.components) || depth>ui.TREE_DEPTH {return 0}
    c:=data.components[node.component-1]
    if u64(c.first)+u64(c.count)>u64(len(data.component_nodes)) {return 0}
    total:=0
    for n in data.component_nodes[c.first:][:c.count] {total+=tree_node_count(data,n,depth+1)}
    return total
}
