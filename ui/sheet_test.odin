package ui

import "mirai:std/serial"

// The theme of the editor, the sheet the tests of the controls draw with.
TEST_THEME :: #load("../assets/editor/theme.ui")

// context_init with the theme of the editor as the sheet.
test_context_init :: proc(ctx:^Context,desc:Context_Desc) -> bool {
    if !context_init(ctx,desc) {return false}
    reading:=Reading{raw=string(TEST_THEME),allocator=context.temp_allocator}
    data,_,ok:=tree_source_read(&reading)
    if !ok || !context_sheet_set(ctx,data) {
        context_destroy(ctx)
        return false
    }
    return true
}

// Gives a color token of the sheet another value.
test_tone_set :: proc(ctx:^Context,name:string,color:Color) {
    for &token in ctx.sheet_tokens {if serial.text_field(token.name[:])==name {token.color=color}}
}
