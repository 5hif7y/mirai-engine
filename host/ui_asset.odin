package host

import "mirai:host/uitree"
import "mirai:ui"

// The records of the widgets the components of a tree name, by row of
// components, each linked already with the widgets it names, read from the
// assets as the registry holds them, in memory or on disk. files gets the
// stamp of every file read, to load the tree again when one changes. A
// transaction: false when a widget is missing, is not a .ui, does not read,
// or names through others a file that names it.
ui_tree_imports :: proc(a:^Assets,data:ui.Tree_Data,files:^[dynamic]uitree.Stamp=nil,allocator:=context.temp_allocator) -> (imports:[]ui.Tree_Data,ok:bool) {
    return uitree.load_imports(&a.registry,&a.types,data,files,allocator)
}
