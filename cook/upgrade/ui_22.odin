package upgrade

import "mirai:asset"

// Typed image rows read the missing vector as empty. Node and flag numbers are append-only.
@(private)
ui_21 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    return .None
}
