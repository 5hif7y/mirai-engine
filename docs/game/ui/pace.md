# Designing for reading time

Save each [document](writing-ui.md) separately. Compare the space each takes over the same scene.

## Race clock

A driver checks the time between turns. Keep a single strip above the road, with a yellow lap
marker and steady white digits. The clock takes seconds. Try 59 and 60 to check the rollover.

```json
{
  "state":{"lap":3,"elapsed":87},
  "nodes":[{"kind":"Box","align_y":"center","look":{"fill":"#17151c"},
    "float":{"to":"Safe","anchor":"Top_Center","pivot":"Top_Center","offset":[0,20]},
    "children":[
      {"kind":"Box","padding":[14,12],"look":{"fill":"#ffe239"},"children":[
        {"kind":"Text","text":"LAP {$lap:0}","look":{"font":"semibold","size":18,
         "color":"#17151c"}}]},
      {"kind":"Box","padding":[16,4],"children":[
        {"kind":"Text","text":"{$elapsed:mm:ss}","look":{"font":"mono","size":30,
         "color":"#ffffff"}}]}
    ]}]
}
```

## Field journal

Open this page on demand so the player can read at leisure. Set the species name in dark ink
on warm paper. A rust rule separates the catalog number from the observation. Leave extra
space below the short entry for a quiet ending.

```json
{
  "styles":{
    "folio":{"width":360,"direction":"column","padding":[30,36],"gap":16,"fill":"#fff3d9"},
    "index":{"font":"mono","size":15,"color":"#893a22"},
    "species":{"font":"semibold","size":32,"color":"#2f3024"},
    "note":{"size":18,"wrap":"words","line_height":1.5,"color":"#403a2b"}
  },
  "nodes":[{"kind":"Box","style":"folio",
    "float":{"to":"Safe","anchor":"Center","pivot":"Center"},"children":[
      {"kind":"Text","style":"index","text":"PLATE 07    /    ESTUARY"},
      {"kind":"Box","width":"grow","height":2,"look":{"fill":"#893a22"}},
      {"kind":"Text","style":"species","text":"Marsh wren"},
      {"kind":"Text","width":"grow","style":"note",
       "text":"Listen for a dry rattle in the rushes. The nest hangs between three stems."},
      {"kind":"Spacer","height":24}
    ]}]
}
```
