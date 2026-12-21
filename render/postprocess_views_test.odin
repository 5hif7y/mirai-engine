package mirai_render

import "core:testing"

// A local view runs the effects of its slot; any other view, those of the frame.
@(test)
each_local_view_runs_the_effects_of_its_slot :: proc(t:^testing.T) {
    r:=new(Renderer);defer free(r)
    frame:=Postprocess_Desc{program=1,enabled=true}
    second:=Postprocess_Desc{program=2,enabled=true,after_tonemap=true}
    testing.expect(t,renderer_set_postprocesses(r,{count=1,entries={0=frame}}))
    testing.expect(t,renderer_set_view_postprocesses(r,1,{count=1,entries={0=second}}))
    testing.expect(t,!renderer_set_view_postprocesses(r,VIEW_CAPACITY,{}) && !renderer_set_view_postprocesses(r,0,{count=POSTPROCESS_CAPACITY+1}))
    p:=Pass{r=r}
    testing.expect(t,postprocess_active(&p,false) && !postprocess_active(&p,true),"the view of the frame")
    p.camera.slot=2
    testing.expect(t,!postprocess_active(&p,false) && postprocess_active(&p,true),"the second player")
    p.camera.slot=1
    testing.expect(t,!postprocess_active(&p,false) && !postprocess_active(&p,true),"the first player has none of its own")
}

@(test)
only_compatible_final_posts_at_display_size_can_finish_in_tonemap :: proc(t:^testing.T) {
    r:=new(Renderer);defer free(r)
    r.node_count=3
    r.nodes[0].stage,r.nodes[1].stage,r.nodes[2].stage=.Post,.Post,.Blend
    targets:=Targets{display=1,full_width=320,full_height=200,resolved_width=401,resolved_height=257,output_width=401,output_height=257}
    p:=Pass{r=r,t=&targets,shown=targets.display}
    node:=Stage_Pass{stage=.Post,pass=&p,node_index=1}
    testing.expect(t,post_finish_fragment(&node,"a")=="","an unresolved source may be smaller than the output")
    p.shown=2
    testing.expect(t,post_finish_fragment(&node,"a")=="a","a later node of another stage does not read Post")
    node.node_index=0
    testing.expect(t,post_finish_fragment(&node,"a")=="","a following Post needs the previous image")
    join :: proc(world:u64,fragment:string,user:rawptr) -> string {
        return "ab" if fragment=="a" && world==3 else ""
    }
    r.nodes[1].post_after=join
    testing.expect(t,post_finish_fragment(&node,"a")=="","the following Post can decline in this view")
    node.world=3
    testing.expect(t,post_finish_fragment(&node,"a")=="ab","the pair feeds the display transform")
    testing.expect(t,post_finish_fragment(&node,"c")=="","the programs must agree on the preceding fragment")
    r.nodes[2].stage=.Post
    testing.expect(t,post_finish_fragment(&node,"a")=="","a third Post still needs the image")
    r.nodes[2].stage=.Blend
    node.node_index=1
    for axis in ([]^u32{&targets.output_width,&targets.output_height}) {
        axis^+=1
        testing.expect(t,post_finish_fragment(&node,"a")=="","scaling must filter the intermediate image")
        axis^-=1
    }
    for wide in ([]View_Wide{.Display,.Scene}) {
        p.wide=wide
        testing.expect(t,post_finish_fragment(&node,"a")=="","wide output also needs the HDR result")
    }
    p.wide=.None
    for inspection in ([]View_Inspection{{mode=.Direct},{postprocess={limited=true}}}) {
        p.inspection=inspection
        testing.expect(t,post_finish_fragment(&node,"a")=="","an inspection sees separate stages")
    }
    p.inspection={}
    r.postprocesses={count=1,entries={0={program=1,enabled=true}}}
    testing.expect(t,post_finish_fragment(&node,"a")=="","an HDR effect follows the last node")
    r.postprocesses.entries[0].fade=1
    testing.expect(t,post_finish_fragment(&node,"a")=="a","a faded effect reads nothing")
    r.postprocesses.entries[0].fade=0
    r.postprocesses.entries[0].after_tonemap=true
    testing.expect(t,post_finish_fragment(&node,"a")=="a","a display effect still reads LDR")
    p.post_finish=1
    testing.expect(t,post_finish_fragment(&node,"a")=="","only one fragment draws the display transform")
}
