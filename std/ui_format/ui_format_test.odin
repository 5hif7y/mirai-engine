package mirai_ui_format

import "core:testing"

@(test)
only_prompts_bind_actions_and_any_node_can_watch_a_value :: proc(t:^testing.T) {
    for kind in Node_Kind {
        problem,bad:=node_bindings_check(kind,{.Action,.Watch})
        if kind==.Prompt || kind==.Component {
            testing.expect_value(t,problem,Binding_Problem.None)
        } else {
            testing.expect(t,problem==.Unsupported && bad==.Action)
        }
        problem,_=node_bindings_check(kind,{.Watch})
        testing.expect_value(t,problem,Binding_Problem.None)
    }
}

@(test)
markers_and_signal_targets_require_compatible_bindings :: proc(t:^testing.T) {
    for c in ([]struct{kind:Node_Kind,fields:Bindings,valid:bool}{
        {.WorldMarker,{.Target,.Image},true},{.WorldMarker,{.Position},true},
        {.Button,{.Target},true},{.Button,{.Position},false},{.Text,{.Target},false},
        {.WorldMarker,{.Value},false},
    }) {
        problem,_:=node_bindings_check(c.kind,c.fields)
        testing.expect_value(t,problem==.None,c.valid)
    }
}
