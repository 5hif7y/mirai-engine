# Three looks for game UI

Save each [UI document](writing-ui.md) separately. Preview with local state before binding game
data. Use [HUD captures](hud-panels.md#hud-craft-and-verification) to check contrast over a scene.

## Tactical HUD

Add `"fonts"` to the project's plugin list for Chakra Petch. Cut two corners and center a faint
glow on the plate. Each cell on the meter represents one unit of charge.

```json
{
  "state":{"cells":2,"level":"DANGER"},
  "tokens":{"signal":"#76f8e1","amber":"#ffd177","red":"#ff9388"},
  "styles":{
    "plate":{"width":326,"padding":[18,14],"direction":"column","gap":10,
      "fill":"#102939f5","fill2":"#07121ef5","stroke":"#62d8dc88","border":1,
      "chamfer":[14,0,14,0],"shadow":{"color":"#34f4dd45","blur":10,"x":0,"y":0}},
    "heading":{"font":"plugins/fonts/chakra_petch.font","size":17,"letter_spacing":0.1,
      "color":"signal","transition":0.16,
      "variants":{"WARNING":{"color":"amber"},"DANGER":{"color":"red"}}},
    "digits":{"font":"mono","size":20,"color":"#e1f7ff"},
    "cells":{"width":"grow","height":14,"fill":"signal","track":"#244153",
      "segments":12,"chamfer":[0,3,0,3],"transition":0.16,
      "variants":{"WARNING":{"fill":"amber"},"DANGER":{"fill":"red"}}}
  },
  "animations":{"pulse":{"opacity":[1,0.5],"seconds":0.75,"ease":"Quad_In_Out","loop":"Ping_Pong"}},
  "nodes":[{"kind":"Box","name":"power","style":"plate",
    "float":{"to":"Safe","anchor":"Bottom_Left","pivot":"Bottom_Left","offset":[32,-32]},
    "children":[
      {"kind":"Box","width":"grow","align_y":"center","gap":10,"children":[
        {"kind":"Box","width":10,"height":10,"look":{"fill":"red","radius":5},
         "flags":["Invisible"],"bind_visible":"$level == 'DANGER'","events":{"shown":"pulse"}},
        {"kind":"Text","style":"heading","width":"grow","text":"AUX / {$level}",
         "bind_variant":"$level"},
        {"kind":"Text","style":"digits","text":"{$cells:0} / 12"}]},
      {"kind":"Progress","name":"charge","style":"cells","range":[0,12,0],
       "bind_value":"$cells","bind_variant":"$level"}
    ]}]}
```

### Warning and danger

Try `WARNING` and `OK`. In play, replace `$cells` with the [charge field](expressions.md)
and `$level` with a string or enum from the game. `bind_variant` selects the matching colors and
`transition` blends them over 0.16 seconds. An unmatched name keeps the base colors.
The beacon starts pulsing on `shown` when danger makes it visible. A variant change alone does
not fire `shown`. Keep the digits steady so the player can read them throughout the alert.

## Diegetic console

Save this as `hud/pump.ui`. Test pointing by toggling the local reading. A brief flash confirms
the click while the warm digits show the lasting result.

```json
{
  "state":{"running":true},
  "animations":{"flash":{"opacity":[0.65,1],"seconds":0.18,"ease":"Quad_Out"}},
  "styles":{
    "screen":{"width":480,"height":240,"direction":"column","padding":24,
      "gap":12,"fill":"#101914","fill2":"#06100c"},
    "type":{"font":"mono","size":17,"letter_spacing":0.06,"color":"#b4c49c"},
    "reading":{"extends":"type","size":38,"color":"#ffdb8b"},
    "switch":{"extends":"type","height":48,"width":"grow","text_y":"center",
      "text_x":"center","stroke":"#96b484","border":2,"color":"#ddffbb",
      "hover":{"fill":"#283e2c"},"focus":{"extends":"hover","stroke":"#ffdb8b"}}
  },
  "nodes":[{"kind":"Box","style":"screen","children":[
    {"kind":"Text","style":"type","text":"CIRCULATION / PUMP 02"},
    {"kind":"Box","width":"grow","height":2,"look":{"fill":"#425636"}},
    {"kind":"Text","style":"reading","text":"{$running ? 84 : 0} L/min"},
    {"kind":"Button","name":"toggle","text":"TOGGLE PUMP","style":"switch",
     "events":{"clicked":"flash"},"set":{"$running":"!$running"}}
  ]}]
}
```

On an existing `Console` with a `Mesh_Renderer`, use the slot covering the display with UVs from
0 to 1. This produces a 960 by 480 texture. White emits 120 nits. Set `emission` to zero to light
the panel with the room. Check [exposure](../world/exposure.md) from the seat.

```json
{"method":"scene.write","params":{"root":"Console","entities":[{"components":{
  "World_Widget":{"target":"Mesh","asset":"hud/pump.ui","slot":0,"size":[480,240],
    "pixels":2,"emission":120,"input":"Interactive","depth_test":true,"preview":true}
}}]}}
```

## Soft atmospheric card

Let the blur show through a translucent gradient. Pair an [SVG leaf](controls.md#vector-images)
with a small slanted tab. Show the title immediately. `reveal` reserves the full paragraph's space
so the card stays still as letters appear.

```json
{
  "tokens":{"mist":"#f2f6ec","sage":"#bce6cb"},
  "animations":{"unfold":{"reveal":[0,1],"seconds":0.85,"ease":"Linear"}},
  "styles":{
    "card":{"width":360,"direction":"column","padding":24,"gap":14,
      "radius":24,"blur":12,"fill":"#263e47db","fill2":"#172831c4",
      "stroke":"#e4fff82e","border":1,"shadow":{"color":"#07162566","blur":16,"y":8}},
    "tab":{"width":42,"height":5,"fill":"sage","program":"Ui_Slant","program_values":[0.45,0,0,0]},
    "small":{"font":"medium","size":13,"letter_spacing":0.13,"color":"sage"},
    "title":{"font":"semibold","size":28,"color":"mist"},
    "body":{"size":16,"color":"#dae8e3","wrap":"words","line_height":1.45}
  },
  "nodes":[{"kind":"Box","name":"discovery","style":"card",
    "float":{"to":"Safe","anchor":"Center","pivot":"Center"},"children":[
      {"kind":"Box","align_y":"center","gap":10,"children":[
        {"kind":"Image","width":24,"height":24,"look":{"fill":"sage"},
         "vector":{"path":"M4 20L15 9M6 18C1 7 12 5 21 3C20 14 16 21 6 18Z","stroke":1.6}},
        {"kind":"Text","text":"FIELD NOTES","style":"small"}]},
      {"kind":"Text","text":"The silver marsh","style":"title"},
      {"kind":"Box","style":"tab"},
      {"kind":"Text","style":"body","width":"grow","events":{"shown":"unfold"},
       "text":"At dusk the reeds fold inward. Follow the pale tips to find dry ground."}
    ]}]
}
```
