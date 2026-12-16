package authority

import "core:testing"
import "mirai:kai"

@(test)
org_plan_is_versioned :: proc(t:^testing.T) {
    m:Memory
    defer memory_destroy(&m)
    b:=memory_backing(&m)
    id:=kai.Org_Id{0=1}
    testing.expect_value(t,org_create(b,id,"studio",{key={0=1},name="a",device="b"},1),
                         Error.None)
    o,e:=org_read(b,id)
    testing.expect(t,e==.None && o.plan==.Free)
    for plan in ([3]Plan{.Pro,.Pro,.Free}) {
        testing.expect_value(t,plan_set(b,id,plan,2),Error.None)
        o,e=org_read(b,id)
        testing.expect(t,e==.None && o.plan==plan)
    }
    testing.expect_value(t,plan_set(b,id,Plan(2),3),Error.Invalid_Argument)
    bytes,_:=org_bytes(&o)
    bytes[size_of(Doc_Head)+size_of(kai.Org_Id)]=2
    _,e=org_of_bytes(bytes)
    testing.expect_value(t,e,Error.Corrupt)
    bytes[size_of(Doc_Head)+size_of(kai.Org_Id)]=0
    (^Doc_Head)(raw_data(bytes)).version=4
    _,e=org_of_bytes(bytes)
    testing.expect_value(t,e,Error.Corrupt)
}
