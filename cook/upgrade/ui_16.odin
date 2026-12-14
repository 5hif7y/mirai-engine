package upgrade

import "mirai:asset"

// Reading by field name defaults absent row tracks to automatic heights and a span of one.
@(private)
ui_15 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    return .None
}
