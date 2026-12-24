package online

import "core:testing"
import "mirai:kai"

@(test)
account_handles_are_unambiguous :: proc(t:^testing.T) {
    for text in ([]string{"","ab","1ab","-sam","_sam","@ana","a.b","abc ","abc\x00","a\xffa",
                         "ábc","a\nb","abcdefghijklmnopqrstuvwxyz","ADMIN","root","system",
                         "mirai","kai","guest","Support","staff","official","help","api",
                         "www","play","games","mod","moderator","security"}) {
        _,ok:=account_handle(text)
        testing.expect(t,!ok)
    }
    a,ok:=account_handle("Z_0-X")
    b,mention:=account_handle("@z_0-x",true)
    testing.expect(t,ok && mention && a=="z_0-x" && b==a)
    for s in ([]string{"bad\xff","bad\n","\xc2\x80","\x7f"}) {testing.expect(t,!kai.name_valid(s))}
}
