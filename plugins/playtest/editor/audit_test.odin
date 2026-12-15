package playtest_editor

import "core:testing"
import "mirai:asset"
import img "mirai:cook/image"
import "mirai:editor"
import mm "mirai:std/math"

// What the audit flags is a trap and not what a game means: a black that no
// texture, light or metal changes, a scene nearly all blended, a cursor hidden
// over buttons and keys a screen takes from the player, a frame the player
// sees nothing in, a rig that plays and stands still and a bone that leaves
// its place in one tick.
@(test)
the_audit_tells_a_trap_from_what_a_game_means :: proc(t:^testing.T) {
    black:=asset.MATERIAL_DEFAULTS
    black.base_color={0.01,0.01,0.01}
    textured,metal,glowing,unlit,glass,grey:=black,black,black,black,black,asset.MATERIAL_DEFAULTS
    textured.maps.base_color.texture={1,2}
    metal.metallic=1
    glowing.emission={1,0,0}
    unlit.unlit=true
    glass.transmission=1
    grey.base_color={0.2,0.2,0.2}
    Material_Case :: struct {material:asset.Material_Info,black:bool,what:string}
    for c in ([]Material_Case{{black,true,"black dielectric"},{textured,false,"textured"},{metal,false,"metal"},{glowing,false,"emissive"},{unlit,false,"unlit"},{glass,false,"glass"},{grey,false,"grey"}}) {
        m:=c.material
        testing.expectf(t,audit_black(&m)==c.black,"%s: black %v",c.what,!c.black)
    }
    Blend_Case :: struct {meshes,blended:int,ratio:f32,heavy:bool}
    for c in ([]Blend_Case{{19,19,0.25,false},{20,5,0.25,true},{20,4,0.25,false},{100,0,0,false},{40,40,1,true}}) {
        testing.expectf(t,audit_blend_heavy(c.meshes,c.blended,c.ratio)==c.heavy,"%v",c)
    }
    Input_Case :: struct {buttons:int,captured,modal,keyboard,driving:bool,cursor,keys:bool}
    for c in ([]Input_Case{
        {2,true,false,false,true,true,false},  // a menu over a game that holds the mouse
        {2,false,false,false,true,false,false},
        {0,true,false,false,true,false,false},  // a game that holds the mouse with no menu
        {0,false,false,true,true,false,true},   // a HUD that kept the focus while the player drives
        {0,false,true,true,true,false,false},   // a Modal screen takes the keys on purpose
        {0,false,false,true,false,false,false}, // no body to drive: the keys are the menu's
    }) {
        cursor,keys:=audit_input_traps(c.buttons,c.captured,c.modal,c.keyboard,c.driving)
        testing.expectf(t,cursor==c.cursor && keys==c.keys,"%v: cursor %v keys %v",c,cursor,keys)
    }
    Frame_Case :: struct {stats:img.Image_Stats,dark,blown:bool,what:string}
    for c in ([]Frame_Case{
        {{black_percent=99.5,mean_luma=0.001},true,false,"a camera inside a wall"},
        {{black_percent=93,mean_luma=0.004,p95=0.03},true,false,"an interior whose exposure is far too low"},
        {{black_percent=60,mean_luma=0.03,p5=0,p95=0.2},false,false,"a night scene with its lights"},
        {{saturated_percent=99,p5=0.95,p50=0.99,mean_luma=0.99},false,true,"a sun a thousand times too strong"},
        {{saturated_percent=72,p5=0.3,p50=0.92,mean_luma=0.8},false,true,"daylight at the exposure of an interior"},
        {{saturated_percent=99,p5=0.05,p50=0.2,mean_luma=0.2},false,false,"a red that saturates one channel"},
        {{saturated_percent=40,p5=0.5,p50=0.75,mean_luma=0.8},false,false,"snow under a bright sky"},
    }) {
        dark,blown:=audit_exposure(c.stats)
        testing.expectf(t,dark==c.dark && blown==c.blown,"%s: dark %v blown %v",c.what,dark,blown)
    }
    rest:=[][3]f32{{0,0,0},{0,1,0},{0,1.6,0},{0.3,1.4,0}}
    walked:=[][3]f32{{0,0,0},{0,1,0.02},{0,1.6,0.01},{0.32,1.38,0.05}}
    headless:=[][3]f32{{0,0,0},{0,1,0},{0,0,0},{0.3,1.4,0}}
    Rig_Case :: struct {before,after:[][3]f32,extent:f32,played:int,snap,frozen:bool,what:string}
    for c in ([]Rig_Case{
        {rest,walked,1.6,10,false,false,"a walk"},
        {rest,rest,1.6,10,false,true,"a clip that plays and does not move it"},
        {rest,rest,1.6,1,false,false,"a clip that just started"},
        {rest,headless,1.6,10,true,false,"a head that drops to the feet in one tick"},
        {rest,rest[:3],1.6,10,false,false,"another skeleton"},
    }) {
        most,bone,local:=audit_bones_moved(c.before,c.after,mm.TRANSFORM_IDENTITY,mm.TRANSFORM_IDENTITY)
        snap:=bone>=0 && audit_bone_snap(most,c.extent)
        frozen:=bone>=0 && audit_rig_frozen(c.played,local)
        testing.expectf(t,snap==c.snap && frozen==c.frozen,"%s: snap %v frozen %v (%.3f m, bone %d)",c.what,snap,frozen,most,bone)
    }
    _,headless_bone,_:=audit_bones_moved(rest,headless,mm.TRANSFORM_IDENTITY,mm.TRANSFORM_IDENTITY)
    testing.expect_value(t,headless_bone,2)
}

