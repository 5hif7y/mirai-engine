package api

import "core:strings"
import "core:fmt"
import "core:testing"
import "mirai:std/serial"

@(private="file")
Shape_Params :: struct {
    methods:[4][32]u8 `mirai:"text,optional"`,
    entity:[32]u8 `mirai:"text,optional"`,
    count:u8 `mirai:"optional"`,
    mode:Mode `mirai:"optional"`,
    position:[3]f32 `mirai:"optional"`,
    rows:[2]Inner `mirai:"optional"`,
}

// Params whose handler reads them from the text: what a caller writes of them
// reaches it as these types say it.
@(private="file")
Shape_Kind :: enum u8 {Alpha,Beta}
@(private="file")
Shape_Read :: struct {
    entity:string `mirai:"optional"`,
    paths:[]string `mirai:"optional"`,
    kind:Shape_Kind `mirai:"optional"`,
    position:[3]f32 `mirai:"optional"`,
    parent:[32]u8 `mirai:"text,entity,optional"`,
    window:struct {width:int `mirai:"optional"`} `mirai:"optional"`,
    free:serial.Json `mirai:"optional"`,
    byname:serial.Json `mirai:"optional"`,
    rows:[]struct {x:int `mirai:"optional"`} `mirai:"optional"`,
    any:serial.Json `mirai:"optional"`,
}

@(private="file")
shape_echo :: proc(call:^Call) {raw(call.out,call.raw)}

@(test)
params_are_taken_in_the_singular_or_plural_and_as_a_value_or_a_list_of_one :: proc(t:^testing.T) {
    s,ok:=test_server(t);if !ok {return}
    defer server_destroy(&s)
    testing.expect_value(t,method_register(&s,{name="typed",params=type_info_of(Shape_Params),result=type_info_of(Raw_Result),writes_result=true,handler=shape_echo}),Register_Error.None)
    testing.expect_value(t,method_register(&s,{name="hand",params=type_info_of(Shape_Read),result=type_info_of(Raw_Result),writes_result=true,handler=shape_echo}),Register_Error.None)
    cases:=[]struct{method,params,shaped,problem:string}{
        {"typed",`{"method":"a"}`,`{"methods":["a"]}`,""},
        {"typed",`{"methods":"a"}`,`{"methods":["a"]}`,""},
        {"typed",`{"entity":["x"]}`,`{"entity":"x"}`,""},
        {"typed",`{"entities":["x"]}`,`{"entity":"x"}`,""},
        {"typed",`{"count":[3]}`,`{"count":3}`,""},
        {"typed",`{"rows":{"x":1}}`,`{"rows":[{"x":1}]}`,""},
        {"typed",`{"rows":[{"xs":1}]}`,`{"rows":[{"x":1}]}`,""},
        {"typed",`{"mode":"run"}`,`{"mode":"Run"}`,""},
        {"typed",`{"entity":["a","b"]}`,"","entity takes one value, not a list of several"},
        {"typed",`{"entities":["a","b"]}`,"","entity takes one value"},
        {"typed",`{"position":1}`,"","expected an array"},
        {"typed",`{"entity":"a","entities":["b"]}`,"",`"entities" is not a field`},
        {"hand",`{"path":"a"}`,`{"paths":["a"]}`,""},
        {"hand",`{"paths":"a"}`,`{"paths":["a"]}`,""},
        {"hand",`{"paths":["a","b"]}`,`{"paths":["a","b"]}`,""},
        {"hand",`{"entity":["x"],"kind":"beta"}`,`{"entity":"x","kind":"Beta"}`,""},
        {"hand",`{"parent":null,"position":[1,2,3]}`,`{"parent":null,"position":[1,2,3]}`,""},
        {"hand",`{"parent":["x"]}`,`{"parent":"x"}`,""},
        {"hand",`{"kind":"gama"}`,"",`kind: "gama" is not one of its names`},
        {"hand",`{"entity":["a","b"]}`,"","entity takes one value"},
        {"typed",`{"entity":123}`,`{"entity":"123"}`,""},
        {"typed",`{"entity":true}`,`{"entity":"true"}`,""},
        {"typed",`{"methods":[1,"a"]}`,`{"methods":["1","a"]}`,""},
        {"hand",`{"entity":-1.5}`,`{"entity":"-1.5"}`,""},
        {"hand",`{"parent":5}`,`{"parent":"5"}`,""},
        {"hand",`{"kind":1}`,`{"kind":1}`,""},
        {"hand",`{"bogus":1}`,"",`invalid params: "bogus" is not a field: the fields are entity, paths, kind, position, parent, window, free, byname, rows, any at line 1 column 2`},
        {"typed",`{"bogus":1}`,"",`invalid params: "bogus" is not a field: the fields are methods, entity, count, mode, position, rows at line 1 column 2`},
        {"hand",`{"window":{"width":1,"depth":2}}`,"",`invalid params: window: "depth" is not a field: the fields are width at line 1`},
        {"hand",`{"rows":[{"x":1},{"y":2}]}`,"",`invalid params: rows[1]: "y" is not a field: the fields are x at line 1`},
        {"hand",`{"window":{"widths":1}}`,`{"window":{"width":1}}`,""},
        {"hand",`{"free":{"known":1,"other":2}}`,`{"free":{"known":1,"other":2}}`,""},
        {"hand",`{"byname":{"Camera":{}}}`,`{"byname":{"Camera":{}}}`,""},
        {"hand",`{"any":{"other":2}}`,`{"any":{"other":2}}`,""},
    }
    buffer:=make([]u8,4096,context.temp_allocator)
    for c in cases {
        w:serial.Writer
        serial.writer_init_fixed(&w,buffer)
        err,ran:=method_execute(&s,method_find(&s,c.method),c.params,&w)
        if c.problem!="" {
            testing.expectf(t,!ran && strings.contains(err.message,c.problem),"%s: %s",c.params,err.message)
            continue
        }
        testing.expectf(t,ran,"%s: %s",c.params,err.message)
        testing.expect_value(t,string(serial.writer_bytes(&w)),c.shaped)
    }
}

