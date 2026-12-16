package ui

import "core:testing"

@(test)
an_icon_given_as_data_is_drawn_from_its_parts :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    // A square over the middle half of the icon.
    testing.expect(t,icon_custom_set(&ctx,3,icon_drawing(icon_part(.Fill,{{-4,-4},{4,-4},{4,4},{-4,4}}))))
    testing.expect(t,!icon_custom_set(&ctx,ICON_CUSTOM_CAPACITY,{}))
    testing.expect(t,icon_custom(3)>=.Custom && icon_custom(ICON_CUSTOM_CAPACITY-1)<.User)
    input:=test_input()
    frame:=test_frame(&ctx,&input,proc(ctx:^Context,user:rawptr) {
        draw_icon(ctx,icon_custom(3),{100,50,32,32},{255,255,255,255})
        draw_icon(ctx,icon_custom(4),{0,0,32,32},{255,255,255,255})
    })
    // Two points to a unit of its grid; the icon nobody gave draws nothing.
    testing.expect(t,len(frame.vertices)>=6)
    testing.expect(t,test_rect_near(test_bounds(frame.vertices),{108,58,16,16},1.5))
    // More points than a part holds are left out, and more parts than a drawing holds.
    long:[ICON_POINT_CAPACITY+4][2]f32
    testing.expect_value(t,int(icon_part(.Line,long[:]).count),ICON_POINT_CAPACITY)
    parts:[ICON_PART_CAPACITY+2]Icon_Part
    testing.expect_value(t,int(icon_drawing(..parts[:]).count),ICON_PART_CAPACITY)
}

@(test)
play_and_download_have_smooth_edges_and_connected_corners :: proc(t:^testing.T) {
    ctx:Context
    if !testing.expect(t,test_context_init(&ctx,TEST_SMALL)) {return}
    defer context_destroy(&ctx)
    frame_begin(&ctx,test_input(48,24))
    draw_icon(&ctx,.Play,{2,2,20,20},WHITE)
    draw_icon(&ctx,.Import,{26,2,20,20},WHITE)
    image:=test_raster(&ctx,frame_end(&ctx),48,24,1,{0,0,0,255})
    defer test_image_destroy(&image)
    for y in ([2]int{8,15}) {
        soft:=false
        for x in 8..<19 {
            v:=test_pixel(&image,x,y)[0]
            if v>0 && v<255 {soft=true}
        }
        testing.expect(t,soft,"Each diagonal of Play has partial pixel coverage")
    }
    for x in ([2]int{27,44}) {
        testing.expect(t,test_pixel(&image,x,20)[0]>200,"The tray joins at both outer corners")
    }
}
