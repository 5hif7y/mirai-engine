package effect

Particle_Mode :: enum u8 {Stateless,Stateful}

Particle_Stateful_Reason :: enum u8 {
    None, Collision, Medium, Attractor, World_Forces, Ribbon, Sub_Emitter, Program, Surface_Shape,
    Channel_Listener, Distance_Emission, World_Space_Moving, Depth_Sort, Particle_Lights,
    Vortex, Orbit_Acceleration, Lit_Shadows, Multi_Mesh, Birth_Windows,
}

particle_mode_names :: proc "contextless" (mode:Particle_Mode,reason:Particle_Stateful_Reason) -> (string,string) {
    names:=[Particle_Stateful_Reason]string{
        .None="",.Collision="collision",.Medium="medium",.Attractor="attractor",
        .World_Forces="world_forces",.Ribbon="ribbon",.Sub_Emitter="sub_emitter",
        .Program="program",.Surface_Shape="surface_shape",.Channel_Listener="channel_listener",
        .Distance_Emission="distance_emission",.World_Space_Moving="world_space_moving",
        .Depth_Sort="depth_sort",.Particle_Lights="particle_lights",
        .Vortex="vortex",.Orbit_Acceleration="orbit_acceleration",.Lit_Shadows="lit_shadows",
        .Multi_Mesh="multi_mesh",.Birth_Windows="birth_windows",
    }
    return mode==.Stateless?"stateless":"stateful",names[reason]
}

particle_layer_static_mode :: proc "contextless" (info:^Particle_Info) -> (Particle_Mode,Particle_Stateful_Reason) {
    switch {
    case info.collision!=.None: return .Stateful,.Collision
    case info.medium!=.Any: return .Stateful,.Medium
    case info.attractor_strength!=0: return .Stateful,.Attractor
    case info.vortex_strength!=0 || info.vortex_pull!=0: return .Stateful,.Vortex
    case info.render==.Ribbon: return .Stateful,.Ribbon
    case info.trigger!=.None && info.sub_particle!={}: return .Stateful,.Sub_Emitter
    case info.program[0]!=0: return .Stateful,.Program
    case info.shape==.Surface: return .Stateful,.Surface_Shape
    case info.rate_over_distance>0: return .Stateful,.Distance_Emission
    case info.sort: return .Stateful,.Depth_Sort
    case info.render==.Light || info.light.intensity>0 && info.light.range>0:
        return .Stateful,.Particle_Lights
    case info.lit && info.render!=.Mesh: return .Stateful,.Lit_Shadows
    }
    if info.render==.Mesh {
        count:=0
        for mesh in info.meshes {if mesh!={} {count+=1}}
        if count>1 {return .Stateful,.Multi_Mesh}
    }
    return .Stateless,.None
}