@(private="file")
Named_Params :: struct {
    entity:[64]u8 `mirai:"text,entity"`,
    parent:[64]u8 `mirai:"optional,text,entity"`,
}

// A param that names an entity is a text the handler resolves, and says so.
@(test)
a_param_that_names_an_entity_says_so_in_its_schema :: proc(t:^testing.T) {
    s,ok:=test_server(t);if !ok {return}
    defer server_destroy(&s)
    testing.expect_value(t,method_register(&s,{name="named",params=type_info_of(Named_Params),handler=noop}),Register_Error.None)
    schema:=params_schema_text(&s,method_find(&s,"named"))
    testing.expectf(t,strings.contains(schema,`"x-entity":`) && !strings.contains(schema,"pattern"),"the schema of a param says how it names: %s",schema)
    described:=strings.builder_make(context.temp_allocator)
    describe_params(&described,schema)
    describe_example(&described,"named",schema)
    testing.expectf(t,strings.contains(strings.to_string(described),"entity: entity name, path or id, required") && strings.contains(strings.to_string(described),"example: mirai rpc named entity=Floor\n"),"%s",strings.to_string(described))
}

@(test)
an_example_is_written_with_key_value_unless_it_needs_json :: proc(t:^testing.T) {
    SCHEMA :: `{{"type":"object","properties":{{%s}},"required":[%s]}}`
    cases:=[]struct{properties,required,example:string}{
        {`"count":{"type":"integer","minimum":2},"on":{"type":"boolean"},"name":{"type":"string"},"at":{"type":"array","items":{"type":"number"},"minItems":3}`,`"count","on","name","at"`,"example: mirai rpc m count=2 on=false name=x at=[0,0,0]"},
        {`"to":{"type":"object","properties":{"a":{"type":"integer","minimum":1},"b":{"enum":["Up","Down"]}},"required":["a","b"]}`,`"to"`,"example: mirai rpc m to.a=1 to.b=Up"},
        {`"tags":{"type":"array","items":{"type":"string"},"minItems":1}`,`"tags"`,`example: mirai rpc m '{"tags":["x"]}'`},
        {`"text":{"type":"string","default":"two words"}`,`"text"`,`example: mirai rpc m '{"text":"two words"}'`},
        {`"text":{"type":"string"}`,"",`example: mirai rpc m`},
    }
    for c in cases {
        b:=strings.builder_make(context.temp_allocator)
        describe_example(&b,"m",fmt.tprintf(SCHEMA,c.properties,c.required))
        testing.expectf(t,strings.has_suffix(strings.trim_space(strings.to_string(b)),c.example),"%s",strings.to_string(b))
    }
}

