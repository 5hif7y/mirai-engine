#+build darwin, linux
package macos_launcher

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"

main :: proc() {
    a:=context.temp_allocator
    self_dir,_:=os.get_executable_directory(a)
    root,_:=os.lookup_env("MIRAI_ROOT",a)
    home,_:=os.lookup_env("HOME",a)
    path,_:=os.lookup_env("PATH",a)
    bin,found:=launcher_find_mirai(self_dir,root,home,path)
    if !found {
        fmt.eprintln("Mirai.app: cannot find bin/mirai beside the app or on PATH")
        os.exit(1)
    }
    // Finder supplies a minimal PATH. Keep the selected engine first for child tools.
    search:=fmt.tprintf("%s:%s:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                        filepath.dir(bin),path)
    if posix.setenv("PATH",strings.clone_to_cstring(search,a),true)!=.OK ||
       posix.unsetenv("MIRAI_ROOT")!=.OK {
        fmt.eprintln("Mirai.app: cannot set the engine environment")
        os.exit(1)
    }
    program:=strings.clone_to_cstring(bin,a)
    argv:=[4]cstring{program,"edit","--launcher",nil}
    _=posix.execv(program,raw_data(argv[:]))
    fmt.eprintfln("Mirai.app: could not exec %s",bin)
    os.exit(127)
}

launcher_find_mirai :: proc(self_dir,root,home,path:string) -> (string,bool) {
    executable :: proc(dir:string) -> (string,bool) {
        if !filepath.is_abs(dir) {return "",false}
        file,err:=filepath.join({dir,"mirai"},context.temp_allocator)
        if err!=nil || !os.is_file(file) {return "",false}
        if posix.access(strings.clone_to_cstring(file,context.temp_allocator),{.X_OK})!=.OK {
            return "",false
        }
        return file,true
    }
    // Mirai.app/Contents/MacOS is three levels below the engine root.
    package_root:=filepath.dir(filepath.dir(filepath.dir(self_dir)))
    for base,i in ([3]string{package_root,root,home}) {
        if base=="" {continue}
        subdir:=i==2?".local/bin":"bin"
        dir,err:=filepath.join({base,subdir},context.temp_allocator)
        if err!=nil {continue}
        if file,ok:=executable(dir);ok {return file,true}
    }
    rest:=path
    for dir in strings.split_iterator(&rest,":") {
        if file,ok:=executable(dir);ok {return file,true}
    }
    return "",false
}
