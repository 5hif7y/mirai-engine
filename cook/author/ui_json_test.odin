package author

import "core:strings"
import "core:testing"

@(test)
ordered_json_keeps_asset_identity_and_moves_subtrees :: proc(t:^testing.T) {
    for text in ([]string{`{}`,`[]`,`"ok"`,`{"id":"ok"}`,`{"id":"abc","nodes":[{"name":"foo"}]}`}) {
        testing.expectf(t,ui_json_parse(text)!=nil,"failed to read %s",text)
    }
    for text in ([]string{"",`[1,]`,`{"a":0,"a":1}`,`{} true`,`{"n":`}) {testing.expect(t,ui_json_parse(text)==nil)}
    root:=ui_json_parse(`{"id":"abc","params":{"caption":"label.text"},"nodes":[{"name":"root","kind":"Box","children":[{"name":"label","kind":"Text","text":"Café \"tea\""}]},{"name":"last","kind":"Button","nav":["label"]}]}`)
    if !testing.expect(t,root!=nil) {return}
    rows:=ui_json_rows(root)
    if !testing.expect_value(t,len(rows),3) {return}
    testing.expect(t,!ui_json_set(root,"id",`"new"`))
    testing.expect_value(t,ui_json_value(rows[1],"text"),`Café "tea"`)
    testing.expect(t,!ui_json_rename(root,rows[1],"last"))
    testing.expect(t,ui_json_rename(root,rows[1],"title"))
    testing.expect_value(t,ui_json_value(ui_json_get(root,"params"),"caption"),"title.text")
    testing.expect_value(t,ui_json_items(rows[2],"nav")[0].value,"title")
    testing.expect(t,!ui_json_move(rows[0],rows[1]))
    testing.expect(t,ui_json_move(rows[2],rows[0],rows[1]))
    testing.expect(t,ui_json_rows(root)[1]==rows[2])
    testing.expect(t,ui_json_insert(rows[0],`{"name":"after","kind":"Box"}`)!=nil)
    testing.expect(t,ui_json_delete(root,rows[1]))
    testing.expect_value(t,ui_json_items(rows[2],"nav")[0].value,"")
    bytes:=string(ui_json_bytes(root))
    testing.expect(t,strings.has_prefix(bytes,"{\n  \"id\": \"abc\",\n  \"params\": {},"))
    testing.expect_value(t,string(ui_json_bytes(ui_json_parse(bytes))),bytes)
}