@(private="file")
Clamp_Params :: struct {
    limit:int `mirai:"optional,min=1,max=10,clamp"`,
    rows:[2]struct {count:u16 `mirai:"optional,max=4,clamp"`} `mirai:"optional"`,
    times:int `mirai:"optional,max=3"`,
}
@(private="file")
Clamp_Result :: struct {limit:int}

@(private="file")
clamp_handler :: proc(call:^Call) {call_result(call,Clamp_Result).limit=call_params(call,Clamp_Params).limit}

@(test)
a_limit_past_its_maximum_takes_it_and_the_answer_says_so :: proc(t:^testing.T) {
    s,ok:=test_server(t);if !ok {return}
    defer server_destroy(&s)
    testing.expect_value(t,method_register(&s,{name="clamp",params=type_info_of(Clamp_Params),result=type_info_of(Clamp_Result),handler=clamp_handler}),Register_Error.None)
    method:=method_find(&s,"clamp")
    cases:=[]struct{params,says,error:string}{
        {`{"limit":10}`,`"limit": 10}`,""},
        {`{"limit":99}`,`"_clamped":{"limit":{"asked":99,"used":10}}}`,""},
        {`{"limit":99,"rows":[{"count":9}]}`,`"rows[0].count":{"asked":9,"used":4}`,""},
        {`{"limit":0}`,"","limit must be at least 1"},
        {`{"limit":1,"times":4}`,"","times must be at most 3"},
    }
    buffer:=make([]u8,4096,context.temp_allocator)
    for c in cases {
        w:serial.Writer
        serial.writer_init_fixed(&w,buffer)
        err,ran:=method_execute(&s,method,c.params,&w)
        testing.expectf(t,ran==(c.error=="") && strings.contains(err.message,c.error),"%s: %s",c.params,err.message)
        testing.expectf(t,strings.contains(string(serial.writer_bytes(&w)),c.says),"%s: %s",c.params,string(serial.writer_bytes(&w)))
        if c.params==`{"limit":10}` {testing.expect(t,!strings.contains(string(serial.writer_bytes(&w)),"_clamped"))}
    }
    w:serial.Writer
    serial.writer_init_fixed(&w,buffer)
    method_schema_write(&w,&s,method,true)
    testing.expect(t,strings.contains(string(serial.writer_bytes(&w)),`"_clamped":`),"the result of what can clamp declares it")
}

@(private="file")
usage_refuses :: proc(call:^Call) {call_fail(call,INVALID_PARAMS,"no such thing")}
// More fields than an error has room to say.
@(private="file")
Long_Params :: struct {
    field0:int `mirai:"label=a description long enough to fill the room there is"`,
    a:Long_Fields `mirai:"optional"`,
    b:Long_Fields `mirai:"optional"`,
    c:Long_Fields `mirai:"optional"`,
}
@(private="file")
Long_Fields :: struct {
    f00,f01,f02,f03,f04,f05,f06,f07,f08,f09,f10,f11,f12,f13,f14,f15,f16,f17,f18,f19,f20,f21,f22,f23,f24,f25,f26,f27,f28,f29,f30,f31,f32,f33,f34,f35,f36,f37,f38,f39,f40,f41,f42,f43,f44,f45,f46,f47,f48,f49,f50,f51,f52,f53,f54,f55,f56,f57,f58,f59:int `mirai:"optional,label=a description long enough to fill the room there is"`,
}

@(private="file")
usage_refuses_with_data :: proc(call:^Call) {call_fail(call,INVALID_PARAMS,"no such thing",`{"own":1}`)}

