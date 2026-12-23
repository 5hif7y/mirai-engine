#+build windows
package platform

import "base:intrinsics"
import "core:testing"
import win32 "core:sys/windows"
import "mirai:std/x86"

@(private="file")
Unwind_Test :: struct {
    code:^Code_Unwinder,
    data,read:int, // steps made by unwind data, and those the code gave the same
    wrong:int,
}

// Each frame of the stack of whoever calls, stepped by its unwind data and by its code.
@(private="file")
unwind_test_walk :: proc(u:^Unwind_Test) {
    c:Aligned_Context
    RtlCaptureContext(&c.ctx)
    low,high:win32.ULONG_PTR
    GetCurrentThreadStackLimits(&low,&high)
    for i in 0..<64 {
        by_code:=c
        at:=c.Rip
        if stack_step(&c.ctx,u64(low),u64(high),i==0,nil)!=.Data || c.Rip==0 {break}
        u.data+=1
        if !code_step(&by_code.ctx,u64(low),u64(high),u.code) {continue}
        if by_code.Rip==c.Rip && by_code.Rsp==c.Rsp {u.read+=1} else {u.wrong+=1}
    }
}

@(private="file")
unwind_test_deep :: #force_no_inline proc(u:^Unwind_Test,n:int) -> int {
    buffer:[200]u8
    intrinsics.volatile_store(&buffer[n],u8(n))
    if n==0 {unwind_test_walk(u);return 1}
    return unwind_test_deep(u,n-1)+int(intrinsics.volatile_load(&buffer[n]))
}

// The caller the code gives is the one the unwind data gives, frame by frame
// of a live stack: this test, its runner and the system.
@(test)
the_code_gives_the_caller_the_unwind_data_gives :: proc(t:^testing.T) {
    code,error:=new(Code_Unwinder)
    if !testing.expect(t,error==nil) {return}
    defer free(code)
    code.walk.tables,error=x86.tables_make()
    if !testing.expect(t,error==nil) {return}
    defer x86.tables_destroy(code.walk.tables)
    u:=Unwind_Test{code=code}
    unwind_test_deep(&u,8)
    testing.expectf(t,u.data>=5 && u.wrong==0 && u.read*10>=u.data*7,"%d frames, %d read from the code, %d wrong",u.data,u.read,u.wrong)
    // The second time every step comes from the cache.
    again:=Unwind_Test{code=code}
    unwind_test_deep(&again,8)
    testing.expectf(t,again.wrong==0 && again.read>=u.read,"from the cache %d of %d, %d wrong",again.read,u.read,again.wrong)
}

// The bytes before an address say whether a call returns to it.
@(test)
only_code_after_a_call_is_a_return_address :: proc(t:^testing.T) {
    testing.expect(t,!return_address(0,0) && !return_address(0x1234,0))
    local:=u64(1)
    testing.expect(t,!return_address(u64(uintptr(&local)),0),"the stack is not code")
    testing.expect(t,!return_address(u64(uintptr(rawptr(unwind_test_walk))),0),"the start of a procedure follows no call")
}