@(test)
a_socket_turn_is_distinct_from_a_bone_jumping_or_a_clip_freezing :: proc(t:^testing.T) {
    before:=[][3]f32{{0,0,0},{1,0,0}}
    after:=[][3]f32{{0,0,0},{0,0,1}}
    hand:=mm.Transform{position={0,1.4,0},rotation=1,scale=1}
    turned:=hand
    turned.rotation=mm.quat_axis_angle({0,1,0},mm.PI/2)
    jump,_,local:=audit_bones_moved(before,after,hand,turned)
    testing.expect(t,jump<1e-5 && local>1)
    shifted:=hand
    shifted.position.x+=0.8
    jump,_,local=audit_bones_moved(before,before,hand,shifted)
    testing.expect(t,audit_bone_snap(jump,1) && audit_rig_frozen(10,local))
}

@(test)
authored_fast_motion_is_allowed_while_unauthored_jumps_still_flag :: proc(t:^testing.T) {
    Case :: struct {jump,extent,authored:f32,snap:bool,what:string}
    for c in ([]Case{
        {2.03,2.05,2.02,false,"fast authored dash swing matching source clip"},
        {1.50,2.05,0.02,true,"modifier or IK pop far beyond sampled motion"},
        {1.50,2.05,0.00,true,"unblended cut or loop wrap with zero continuous authored budget"},
        {0.40,1.00,0.00,false,"normal step under snap share"},
    }) {
        testing.expectf(t,audit_bone_snap(c.jump,c.extent,c.authored)==c.snap,"%s: got %v",c.what,!c.snap)
    }
}

@(test)
an_effect_in_view_that_changes_no_pixel_is_unseen :: proc(t:^testing.T) {
    Case :: struct {covered,pixels:int,unseen:bool}
    for c in ([]Case{{0,0,false},{35,2,false},{63,0,false},{64,0,true},{64,15,true},{64,16,false}}) {
        testing.expect_value(t,audit_unseen(c.pixels,c.covered),c.unseen)
    }
}

