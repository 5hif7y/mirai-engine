# Three looks for game UI

Each example is a [ui.write document](writing-ui.md). It uses local state so you can preview it
before binding game data. Save each under its own asset path and keep the style names local.

## Tactical HUD

Put a short, widely spaced label above a meter and keep the changing digits monospaced. Cut just
two corners so the silhouette still reads against a bright scene. The cyan shadow has no offset.
Add `"fonts"` to the project's plugin list for the Chakra Petch title.

```json
{
  "state":{"cells":8},
  "tokens":{"signal":"#76f8e1","ice":"#e1f7ff","rail":"#244153"},
  "styles":{
    "plate":{"width":326,"padding":[18,14],"direction":"column","gap":10,
      "fill":"#102939f5","fill2":"#07121ef5","stroke":"#62d8dc88","border":1,
      "chamfer":[14,0,14,0],"shadow":{"color":"#34f4dd45","blur":10,"x":0,"y":0}},
    "heading":{"font":"plugins/fonts/chakra_petch.font","color":"signal",
      "size":17,"letter_spacing":0.12},
    "digits":{"font":"mono","size":20,"color":"ice"},
    "cells":{"width":"grow","height":14,"fill":"signal","track":"rail",
      "segments":12,"chamfer":[0,3,0,3]}
  },
  "nodes":[{"kind":"Box","name":"power","style":"plate",
    "float":{"to":"Safe","anchor":"Bottom_Left","pivot":"Bottom_Left","offset":[32,-32]},
    "children":[
      {"kind":"Box","direction":"row","width":"grow","align_y":"center",
       "justify":"space_between","children":[
        {"kind":"Text","style":"heading","text":"AUX POWER"},
        {"kind":"Text","style":"digits","text":"{$cells:0} / 12"}]},
      {"kind":"Progress","name":"charge","style":"cells",
       "range":[0,12,0],"bind_value":"$cells"}
    ]}]
}
```

Replace both uses of `$cells` with the same [game field](expressions.md). Keep the numeric label
when individual cells matter. A glance gives the approximate charge and the digits give the count.

## Diegetic console

For a player seated at a console, put the instrument on the mesh. Save this as `hud/pump.ui`.
Use a warm phosphor color for live values and a dimmer divider for the fixed scale. The button
toggles a local indicator so you can check pointing before connecting a pump.

```json
{
  "state":{"running":true},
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
    {"kind":"Text","style":"type","text":"CIRCULATION    /    PUMP 02"},
    {"kind":"Box","width":"grow","height":2,"look":{"fill":"#425636"}},
    {"kind":"Text","style":"reading","text":"{$running ? 84 : 0} L/min"},
    {"kind":"Button","name":"toggle","text":"TOGGLE PUMP","style":"switch",
     "set":{"$running":"!$running"}}
  ]}]
}
```

Apply this `scene.write` call to an existing `Console` entity with a `Mesh_Renderer`. Its first
material slot must cover the display with UVs spanning 0 to 1. Match the entity name and slot
to your mesh.

```json
{"method":"scene.write","params":{"root":"Console","entities":[{"components":{
  "World_Widget":{"target":"Mesh","asset":"hud/pump.ui","slot":0,"size":[480,240],
    "pixels":2,"emission":120,"input":"Interactive","depth_test":true,"preview":true}
}}]}}
```

This gives a 960 by 480 texture. White emits 120 nits. Set `emission` to zero to light the panel
with the room. Check readability under the scene's [exposure](../world/exposure.md) from the seat.

## Soft atmospheric card

Use a translucent gradient over a blurred background. Give the title the most contrast and keep
the accent small. The slanted tab gets a separate solid fill so the card keeps its gradient.
The leaf is an inline [SVG path](controls.md#vector-images).

```json
{
  "tokens":{"mist":"#f2f6ec","sage":"#bce6cb"},
  "styles":{
    "card":{"width":360,"direction":"column","padding":24,"gap":14,
      "radius":24,"blur":12,"fill":"#263e47db","fill2":"#172831c4",
      "stroke":"#e4fff82e","border":1,"shadow":{"color":"#07162566","blur":16,"y":8}},
    "tab":{"width":42,"height":5,"fill":"sage","program":"Ui_Slant",
      "program_values":[0.45,0,0,0]},
    "small":{"font":"medium","size":13,"letter_spacing":0.13,"color":"sage"},
    "title":{"font":"semibold","size":28,"color":"mist"},
    "body":{"size":16,"color":"#dae8e3","wrap":"words","line_height":1.45}
  },
  "nodes":[{"kind":"Box","name":"discovery","style":"card",
    "float":{"to":"Safe","anchor":"Center","pivot":"Center"},
    "children":[
      {"kind":"Box","direction":"row","align_y":"center","gap":10,"children":[
        {"kind":"Image","width":24,"height":24,"look":{"fill":"sage"},
         "vector":{"path":"M4 20L15 9M6 18C1 7 12 5 21 3C20 14 16 21 6 18Z","stroke":1.6}},
        {"kind":"Text","text":"FIELD NOTES","style":"small"}]},
      {"kind":"Text","text":"The silver marsh","style":"title"},
      {"kind":"Box","style":"tab"},
      {"kind":"Text","style":"body","width":"grow",
       "text":"At dusk the reeds fold inward. Follow the pale tips to find dry ground."}
    ]}]
}
```

Use this on a screen. Keep the background visible through the fill so the blur can show.
