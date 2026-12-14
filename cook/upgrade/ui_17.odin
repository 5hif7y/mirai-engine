package upgrade

import "mirai:asset"

// Typed tables map the old 64-bit style keys by name into the wider set on read.
@(private)
ui_16 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    return .None
}
