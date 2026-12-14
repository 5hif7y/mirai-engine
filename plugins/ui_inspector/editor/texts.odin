package ui_inspector_editor

import "mirai:cook/author"
import "mirai:editor"
import "mirai:engine/gui"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

TEXTS_LANGUAGES :: 16 // languages the window edits; the others are edited with texts.set

// The codes of the languages of the game, those its .strings name, the one
// its texts are written in first: read again when the assets change.
Texts_Languages :: struct {
    revision:u64, // of the assets they were read at
    codes:[TEXTS_LANGUAGES][gui.LANGUAGE_CODE]u8,
    count:int,
}
@(private)
texts_languages :: proc(s:^editor.Session,u:^Ui_Inspector) -> []string {
    l:=&u.languages
    if revision:=s.app.assets.registry.revision;l.revision!=revision || l.count==0 {
        texts:=editor.texts_open(s)
        l.revision,l.count=revision,min(len(texts.languages),TEXTS_LANGUAGES)
        for code,i in texts.languages[:l.count] {base.text_set(l.codes[i][:],code)}
    }
    out:=make([]string,l.count,context.temp_allocator)
    for &code,i in l.codes[:l.count] {out[i]=serial.text_field(code[:])}
    return out
}

// The text of a node in a language: what its key says there, or its own in
// the one texts are written in.
@(private)
node_text_in :: proc(s:^editor.Session,u:^Ui_Inspector,n:^ui.Tree_Node,language,source:string) -> string {
    if .Localized in n.flags {
        texts:=editor.texts_open(s)
        return author.texts_text(&texts,ui.tree_string(u.data.text,n.text),language)
    }
    return ui.tree_string(u.data.text,n.text) if language==source else ""
}

// Sets the text of a node in a language: of a localized one, what its key
// says there, for everything that shows the key, as a step of history of
// its .strings; of another, its own. Whether the .ui source changed.
@(private)
node_text_set :: proc(s:^editor.Session,u:^Ui_Inspector,n:^ui.Tree_Node,language,text:string) -> (source_changed:bool) {
    if .Localized not_in n.flags {
        return author.ui_json_set(u.rows[u.selected],"text",author.ui_json_quote(text))
    }
    texts:=editor.texts_open(s)
    problem:=author.texts_set(&texts,ui.tree_string(u.data.text,n.text),language,text)
    if problem=="" {problem=editor.texts_write(s,&texts,"Text")}
    if problem!="" {editor.notify(s,problem)}
    return false
}
