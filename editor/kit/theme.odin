package kit

import "mirai:ui"

// The widgets and the look of the editor, which a game does not contain. The
// look is a style file of the kind the interfaces of a game use, its tokens
// and its named styles (the button and its variants), and it is read as a
// game reads one: what changes it is that file, edited as any other .ui.
THEME :: #load("../../assets/editor/theme.ui")

// Gives ctx the theme as its sheet: a transaction.
theme_set :: proc(ctx:^ui.Context) -> bool {
    reading:=ui.Reading{raw=string(THEME),allocator=context.temp_allocator}
    data,_,ok:=ui.tree_source_read(&reading)
    if !ok {return false}
    return ui.context_sheet_set(ctx,data)
}
