package upgrade

import "mirai:asset"

// The reader fills absent page links and choice names with zero by field name.
// The numeric value of a choice survives even without a game schema.
@(private)
ui_14 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    return .None
}
