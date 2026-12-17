package main

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:std/base"

@(test)
macos_app_scaffold_names_the_launcher_and_icon :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=base.test_folder(t,"macos-package")
    if root=="" {return}
    bundle,ok:=package_macos_app_scaffold(root,"1.2.3")
    if !testing.expect(t,ok && bundle==join(root,"Mirai.app")) {return}
    contents:=join(bundle,"Contents")
    testing.expect(t,os.is_dir(join(contents,"MacOS")))
    plist,err:=os.read_entire_file(join(contents,"Info.plist"),context.temp_allocator)
    if !testing.expect(t,err==nil) {return}
    for text in ([5]string{"CFBundleExecutable","Mirai","AppIcon","ar.net.mirai.editor","1.2.3"}) {
        testing.expectf(t,strings.contains(string(plist),text),"missing %s",text)
    }
    icon,ie:=os.read_entire_file(join(contents,"Resources","AppIcon.icns"),context.temp_allocator)
    testing.expect(t,ie==nil && len(icon)>8 && string(icon[:4])=="icns")
}
