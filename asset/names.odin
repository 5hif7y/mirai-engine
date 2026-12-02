package asset

import "core:strings"


// A name a file can have: what no file system takes becomes _, and the
// spaces and dots of its ends go. "unnamed" when nothing is left. In the
// temp allocator.
safe_name :: proc(name:string) -> string {
    cleaned:=name_clean(name)
    return cleaned if cleaned!="" else "unnamed"
}

// Where under the folder of an import the output named name goes: each part
// between '/' as safe_name makes it, without the parts that are empty, "."
// or "..". "unnamed" when no part is left. In the temp allocator.
safe_path :: proc(name:string) -> string {
    b:=strings.builder_make(context.temp_allocator)
    rest:=name
    for part in strings.split_iterator(&rest,"/") {
        cleaned:=name_clean(part)
        if cleaned=="" {continue}
        if strings.builder_len(b)>0 {strings.write_byte(&b,'/')}
        strings.write_string(&b,cleaned)
    }
    return strings.to_string(b) if strings.builder_len(b)>0 else "unnamed"
}

@(private="file")
name_clean :: proc(name:string) -> string {
    b:=strings.builder_make(context.temp_allocator)
    for r in name {
        switch {
        case r<32 || r==127,r=='<',r=='>',r==':',r=='"',r=='/',r=='\\',r=='|',r=='?',r=='*',r=='#':
            strings.write_byte(&b,'_')
        case:
            strings.write_rune(&b,r)
        }
    }
    return strings.trim(strings.to_string(b)," .")
}
