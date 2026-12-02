package water

import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:engine/gui"
import phys "plugins:physics/runtime"

// The seas of the Create menu (recipes/) rise under a wind of 10 m/s as their papers say: each is a sea of
// the model Fourier; the ocean holds Hs = 4 sqrt(m0) of the JONSWAP form with the fetch laws of Hasselmann et
// al. 1973 (alpha, the peak, gamma 3.3) within 5 %, the shallow sea less (TMA), the swell more (the distant sea
// adds its energy), the storm as much (it spreads otherwise and is choppier). The lab's recipe shows the lab.
@(test)
the_seas_of_the_recipes_rise_as_their_papers_say :: proc(t:^testing.T) {
    root,found:=os.lookup_env("MIRAI_ROOT",context.temp_allocator)
    if !testing.expect(t,found,"MIRAI_ROOT names the engine: mirai test sets it") {return}
    types:asset.Types
    asset.types_init(&types,context.temp_allocator)
    heights:map[string]f32
    defer delete(heights)
    for name in ([?]string{"ocean","swell","storm","shallow_sea"}) {
        scene:asset.Scene
        path:=fmt_path(root,name)
        if !testing.expectf(t,asset.scene_load(&scene,&types,path,context.temp_allocator)==.None && asset.scene_entity_count(&scene)==1,"%s loads, one entity",path) {continue}
        record:=asset.scene_entity(&scene,0)
        default:=phys.FLUID_WAVES_DEFAULT
        waves,has:=asset.scene_get(&scene,record.id,"Fluid_Waves",phys.Fluid_Waves,&default)
        if !testing.expectf(t,has && waves.model==.Fourier,"%s: a sea of the model Fourier",name) {continue}
        sea:=phys.fluid_waves_of(waves,0,{0,10})
        heights[name]=4*phys.spectrum_measure(&sea.spectrum,context.temp_allocator)
        testing.expectf(t,heights[name]>0 && heights[name]<100,"%s: a sea that rises, Hs %v m",name,heights[name])
    }
    U,g:=f64(10),f64(9.81)
    x:=g*f64(phys.FLUID_WAVES_DEFAULT.fetch)/(U*U)
    alpha,peak:=0.076*math.pow(x,-0.22),2*math.PI*3.5*(g/U)*math.pow(x,-0.33)
    m0:f64
    for i in 0..<200000 {
        omega:=0.05+(f64(i)+0.5)*0.0005
        width:=omega<=peak?0.07:0.09
        r:=math.exp(-(omega-peak)*(omega-peak)/(2*width*width*peak*peak))
        m0+=alpha*g*g*math.pow(omega,-5)*math.exp(-1.25*math.pow(peak/omega,4))*math.pow(3.3,r)*0.0005
    }
    law:=f32(4*math.sqrt(m0))
    testing.expectf(t,abs(heights["ocean"]/law-1)<0.05,"the ocean: Hs %v m, JONSWAP %v m",heights["ocean"],law)
    testing.expectf(t,abs(heights["storm"]/heights["ocean"]-1)<0.05,"the storm %v m and the ocean %v m",heights["storm"],heights["ocean"])
    testing.expectf(t,heights["swell"]>heights["ocean"],"the swell %v m over the ocean %v m",heights["swell"],heights["ocean"])
    testing.expectf(t,heights["shallow_sea"]<heights["ocean"],"the shallow sea %v m under the ocean %v m",heights["shallow_sea"],heights["ocean"])

    scene:asset.Scene
    if !testing.expect(t,asset.scene_load(&scene,&types,fmt_path(root,"water_lab"),context.temp_allocator)==.None) {return}
    record:=asset.scene_entity(&scene,0)
    screen,shows:=asset.scene_get(&scene,record.id,"UI_Screen",gui.UI_Screen)
    lab:asset.Asset
    testing.expect(t,asset.asset_load(&lab,fmt_path(root,"water_lab.ui",true),context.temp_allocator)==.None,"the lab's interface loads")
    testing.expectf(t,shows && record.name==WATER_LAB && screen.asset==lab.blob.header.id,"the lab's recipe is %q and shows its interface",WATER_LAB)
}

@(private="file")
fmt_path :: proc(root,name:string,in_assets:=false) -> string {
    if in_assets {return strings.concatenate({root,"/plugins/water/assets/",name},context.temp_allocator)}
    return strings.concatenate({root,"/plugins/water/recipes/",name,".scene"},context.temp_allocator)
}
