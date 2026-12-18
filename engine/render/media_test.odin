package render

import "core:testing"
import gpu "mirai:render"

// The grid of the media of a view follows the fog setting of its preset and
// the pixels the view draws the scene at: a cell every so many of them, as
// many rows as keep cells square, within the bounds of the grid whatever the
// view and the quality asked for; a view without pixels has none.
@(test)
media_grids_follow_the_fog_setting_and_the_render_resolution_within_their_bounds :: proc(t:^testing.T) {
    fogs:=GRAPHICS_FOG_CELLS
    Case :: struct {size:[2]u32, quality:Media_Quality, cells:[4]u32}
    cases:=[?]Case{
        // Each setting at 1440 x 900 drawn whole.
        {{1440,900},fogs[.Low],{90,56,64,16}},
        {{1440,900},fogs[.Medium],{90,56,64,16}},
        {{1440,900},fogs[.High],{120,75,64,32}},
        {{1440,900},fogs[.Ultra],{180,113,96,32}},
        // Medium at its render scale (67 %) of 1440 x 900: fewer pixels, fewer cells.
        {{965,603},fogs[.Medium],{61,38,64,16}},
        // Ultra at 4K: the cells keep their pixels under the cap of the grid.
        {{3840,2160},fogs[.Ultra],{480,270,96,32}},
        // A portrait view, and one under a cell.
        {{900,1440},fogs[.High],{75,120,64,32}},
        {{4,4},fogs[.High],{1,1,64,32}},
        // Past the cap the cells grow; a hostile strip keeps a row.
        {{8192,4608},fogs[.Ultra],{512,288,96,32}},
        {{100000,4},fogs[.High],{511,1,64,32}},
        // A quality out of its bounds is brought to them.
        {{1440,900},{},{360,225,gpu.MEDIA_SLICES_MIN,gpu.MEDIA_FAR_SLICES_MIN}},
        {{1440,900},{pixels=1000,slices=1000,far_slices=1000},{23,14,gpu.MEDIA_SLICES_MAX,gpu.MEDIA_FAR_SLICES_MAX}},
    }
    for c in cases {
        grid:=media_grid(c.size.x,c.size.y,c.quality)
        testing.expectf(t,grid.cells==c.cells && grid.valid==0 && grid.distance==MEDIA_DISTANCE,"%v at %v: %v",c.quality,c.size,grid.cells)
        testing.expect(t,grid.cells.x<=gpu.MEDIA_SIDE_MAX && grid.cells.y<=gpu.MEDIA_SIDE_MAX)
    }
    testing.expect_value(t,media_grid(0,900,fogs[.High]),Media_Grid{})
    testing.expect_value(t,media_grid(1440,0,fogs[.High]),Media_Grid{})
    // Memory: Medium at its scale of 1440 x 900 takes under a seventh of
    // what the 160 x 100 x (64 + 32) cells every view had took (45 MB);
    // Ultra at 4K and the largest grid stay bounded.
    old:=u64(160*100)*(96*gpu.MEDIA_CELL_BYTES)+u64(160*100*64)*gpu.MEDIA_NEAR_CELL_BYTES
    testing.expect_value(t,old,u64(45_056_000))
    medium:=media_grid_bytes(media_grid(965,603,fogs[.Medium]))
    testing.expectf(t,medium*7<old,"Medium at 67 %%: %d bytes",medium)
    testing.expect(t,media_grid_bytes(media_grid(3840,2160,fogs[.Ultra]))<512<<20)
    most:=media_grid_bytes(media_grid(1<<20,1<<20,{pixels=gpu.MEDIA_PIXELS_MIN,slices=gpu.MEDIA_SLICES_MAX,far_slices=gpu.MEDIA_FAR_SLICES_MAX}))
    testing.expectf(t,most<=u64(gpu.MEDIA_SIDE_MAX*gpu.MEDIA_SIDE_MAX)*u64(gpu.MEDIA_SLICES_MAX+gpu.MEDIA_FAR_SLICES_MAX)*(gpu.MEDIA_CELL_BYTES+gpu.MEDIA_NEAR_CELL_BYTES),"%d bytes",most)
}
