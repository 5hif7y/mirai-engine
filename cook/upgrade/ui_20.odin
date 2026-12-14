package upgrade

import "mirai:asset"

// Typed reads default the new drop_mode to None. Existing node kinds keep their numbers.
@(private)
ui_19 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    return .None
}
