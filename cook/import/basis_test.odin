package importer

import "core:math"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:std/base"

@(test)
only_engine_space_passes_the_ingest_gate :: proc(t:^testing.T) {
    Case :: struct {units:f32,axes:[3]Axis,v:V_Origin,problem:string}
    for c in ([]Case{
        {1,{.X,.Y,.Z},.Top,""},
        {1,{.Negative_X,.Y,.Z},.Top,"right-handed"},
        {.01,{.X,.Y,.Z},.Top,"unit meters"},
        {1,{.X,.Z,.Negative_Y},.Top,"+Y up"},
        {1,FACING_PLUS_Z,.Top,"-Z forward"},
        {1,{.X,.Y,.Z},.Bottom,"V from the top"},
        {1,{.X,.Negative_X,.Z},.Top,"distinct axes"},
        {1,{Axis(255),.Y,.Z},.Top,"distinct axes"},
        {1,{.X,.Y,.Z},V_Origin(255),"valid V origin"},
        {0,{.X,.Y,.Z},.Top,"finite positive units"},
        {-1,{.X,.Y,.Z},.Top,"finite positive units"},
        {math.inf_f32(1),{.X,.Y,.Z},.Top,"finite positive units"},
        {math.nan_f32(),{.X,.Y,.Z},.Top,"finite positive units"},
    }) {
        space:=Source_Space{c.units,c.axes,c.v}
        error:=basis_validate(space)
        testing.expectf(t,(error.code==.None)==(c.problem=="") &&
            strings.contains(error.message,c.problem),"%v: %s",space,error.message)
        // A provider-built model must go through the same gate before writing.
        if c.problem!="" {
            model:=Imported_Model{space=space}
            _,write_error:=import_write(&model)
            testing.expect_value(t,write_error,error)
        }
    }
}

@(test)
clips_require_matching_canonical_rest_frames :: proc(t:^testing.T) {
    source:=[2]asset.Skeleton_Bone{
        {parent=-1,rotation=1,scale={1,1,1}},
        {parent=0,translation={0,1,0},rotation=1,scale={1,1,1}},
    }
    base.text_set(source[0].path[:],"Root")
    base.text_set(source[1].path[:],"Root/Bone")
    source[1].target=base.name_hash("Root/Bone")
    clip:=asset.Animation_Clip_Desc{name="walk",tracks={{target="Root/Bone",property=.Position}}}
    Case :: enum {Same,Quaternion_Sign,Units,Axes,Reflection,Hierarchy,Missing}
    for c in Case {
        target:=source
        bones:=target[:]
        switch c {
        case .Same:
        case .Quaternion_Sign: target[1].rotation=-1
        case .Units: target[1].translation.y=100
        case .Axes: target[0].rotation=quaternion(w=0,x=0,y=1,z=0)
        case .Reflection: target[0].scale.x=-1
        case .Hierarchy: target[1].parent=-1
        case .Missing: bones=bones[:1]
        }
        error:=clip_basis_validate(clip,source[:],bones)
        valid:=c==.Same || c==.Quaternion_Sign
        testing.expectf(t,(error.code==.None)==valid,"%v: %s",c,error.message)
        if !valid {testing.expect(t,strings.contains(error.message,"Root/Bone"),error.message)}
    }
}
