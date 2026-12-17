#+build darwin, linux
package macos_launcher

import "core:fmt"
import "core:os"
import "core:testing"
import "mirai:std/base"

@(test)
launcher_prefers_the_packaged_tool_and_skips_non_executables :: proc(t:^testing.T) {
    dir:=base.test_folder(t,"macos-launcher")
    if dir=="" {return}
    self:=fmt.tprintf("%s/My Engine/Mirai.app/Contents/MacOS",dir)
    root:=fmt.tprintf("%s/alternate",dir)
    path:=fmt.tprintf("relative:%s/tools",dir)
    for suffix in ([4]string{"tools",".local/bin","alternate/bin","My Engine/bin"}) {
        folder:=fmt.tprintf("%s/%s",dir,suffix)
        if !testing.expect(t,os.make_directory_all(folder)==nil) {return}
        bin:=fmt.tprintf("%s/mirai",folder)
        if !testing.expect(t,os.write_entire_file(bin,"test",{.Read_User,.Execute_User})==nil) {return}
        found,ok:=launcher_find_mirai(self,root,dir,path)
        testing.expectf(t,ok && found==bin,"expected %s, got %s",bin,found)
    }
    bin:=fmt.tprintf("%s/My Engine/bin/mirai",dir)
    testing.expect(t,os.remove(bin)==nil && os.write_entire_file(bin,"test")==nil)
    found,ok:=launcher_find_mirai(self,root,dir,path)
    testing.expect(t,ok && found==fmt.tprintf("%s/bin/mirai",root))
    _,ok=launcher_find_mirai(self,"","","")
    testing.expect(t,!ok)
}