@(test)
an_invalid_params_error_says_what_the_method_takes_and_only_it_does :: proc(t:^testing.T) {
    s,ok:=test_server(t);if !ok {return}
    defer server_destroy(&s)
    testing.expect_value(t,method_register(&s,{name="small",params=type_info_of(Small),handler=noop}),Register_Error.None)
    testing.expect_value(t,method_register(&s,{name="refuses",params=type_info_of(Small),handler=usage_refuses}),Register_Error.None)
    testing.expect_value(t,method_register(&s,{name="own",params=type_info_of(Small),handler=usage_refuses_with_data}),Register_Error.None)
    testing.expect_value(t,method_register(&s,{name="long",params=type_info_of(Long_Params),handler=noop}),Register_Error.None)
    testing.expect_value(t,method_register(&s,{name="no_schema",handler=usage_refuses}),Register_Error.None)
    buffer:=make([]u8,64*1024,context.temp_allocator)
    run :: proc(s:^Server,name,params:string,buffer:[]u8) -> (err:Error,ran:bool) {
        w:serial.Writer
        serial.writer_init_fixed(&w,buffer)
        return method_execute(s,method_find(s,name),params,&w)
    }
    err,ran:=run(&s,"small",`{"count":1,"bogus":2}`,buffer)
    testing.expect(t,!ran)
    usage,is_text:=json_string(json_member(err.data,"usage"))
    testing.expect(t,is_text,"the data of the error has usage")
    unknown,_:=json_string(json_member(err.data,"unknown_field"))
    testing.expect_value(t,unknown,"bogus")
    testing.expectf(t,strings.contains(usage,"count: integer 1..9, required\n") && strings.contains(usage,"example: mirai rpc small count=1\n") && strings.contains(usage,"run mirai rpc describe small\n"),"%s",usage)
    testing.expectf(t,!strings.contains(usage,"Count") && !strings.contains(usage,"unit") && !strings.contains(usage,"ratio:"),"unrelated optional fields and labels stay out: %s",usage)
    err,ran=run(&s,"small",`{"count":1,"ratio":"bad"}`,buffer)
    testing.expect(t,!ran)
    ratio_usage,_:=json_string(json_member(err.data,"usage"))
    testing.expectf(t,strings.contains(ratio_usage,"count: integer 1..9, required\n") && strings.contains(ratio_usage,"ratio: number 0..1 m\n"),"offending optional field is shown: %s",ratio_usage)
    failures:=[]struct{method,params,data:string}{
        {"small",`{"count":"x"}`,"usage"},
        {"small",`{"ratio":1}`,"usage"},
        {"small",`{"count":99}`,""},
        {"refuses",`{"count":1}`,""},
        {"own",`{"count":1}`,"own"},
        {"named",`{"entity":"Floor","bogus":1}`,"usage"},
    }
    testing.expect_value(t,method_register(&s,{name="named",params=type_info_of(Named_Params),handler=noop}),Register_Error.None)
    for c in failures {
        err,ran=run(&s,c.method,c.params,buffer)
        testing.expectf(t,!ran && (c.data=="" && err.data=="" || c.data!="" && strings.contains(err.data,c.data)),"%s %s: %s",c.method,c.params,err.data)
    }
    err,_=run(&s,"no_schema",`{}`,buffer)
    testing.expect_value(t,err.data,"")
    err,_=run(&s,"long",`{"field0":"x"}`,buffer)
    err,_=run(&s,"long",`{"field0":[1,2]}`,buffer)
    usage,is_text=json_string(json_member(err.data,"usage"))
    testing.expect(t,is_text && len(usage)<=USAGE_BYTES && strings.contains(usage,"example: mirai rpc long"),"a long description keeps its example and fits")
    testing.expect_value(t,method_register(&s,{name="closed",params=type_info_of(struct{path:string `mirai:"optional"`,values:serial.Json `mirai:"optional"`}),handler=noop}),Register_Error.None)
    err,ran=run(&s,"closed",`{"pathx":"a"}`,buffer)
    testing.expectf(t,!ran && strings.contains(err.message,`"pathx" is not a field: the fields are path, values`) && strings.contains(err.data,"usage"),"a key a closed schema does not name: %s",err.message)
    _,ran=run(&s,"closed",`{"path":"a","values":{"x":1}}`,buffer)
    testing.expect(t,ran,"a key the schema names goes through")
    full:=s.out.count
    s.out.count=len(s.out.data)-USAGE_BYTES
    err,_=run(&s,"small",`{"bogus":2}`,buffer)
    s.out.count=full
    testing.expect_value(t,err.data,`{"unknown_field":"bogus"}`)
}

@(private="file")
Wide_Optional_Params :: struct {
    target:[64]u8 `mirai:"text"`,
    f00,f01,f02,f03,f04,f05,f06,f07,f08,f09,f10,f11,f12,f13,f14,f15,f16,f17,f18,f19,f20,f21,f22,f23,f24,f25,f26,f27,f28,f29:int `mirai:"optional"`,
}

