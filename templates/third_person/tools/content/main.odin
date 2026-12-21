package main

import "core:os"
import "mirai:asset"
import "mirai:cook/content"
import "mirai:std/base"
import world "generated:editor_world"

// Writes what no art source holds: the clips of the robot and its .character (hero.odin), the
// props of the islands (props.odin) and the sounds and the music (sounds.odin). mirai content
// builds and runs it in the root of the project; a second run writes nothing.

// The id an import wrote at path: random the first time, kept after.
asset_at :: proc(w:^content.Writer,path:string) -> base.Asset_Id {
    file,found:=asset.registry_find_path(&w.registry,path)
    if !found {content.check(w,path,.Not_Found);return {}}
    return file.id
}

main :: proc() {
    w:content.Writer
    if !content.open(&w,world.info()) {os.exit(1)}
    write_sounds(&w)
    write_hero(&w)
    write_props(&w)
    free_all(context.temp_allocator)
    os.exit(content.close(&w))
}