// A mesh in other units is drawn far from its size; one a level scales by a
// few times is not; one far from the others of its mesh is out of place.
@(test)
a_mesh_drawn_far_from_its_size_is_flagged :: proc(t:^testing.T) {
    Far_Case :: struct {scale:[3]f32,far:bool,what:string}
    for c in ([]Far_Case{
        {{100,100,100},true,"a fish in meters drawn as if in centimeters"},
        {{-100,100,100},true,"the same fish mirrored"},
        {{0.01,0.01,0.01},false,"a mesh in centimeters drawn at its size"},
        {{3,3,3},false,"a rock three times its size"},
        {{500,1,500},false,"a ground stretched on two axes"},
        {{1,-1,1},false,"a mirrored prop"},
    }) {
        testing.expectf(t,audit_scale_far(c.scale)==c.far,"%s: far %v",c.what,!c.far)
    }
    Kin_Case :: struct {ratio:f32,odd:bool,what:string}
    for c in ([]Kin_Case{
        {12,true,"a fish twelve times its school"},
        {0.05,true,"one twenty times smaller"},
        {4,false,"a fish four times its school"},
        {0.49999997/5,false,"a half-scale instance among five-scale peers after matrix decomposition"},
        {10.000001,false,"the upper boundary rounded outward"},
        {0.09999,true,"smaller than the rounding margin"},
        {10.001,true,"larger than the rounding margin"},
    }) {
        _,odd:=mm.scale_beyond({c.ratio,c.ratio,c.ratio},AUDIT_SCALE_KIN)
        testing.expectf(t,odd==c.odd,"%s: odd %v",c.what,!c.odd)
    }
}

@(test)
audit_vram_frame_and_placeholder_name_rules :: proc(t:^testing.T) {
    Vram_Case :: struct {mem:editor.Api_Gpu_Memory,flagged:bool,severity:editor.Audit_Severity,what:string}
    for c in ([]Vram_Case{
        {{0,0,0},false,.Warn,"no driver data"},
        {{4000,8000,0},false,.Warn,"healthy usage"},
        {{7199,8000,0},false,.Warn,"just under 90%"},
        {{7200,8000,0},true,.Warn,"at 90% budget"},
        {{7800,8000,0},true,.Warn,"near budget"},
        {{4000,8000,1},true,.Error,"spilled to host memory"},
        {{0,0,2},true,.Error,"spilled without budget"},
    }) {
        flagged,sev:=audit_vram_severity(c.mem)
        testing.expectf(t,flagged==c.flagged && (!flagged || sev==c.severity),"%s: got (%v,%v)",c.what,flagged,sev)
    }

    Frame_Case :: struct {ms,budget:f32,flagged:bool,severity:editor.Audit_Severity,what:string}
    for c in ([]Frame_Case{
        {20,0,false,.Warn,"budget off"},
        {33.3,33.3,false,.Warn,"at budget"},
        {40,33.3,true,.Warn,"over budget under 2x"},
        {66.6,33.3,true,.Warn,"exactly 2x budget"},
        {66.7,33.3,true,.Error,"over 2x budget"},
    }) {
        flagged,sev:=audit_frame_severity(c.ms,c.budget)
        testing.expectf(t,flagged==c.flagged && (!flagged || sev==c.severity),"%s: got (%v,%v)",c.what,flagged,sev)
    }

    Name_Case :: struct {name:string,placeholder:bool}
    for c in ([]Name_Case{
        {"",false},
        {"Cube",false},
        {"Cube_01",false},
        {"Floor",false},
        {"Wall",false},
        {"Wall_North_02",false},
        {"South wall west, inner",false},
        {"Thrown cube",false},
        {"Ground",false},
        {"Platform",false},
        {"Box",false},
        {"Pillar",false},
        {"Ramp",false},
        {"Hero",true},
        {"TreasureChest",true},
        {"Merchant",true},
        {"Door",true},
        {"Placeholder_Prop",true},
    }) {
        testing.expectf(t,audit_placeholder_name(c.name)==c.placeholder,"%q: got %v want %v",c.name,!c.placeholder,c.placeholder)
    }
}