@(private="file")
Wide_Required_Params :: struct {
    r00,r01,r02,r03,r04,r05,r06,r07,r08,r09,r10,r11,r12,r13,r14,r15,r16,r17,r18,r19,r20,r21,r22,r23,r24,r25,r26,r27,r28,r29,r30,r31,r32,r33,r34,r35,r36,r37,r38,r39:int,
}

@(test)
error_payloads_stay_compact_on_bad_params_and_unknown_methods :: proc(t:^testing.T) {
    s,ok:=test_server(t);if !ok {return}
    defer server_destroy(&s)
    testing.expect_value(t,USAGE_BYTES,1024)
    testing.expect_value(t,SIMILAR_NAMES,5)
    testing.expect_value(t,method_register(&s,{name="wide.opt",summary="Writes wide optional params.",params=type_info_of(Wide_Optional_Params),handler=noop}),Register_Error.None)
    testing.expect_value(t,method_register(&s,{name="wide.req",summary="Requires many integers.",params=type_info_of(Wide_Required_Params),handler=noop}),Register_Error.None)
    for i in 0..<12 {
        name:=fmt.tprintf("scene.op%02d",i)
        summary:=i==0?"Creates entities in the scene with many options. More detail after the first sentence.":"Operates on the scene."
        testing.expect_value(t,method_register(&s,{name=name,summary=summary,params=type_info_of(Wide_Optional_Params),handler=noop}),Register_Error.None)
    }
    // 1. Bad optional param on a wide struct: only required + offending field + example + describe hint, < 1.5 KB.
    serial.writer_reset(&s.out)
    testing.expect(t,process(&s,`{"jsonrpc":"2.0","id":1,"method":"wide.opt","params":{"target":"Hero","f17":"bad"}}`,.Rpc))
    bad_opt:=string(serial.writer_bytes(&s.out))
    testing.expectf(t,len(bad_opt)<1536,"bad optional param error too large: %d bytes: %s",len(bad_opt),bad_opt)
    usage,_:=json_string(json_member(json_member(json_member(bad_opt,"error"),"data"),"usage"))
    testing.expectf(t,len(usage)<=USAGE_BYTES && strings.contains(usage,"target: string up to 64, required\n") && strings.contains(usage,"f17: integer\n") && !strings.contains(usage,"f00:") && !strings.contains(usage,"f29:") && strings.contains(usage,"example: mirai rpc wide.opt") && strings.contains(usage,"run mirai rpc describe wide.opt"),"%s",usage)

    // 2. Method with 40 required fields: usage stays bounded at USAGE_BYTES and envelope stays < 1.5 KB.
    serial.writer_reset(&s.out)
    testing.expect(t,process(&s,`{"jsonrpc":"2.0","id":2,"method":"wide.req","params":{"r00":"bad"}}`,.Rpc))
    bad_req:=string(serial.writer_bytes(&s.out))
    testing.expectf(t,len(bad_req)<1536,"wide required error too large: %d bytes: %s",len(bad_req),bad_req)
    usage,_=json_string(json_member(json_member(json_member(bad_req,"error"),"data"),"usage"))
    testing.expectf(t,len(usage)<=USAGE_BYTES && strings.contains(usage,"run mirai rpc describe wide.req"),"%d: %s",len(usage),usage)

    // 3. Unknown method: concise message + at most 5 similar names + top-1 guessed summary, NO data.usage dump.
    serial.writer_reset(&s.out)
    testing.expect(t,process(&s,`{"jsonrpc":"2.0","id":3,"method":"scene.create"}`,.Rpc))
    unknown:=string(serial.writer_bytes(&s.out))
    testing.expectf(t,len(unknown)<1536,"unknown method error too large: %d bytes: %s",len(unknown),unknown)
    testing.expectf(t,json_member(json_member(unknown,"error"),"data")=="","unknown method must not dump data.usage: %s",unknown)
    msg,_:=json_string(json_member(json_member(unknown,"error"),"message"))
    testing.expectf(t,strings.contains(msg,"done by scene.op00 (") && strings.contains(msg,"similar: scene.op00, scene.op01, scene.op02, scene.op03, scene.op04 and 7 more"),"%s",msg)
    testing.expectf(t,!strings.contains(msg,"scene.op05"),"at most 5 similar names: %s",msg)
}
