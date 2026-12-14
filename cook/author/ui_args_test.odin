package author

import "core:strings"
import "core:testing"

@(test)
a_new_node_takes_the_style_the_file_names_for_its_kind :: proc(t:^testing.T) {
    r:Test_Source
    if !document_of(t,&r,`{"styles":{"card":{"radius":8}},"nodes":[
        {"kind":"Box","style":"card"},{"kind":"Box"},{"kind":"Button"},{"kind":"Button"},{"kind":"Checkbox"}]}`) {return}
    testing.expect_value(t,r.nodes[1].style,u16(0))
    look:=r.nodes[2].style
    testing.expect(t,look!=0 && .Button in r.style_infos[look].defaults)
    testing.expect_value(t,r.nodes[3].style,look)
    if !document_of(t,&r,`{"styles":{"primary":{"family":"Control","defaults":["Button","Checkbox"]}}}`) {return}
    primary:=style_row(&r,"primary")
    testing.expect_value(t,int(r.nodes[2].style),primary)
    testing.expect_value(t,int(r.nodes[4].style),primary)
    why:=edit_source(&r,`{"styles":{"primary":{"family":"Control","defaults":["Text"]}}}`)
    testing.expect(t,strings.has_prefix(why,"styles.primary: defaults: a Text takes a style of family Text"),why)
}
