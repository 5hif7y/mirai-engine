package shaders

import "core:strings"
import "core:testing"

// A field added to what catalog.json holds changes the request, so a generation whose Slang sources
// are the same is not taken as current and the file is written with it.
@(test)
stamp_request_knows_the_fields_of_the_catalog :: proc(t:^testing.T) {
    schema:=catalog_schema()
    for field in ([]string{"rebase","births","attribute_fields","programs"}) {
        testing.expectf(t,strings.contains(schema,field),"the request does not know %s of the catalog",field)
    }
}
